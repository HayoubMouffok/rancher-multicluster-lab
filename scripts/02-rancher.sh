#!/usr/bin/env bash
# Installe cert-manager puis Rancher sur le cluster de gestion.
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
k() { kubectl --context k3d-rancher "$@"; }
HOST=$(rancher_host)
: "${RANCHER_PASSWORD:?RANCHER_PASSWORD manquant}"

helm repo add jetstack https://charts.jetstack.io >/dev/null
helm repo update >/dev/null
helm upgrade --install cert-manager jetstack/cert-manager --kube-context k3d-rancher \
  -n cert-manager --create-namespace --set crds.enabled=true --wait --timeout 5m

helm upgrade --install rancher rancher-stable/rancher --kube-context k3d-rancher \
  -n cattle-system --create-namespace \
  --set hostname="$HOST" \
  --set bootstrapPassword="$RANCHER_PASSWORD" \
  --set replicas=1 \
  --set ingress.tls.source=rancher \
  --wait --timeout 10m

k -n cattle-system rollout status deploy/rancher --timeout=10m
# Rancher doit répondre sur son URL publique (celle qu'utiliseront les clusters gérés).
for i in $(seq 1 60); do
  curl -skf --resolve "$HOST:443:$(lb_ip)" "https://$HOST/ping" >/dev/null && { echo "Rancher répond sur https://$HOST"; break; }
  [ "$i" -eq 60 ] && { echo "Rancher injoignable"; k -n cattle-system get pods,ingress -o wide; exit 1; }
  sleep 10
done
k patch settings.management.cattle.io server-url --type merge -p "{\"value\":\"https://$HOST\"}"
