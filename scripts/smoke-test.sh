#!/usr/bin/env bash
# End-to-end check: the pod got its secret from Vault, the API rejects a bad
# key, and accepts the real one. Usage: ./scripts/smoke-test.sh [namespace]
set -euo pipefail

NS="${1:-vessel-dev}"
KUBECTL="${KUBECTL:-microk8s kubectl}"
PORT=18080

API_KEY="$($KUBECTL -n vault exec vault-0 -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN="${VAULT_TOKEN:-root}" \
  vault kv get -field=api_key secret/vessel-tracker/config)"

echo "==> Waiting for pods in $NS to be Ready (app + vault-agent sidecar, 2/2)"
$KUBECTL -n "$NS" wait --for=condition=Ready pod -l app.kubernetes.io/name=vessel-tracker --timeout=120s
$KUBECTL -n "$NS" get pods -l app.kubernetes.io/name=vessel-tracker

$KUBECTL -n "$NS" port-forward svc/vessel-tracker "$PORT:80" >/dev/null 2>&1 &
PF_PID=$!
trap 'kill $PF_PID 2>/dev/null || true' EXIT

BASE="http://127.0.0.1:$PORT"
for _ in $(seq 1 20); do  # wait up to 10s for the port-forward to accept connections
  curl -s -o /dev/null "$BASE/healthz" && break
  sleep 0.5
done

check() { # name expected_code actual_code
  if [[ "$2" == "$3" ]]; then echo "PASS  $1 ($3)"; else echo "FAIL  $1 (expected $2, got $3)"; exit 1; fi
}

check "readiness"     200 "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/readyz")"
check "bad key"       401 "$(curl -s -o /dev/null -w '%{http_code}' -H 'X-API-Key: wrong' "$BASE/positions")"
check "report position" 201 "$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-Key: $API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{"vessel_id":"CGS-001","lat":47.56,"lon":-52.71,"speed_knots":12.5,"heading_deg":90}' \
  "$BASE/positions")"
check "read position" 200 "$(curl -s -o /dev/null -w '%{http_code}' -H "X-API-Key: $API_KEY" "$BASE/positions/CGS-001")"

echo "All checks passed in $NS."
