# Read-only access to this app's own secrets and nothing else.
path "secret/data/vessel-tracker/*" {
  capabilities = ["read"]
}
