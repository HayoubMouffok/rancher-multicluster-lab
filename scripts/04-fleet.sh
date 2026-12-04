#!/usr/bin/env bash
# Déploie l'application sur tous les clusters "env=prod" avec Fleet (GitOps intégré à Rancher).
set -euo pipefail
# shellcheck source=env.sh
source "$(dirname "$0")/env.sh"
REV="${GITHUB_SHA:-main}"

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
    sleep 10
  done
  kubectl --context "k3d-$c" -n demo rollout status deploy/web --timeout=5m
  echo "✅ application déployée par Fleet sur $c"
done
kubectl --context k3d-rancher -n fleet-default get gitrepo demo-app -o wide
