#!/usr/bin/env bash
# PRA : sauvegarde et restauration testées.
#   1. Stockage objet S3 hors clusters (SeaweedFS, conteneur à part sur le réseau du lab)
#   2. Velero sur prod-a : sauvegarde des ressources et des volumes (kopia), planification
#   3. Sinistre simulé (namespace supprimé), restauration, vérification des données, RTO/RPO mesurés
#   4. Snapshot etcd de prod-a
#   5. rancher-backup : sauvegarde de la configuration Rancher
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
CTX=k3d-prod-a
k() { kubectl --context "$CTX" "$@"; }
report() { echo "$1" >> "${PRA_REPORT:-/dev/null}"; }
wait_phase() { # ctx ressource nom phase timeout
  local end=$((SECONDS + $5))
  until [ "$(kubectl --context "$1" -n "${NS:-velero}" get "$2" "$3" -o jsonpath='{.status.phase}' 2>/dev/null)" = "$4" ]; do
    [ $SECONDS -lt $end ] || { kubectl --context "$1" -n "${NS:-velero}" get "$2" "$3" -o yaml; return 1; }
    sleep 3
  done
}

# --- 1. Stockage S3 hors clusters (SeaweedFS, conteneur à part) ---
S3_USER=velero
S3_PASS=$(openssl rand -hex 16)
S3_CONF=$(mktemp -d)
cat > "$S3_CONF/s3.json" <<JSON
{"identities":[{"name":"velero","credentials":[{"accessKey":"$S3_USER","secretKey":"$S3_PASS"}],"actions":["Admin","Read","Write","List","Tagging"]}]}
JSON
chmod 755 "$S3_CONF" && chmod 644 "$S3_CONF/s3.json"  # lisible par l'utilisateur non root du conteneur
docker rm -f s3 >/dev/null 2>&1 || true
docker run -d --name s3 --network "$NET" -v "$S3_CONF:/conf:ro" chrislusf/seaweedfs \
  server -dir=/tmp -s3 -s3.port=8333 -s3.config=/conf/s3.json >/dev/null
aws_s3() { docker run --rm --network "$NET" -e AWS_ACCESS_KEY_ID="$S3_USER" -e AWS_SECRET_ACCESS_KEY="$S3_PASS" \
  -e AWS_DEFAULT_REGION=us-east-1 amazon/aws-cli --endpoint-url http://s3:8333 "$@"; }
for _ in $(seq 1 40); do aws_s3 s3 mb s3://velero >/dev/null 2>&1 && break; sleep 3; done
aws_s3 s3 ls | grep -q velero || { docker logs --tail 50 s3; exit 1; }
S3_URL="http://$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" s3):8333"
echo "Stockage S3 : $S3_URL"

# --- 2. Velero ---
helm repo add vmware-tanzu https://vmware-tanzu.github.io/helm-charts >/dev/null && helm repo update >/dev/null
plugin=$(curl -s "https://hub.docker.com/v2/repositories/velero/velero-plugin-for-aws/tags?page_size=100" \
  | jq -r '.results[].name' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)
cat > /tmp/velero-values.yaml <<VALS
initContainers:
  - name: velero-plugin-for-aws
    image: velero/velero-plugin-for-aws:${plugin}
    volumeMounts: [{mountPath: /target, name: plugins}]
configuration:
  backupStorageLocation:
    - name: default
      provider: aws
      bucket: velero
      config: {region: us-east-1, s3ForcePathStyle: "true", s3Url: "${S3_URL}"}
  volumeSnapshotLocation: []
  defaultVolumesToFsBackup: true
credentials:
  useSecret: true
  secretContents:
    cloud: |
      [default]
      aws_access_key_id=${S3_USER}
      aws_secret_access_key=${S3_PASS}
snapshotsEnabled: false
deployNodeAgent: true
VALS
helm upgrade --install velero vmware-tanzu/velero --kube-context "$CTX" -n velero --create-namespace \
  -f /tmp/velero-values.yaml --wait --timeout 10m
rm -f /tmp/velero-values.yaml
NS=velero wait_phase "$CTX" backupstoragelocation default Available 180
echo "Velero $(k -n velero get deploy velero -o jsonpath='{.spec.template.spec.containers[0].image}'), plugin $plugin"

# Planification : sauvegarde toutes les 15 min, conservée 7 jours -> RPO cible 15 min.
k apply -f - <<YAML
apiVersion: velero.io/v1
kind: Schedule
metadata: {name: pra-15min, namespace: velero}
spec:
  schedule: "*/15 * * * *"
  template: {includedNamespaces: [pra], ttl: 168h0m0s}
YAML

# --- 3. Données, sauvegarde, sinistre, restauration ---
k apply -f "$(dirname "$0")/../pra/app.yaml"
k -n pra rollout status deploy/registre --timeout=180s
pod() { k -n pra get pod -l app=registre -o jsonpath='{.items[0].metadata.name}'; }
# shellcheck disable=SC2016  # expansion faite dans le pod
k -n pra exec "$(pod)" -- sh -c 'for i in $(seq 1 1000); do echo "commande-$i"; done >> /data/registre.txt'
avant=$(k -n pra exec "$(pod)" -- md5sum /data/registre.txt | cut -d' ' -f1)

t=$SECONDS
k apply -f - <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata: {name: pra-test, namespace: velero}
spec: {includedNamespaces: [pra], ttl: 24h0m0s}
YAML
NS=velero wait_phase "$CTX" backup pra-test Completed 600
duree_sauvegarde=$((SECONDS - t)); t_sauvegarde=$SECONDS
echo "Sauvegarde terminée en ${duree_sauvegarde}s"

# Écriture après la sauvegarde : sera perdue (illustre le RPO).
sleep 20
k -n pra exec "$(pod)" -- sh -c 'echo "commande-apres-sauvegarde" >> /data/registre.txt'

echo "Sinistre : suppression du namespace pra"
t_sinistre=$SECONDS
k delete ns pra --wait --timeout=180s

t=$SECONDS
k apply -f - <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata: {name: pra-test, namespace: velero}
spec: {backupName: pra-test}
YAML
NS=velero wait_phase "$CTX" restore pra-test Completed 600
k -n pra rollout status deploy/registre --timeout=300s
apres=$(k -n pra exec "$(pod)" -- md5sum /data/registre.txt | cut -d' ' -f1)
lignes=$(k -n pra exec "$(pod)" -- wc -l /data/registre.txt | awk '{print $1}')
rto=$((SECONDS - t))
perte=$((t_sinistre - t_sauvegarde))
[ "$avant" = "$apres" ] || { echo "ECHEC : données restaurées différentes ($avant / $apres)"; exit 1; }
if k -n pra exec "$(pod)" -- grep -q commande-apres-sauvegarde /data/registre.txt; then
  echo "ECHEC : écriture postérieure à la sauvegarde présente"; exit 1
fi
echo "Restauration OK : $lignes lignes, empreinte identique ($apres), RTO ${rto}s"

# --- 4. Snapshot etcd de prod-a ---
docker exec k3d-prod-a-server-0 k3s etcd-snapshot save --name pra >/dev/null
snap=$(docker exec k3d-prod-a-server-0 k3s etcd-snapshot ls 2>/dev/null | awk '/^pra/{print $1; exit}')
echo "Snapshot etcd : $snap"

# --- 5. rancher-backup (configuration Rancher) ---
helm repo add rancher-charts https://charts.rancher.io >/dev/null && helm repo update >/dev/null
helm upgrade --install rancher-backup-crd rancher-charts/rancher-backup-crd --kube-context k3d-rancher \
  -n cattle-resources-system --create-namespace --wait
helm upgrade --install rancher-backup rancher-charts/rancher-backup --kube-context k3d-rancher \
  -n cattle-resources-system --set persistence.enabled=true --set persistence.storageClass=local-path --wait --timeout 10m
rs=$(kubectl --context k3d-rancher get resourcesets -o name | sed 's#.*/##' | grep -m1 basic \
  || kubectl --context k3d-rancher get resourcesets -o name | sed 's#.*/##' | head -1)
kubectl --context k3d-rancher apply -f - <<YAML
apiVersion: resources.cattle.io/v1
kind: Backup
metadata: {name: rancher-pra}
spec: {resourceSetName: ${rs}}
YAML
end=$((SECONDS + 600))
until kubectl --context k3d-rancher get backups.resources.cattle.io rancher-pra \
  -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True; do
  [ $SECONDS -lt $end ] || { kubectl --context k3d-rancher get backups.resources.cattle.io rancher-pra -o yaml; exit 1; }
  sleep 5
done
fichier=$(kubectl --context k3d-rancher get backups.resources.cattle.io rancher-pra -o jsonpath='{.status.filename}')
echo "rancher-backup : $fichier"

report "| Mesure | Résultat |"
report "|---|---|"
report "| Sauvegarde Velero (ressources + volume) | ${duree_sauvegarde} s |"
report "| RTO mesuré (restauration lancée -> application prête, données vérifiées) | **${rto} s** |"
report "| Données restaurées | ${lignes} lignes, empreinte MD5 identique |"
report "| Écriture faite ${perte} s après la sauvegarde | perdue, comme attendu (RPO) |"
report "| RPO cible (Schedule Velero) | 15 min |"
report "| Snapshot etcd prod-a | \`${snap}\` (+ automatique toutes les 6 h, 8 conservés) |"
report "| rancher-backup | \`${fichier}\` |"
