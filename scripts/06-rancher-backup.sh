#!/usr/bin/env bash
# PRA : sauvegarde de la configuration Rancher (utilisateurs, clusters, projets) avec rancher-backup.
set -euo pipefail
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

