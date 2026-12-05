#!/usr/bin/env bash
# Configures Vault for the lab: KV v2 secret, Kubernetes auth, a least-privilege
# policy and a role bound to the app's service account. Safe to re-run.
#
# Runs every command inside the vault-0 pod, so no local Vault CLI is needed.
set -euo pipefail

KUBECTL="${KUBECTL:-microk8s kubectl}"
NS=vault
POD=vault-0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

vault_exec() { $KUBECTL -n "$NS" exec -i "$POD" -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN="${VAULT_TOKEN:-root}" "$@"; }

echo "==> Waiting for Vault to be ready"
$KUBECTL -n "$NS" wait --for=condition=Ready "pod/$POD" --timeout=180s

echo "==> Enabling KV v2 at secret/ (dev mode already has it; ignore 'path is already in use')"
vault_exec vault secrets enable -path=secret kv-v2 2>/dev/null || true

# Re-runs keep the existing key, so running this again does not silently rotate
# it. The key is not printed: read it from Vault when you need it.
if [[ "${ROTATE_API_KEY:-0}" != "1" ]] \
  && vault_exec vault kv get -field=api_key secret/vessel-tracker/config >/dev/null 2>&1; then
  echo "==> App secret already exists; keeping it (ROTATE_API_KEY=1 replaces it)"
else
  echo "==> Writing the app secret (random key, generated here, never committed)"
  API_KEY="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)"
  vault_exec vault kv put secret/vessel-tracker/config api_key="$API_KEY" >/dev/null
  echo "    Read it with: $KUBECTL -n $NS exec $POD -- env VAULT_ADDR=http://127.0.0.1:8200 \\"
  echo "      VAULT_TOKEN=root vault kv get -field=api_key secret/vessel-tracker/config"
fi

echo "==> Enabling Kubernetes auth"
vault_exec vault auth enable kubernetes 2>/dev/null || true
vault_exec vault write auth/kubernetes/config \
  kubernetes_host="https://kubernetes.default.svc:443"

echo "==> Writing policy"
vault_exec vault policy write vessel-tracker - < "$SCRIPT_DIR/policies/vessel-tracker.hcl"

echo "==> Binding role to the vessel-tracker service account in dev and prod"
vault_exec vault write auth/kubernetes/role/vessel-tracker \
  bound_service_account_names=vessel-tracker \
  bound_service_account_namespaces=vessel-dev,vessel-prod \
  policies=vessel-tracker \
  ttl=1h

echo "==> Vault configured"
