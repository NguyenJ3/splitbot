# Lets Terraform read SplitBot's settings and nothing else.
path "secret/data/splitbot" {
  capabilities = ["read"]
}

# The Terraform Vault provider swaps this token for a short-lived child token
# on every run (child tokens can never have more access than this one).
path "auth/token/create" {
  capabilities = ["update"]
}
