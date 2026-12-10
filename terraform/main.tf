resource "kubernetes_namespace_v1" "home" {
  metadata {
    name = var.namespace
  }
}

# SplitBot's settings, read from OpenBao at secret/splitbot during each run.
# "ephemeral" means Terraform uses the values but never saves them in its state file.
ephemeral "vault_kv_secret_v2" "splitbot" {
  mount = "secret"
  name  = "splitbot"
}

locals {
  ns = kubernetes_namespace_v1.home.metadata[0].name

  # NTFY_URL and DB_PATH are dropped because the deployment sets them itself.
  splitbot_env = {
    for key, value in ephemeral.vault_kv_secret_v2.splitbot.data : key => value
    if !contains(["NTFY_URL", "DB_PATH"], key)
  }
}
