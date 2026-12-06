#!/usr/bin/env bash
# Déploie l'application sur tous les clusters "env=prod" avec Fleet (GitOps intégré à Rancher).
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
REV="${GITHUB_SHA:-main}"

# Le webhook Rancher installé sur chaque cluster géré valide la création des namespaces :
# attendre qu'il soit prêt, sinon Fleet échoue (« failed calling webhook »).
for c in "${MANAGED[@]}"; do
  for _ in $(seq 1 60); do
    kubectl --context "k3d-$c" -n cattle-system get deploy/rancher-webhook >/dev/null 2>&1 && break
    sleep 10
  done
  # Le certificat du webhook est créé par l'agent Rancher : s'il manque après 5 min, redémarrer l'agent.
  kubectl --context "k3d-$c" -n cattle-system rollout status deploy/rancher-webhook --timeout=5m \
    || kubectl --context "k3d-$c" -n cattle-system rollout restart deploy/cattle-cluster-agent
  kubectl --context "k3d-$c" -n cattle-system rollout status deploy/rancher-webhook --timeout=10m || {
    echo "Webhook non prêt sur $c :"
    kubectl --context "k3d-$c" -n cattle-system get pods -o wide
    kubectl --context "k3d-$c" -n cattle-system describe pods -l app=rancher-webhook | tail -30
    kubectl --context "k3d-$c" -n cattle-system logs -l app=rancher-webhook --tail=30 || true
    kubectl --context "k3d-$c" top nodes 2>/dev/null || true
    exit 1; }
done

cat <<EOF | kubectl --context k3d-rancher apply -f -
apiVersion: fleet.cattle.io/v1alpha1
kind: GitRepo
metadata:
  name: demo-app
  namespace: fleet-default
spec:
  repo: https://github.com/HayoubMouffok/rancher-multicluster-lab
  revision: ${REV}
  paths:
    - fleet/demo-app
  targets:
    - name: prod
      clusterSelector:
        matchLabels:
          env: prod
EOF

for c in "${MANAGED[@]}"; do
  for i in $(seq 1 90); do
    kubectl --context "k3d-$c" -n demo get deploy/web >/dev/null 2>&1 && break
    [ "$i" -eq 90 ] && { kubectl --context k3d-rancher -n fleet-default get gitrepo,bundles -o wide; exit 1; }
    # Si le webhook Rancher du cluster a redémarré pendant le déploiement, Fleet reste en erreur :
    # attendre le webhook puis forcer une nouvelle synchronisation (toutes les 2 min).
    if [ $((i % 12)) -eq 0 ]; then
      kubectl --context "k3d-$c" -n cattle-system rollout status deploy/rancher-webhook --timeout=3m || true
      kubectl --context k3d-rancher -n fleet-default patch gitrepo demo-app --type merge \
        -p "{\"spec\":{\"forceSyncGeneration\":$i}}"
    fi
    sleep 10
  done
  kubectl --context "k3d-$c" -n demo rollout status deploy/web --timeout=5m
  echo "✅ application déployée par Fleet sur $c"
done
kubectl --context k3d-rancher -n fleet-default get gitrepo demo-app -o wide
