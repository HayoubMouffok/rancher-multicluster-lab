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

# Jeton d'API Rancher (compte admin du lab) : sert à récupérer l'URL complète du manifeste d'enregistrement.
H=$(rancher_host); R=(--resolve "$H:443:$(lb_ip)")
api_token=$(curl -sk "${R[@]}" -H 'Content-Type: application/json' -X POST "https://$H/v3-public/localProviders/local?action=login" \
  -d "{\"username\":\"admin\",\"password\":\"$RANCHER_PASSWORD\"}" | jq -r '.token // empty')
[ -n "$api_token" ] || { echo "Connexion à l'API Rancher impossible"; exit 1; }

for c in "${MANAGED[@]}"; do
  url=""
  for i in $(seq 1 60); do
    id=$(k -n fleet-default get clusters.provisioning.cattle.io "$c" -o jsonpath='{.status.clusterName}' 2>/dev/null || true)
    if [ -n "$id" ]; then
      reg=$(curl -sk "${R[@]}" -H "Authorization: Bearer $api_token" "https://$H/v3/clusterregistrationtokens?clusterId=$id")
      url=$(echo "$reg" | jq -r '[.data[] | .manifestUrl // empty][0] // empty')
      token=$(echo "$reg" | jq -r '[.data[] | .token // empty][0] // empty')
      # Selon la version, l'URL contient un emplacement {token} à compléter.
      if [[ "$url" == *"{token}"* ]]; then
        if [ -n "$token" ]; then url=${url//\{token\}/$token}; else url=""; fi
      fi
    fi
    [ -n "$url" ] && break
    if [ "$i" -eq 60 ]; then
      echo "Pas de jeton d'enregistrement pour $c"; echo "$reg" | jq '.data[] | del(.links, .actions)' || true
      k -n "$id" get clusterregistrationtokens.management.cattle.io -o yaml || true
      exit 1
    fi
    sleep 5
  done
  echo "$c -> $id"
  for i in $(seq 1 30); do
    code=$(curl -sk "${R[@]}" -o "/tmp/import-$c.yaml" -w '%{http_code}' "$url" || true)
    [ "$code" = 200 ] && [ -s "/tmp/import-$c.yaml" ] && break
    [ "$i" -eq 30 ] && { echo "Manifeste indisponible ($code)"; exit 1; }
    sleep 10
  done
  kubectl --context "k3d-$c" apply -f "/tmp/import-$c.yaml"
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
