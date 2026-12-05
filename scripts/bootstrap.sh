#!/usr/bin/env bash
# Run on the MicroK8s node after `ansible-playbook ansible/site.yml`.
# Builds the first image, configures Vault, and hands the cluster to Argo CD.
set -euo pipefail

cd "$(dirname "$0")/.."
KUBECTL="${KUBECTL:-microk8s kubectl}"
TAG="$(grep -E '^  tag:' helm/vessel-tracker/values-dev.yaml | sed -E 's/.*"(.*)".*/\1/')"

echo "==> Building and pushing vessel-tracker:${TAG} to the MicroK8s registry"
docker build --build-arg APP_VERSION="$TAG" -t "localhost:32000/vessel-tracker:${TAG}" app
docker push "localhost:32000/vessel-tracker:${TAG}"

echo "==> Configuring Vault"
KUBECTL="$KUBECTL" ./vault/configure-vault.sh

echo "==> Applying the Argo CD root application (the last manual kubectl step)"
$KUBECTL apply -f argocd/root-app.yaml

echo "==> Waiting for dev to sync and become healthy (up to 10 minutes)"
status=""
for _ in $(seq 1 60); do
  status="$($KUBECTL -n argocd get application vessel-tracker-dev \
    -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null || true)"
  echo "    vessel-tracker-dev: ${status:-pending}"
  [[ "$status" == "Synced/Healthy" ]] && break
  sleep 10
done

if [[ "$status" != "Synced/Healthy" ]]; then
  echo "ERROR: vessel-tracker-dev did not become Synced/Healthy. Investigate with:" >&2
  echo "  $KUBECTL -n argocd get applications" >&2
  echo "  $KUBECTL -n vessel-dev get pods,events" >&2
  exit 1
fi

echo
echo "Done. Prod is deliberately NOT auto-synced: open Argo CD, review the diff for"
echo "vessel-tracker-prod and press Sync. Then run ./scripts/smoke-test.sh vessel-dev"
