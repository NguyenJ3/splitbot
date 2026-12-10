# Lets Terraform read SplitBot's settings and nothing else.
path "secret/data/splitbot" {
  capabilities = ["read"]
}
