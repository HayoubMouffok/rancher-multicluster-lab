#!/usr/bin/env bash
# Importe prod-a et prod-b dans Rancher, de façon déclarative (objets Kubernetes, sans clic ni appel d'API).
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
k() { kubectl --context k3d-rancher "$@"; }

for c in "${MANAGED[@]}"; do
  cat <<EOF | k apply -f -
apiVersion: provisioning.cattle.io/v1
kind: Cluster
metadata:
  name: $c
  namespace: fleet-default
  labels:
    env: prod
spec: {}
EOF
done

for c in "${MANAGED[@]}"; do
  # Identifiant interne du cluster (c-m-xxxx), puis URL du manifeste d'enregistrement.
  for i in $(seq 1 60); do
    id=$(k -n fleet-default get clusters.provisioning.cattle.io "$c" -o jsonpath='{.status.clusterName}' 2>/dev/null || true)
    if [ -n "$id" ]; then
      url=$(k -n "$id" get clusterregistrationtokens.management.cattle.io default-token -o jsonpath='{.status.manifestUrl}' 2>/dev/null || true)
      token=$(k -n "$id" get clusterregistrationtokens.management.cattle.io default-token -o jsonpath='{.status.token}' 2>/dev/null || true)
      # Les versions récentes de Rancher renvoient l'URL avec un emplacement {token} à compléter.
      if [[ "$url" == *"{token}"* ]]; then
        if [ -n "$token" ]; then url=${url//\{token\}/$token}; else url=""; fi
      fi
    fi
    [ -n "${url:-}" ] && break
    [ "$i" -eq 60 ] && { echo "Pas de jeton d'enregistrement pour $c"; exit 1; }
    sleep 5
  done
  echo "$c -> $id"
  # Certificat auto-signé du lab : -k, comme la commande "insecure" proposée par Rancher.
  # Le manifeste peut mettre quelques secondes à être servi après la création du jeton.
  for i in $(seq 1 30); do
    code=$(curl -sk --resolve "$(rancher_host):443:$(lb_ip)" -o "/tmp/import-$c.yaml" -w '%{http_code}' "$url" || true)
    [ "$code" = 200 ] && [ -s "/tmp/import-$c.yaml" ] && break
    [ "$i" -eq 30 ] && { echo "Manifeste indisponible ($code) : $url"; exit 1; }
    sleep 10
  done
  kubectl --context "k3d-$c" apply -f "/tmp/import-$c.yaml"
  url=""
done

echo "Attente : clusters importés et connectés"
for c in "${MANAGED[@]}"; do
  id=$(k -n fleet-default get clusters.provisioning.cattle.io "$c" -o jsonpath='{.status.clusterName}')
  if ! k wait "clusters.management.cattle.io/$id" --for=condition=Ready --timeout=15m; then
    kubectl --context "k3d-$c" -n cattle-system get pods -o wide || true
    kubectl --context "k3d-$c" -n cattle-system logs -l app=cattle-cluster-agent --tail=50 || true
    exit 1
  fi
  echo "✅ $c géré par Rancher"
done
