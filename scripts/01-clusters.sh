#!/usr/bin/env bash
# Crée 3 clusters k3s multi-nœuds (k3d) sur un même réseau Docker :
#   - rancher : cluster de gestion (1 serveur + 1 agent)
#   - prod-a et prod-b : clusters gérés (1 serveur + 2 agents chacun)
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"

docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET"

# Version Kubernetes compatible avec la dernière version stable de Rancher (lue dans le chart).
helm repo add rancher-stable https://releases.rancher.com/server-charts/stable >/dev/null
helm repo update >/dev/null
kv=$(helm show chart rancher-stable/rancher | awk -F': ' '/^kubeVersion/{print $2}')
max=$(echo "$kv" | grep -oE '<[[:space:]]*1\.[0-9]+' | grep -oE '[0-9]+$' || true)
minor=$(( ${max:-34} - 1 ))
tag=$(curl -s "https://hub.docker.com/v2/repositories/rancher/k3s/tags?name=v1.${minor}.&page_size=100" \
  | jq -r '.results[].name' | grep -E "^v1\.${minor}\.[0-9]+-k3s1$" | sort -V | tail -1)
echo "Rancher kubeVersion: ${kv:-?} -> image rancher/k3s:${tag}"
echo "K3S_IMAGE=rancher/k3s:${tag}" >> "${GITHUB_ENV:-/dev/null}"

create() { # nom agents [options k3d]
  local name=$1 agents=$2; shift 2
  k3d cluster create "$name" --image "rancher/k3s:${tag}" --network "$NET" \
    --servers 1 --agents "$agents" --wait --timeout 600s "$@"
}
# Le load balancer du cluster rancher doit exposer le port 443 (ingress de Rancher).
create rancher 1 -p "8443:443@loadbalancer"
# prod-a : etcd embarqué (au lieu de SQLite) pour les snapshots etcd du PRA, toutes les 6 h.
create prod-a 2 --k3s-arg "--cluster-init@server:0" \
  --k3s-arg "--etcd-snapshot-schedule-cron=0 */6 * * *@server:0" --k3s-arg "--etcd-snapshot-retention=8@server:0"
create prod-b 2

for c in rancher "${MANAGED[@]}"; do
  kubectl --context "k3d-$c" wait --for=condition=Ready nodes --all --timeout=180s
done
k3d cluster list
