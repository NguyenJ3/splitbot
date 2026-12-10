resource "kubernetes_namespace_v1" "home" {
  metadata {
    name = var.namespace
  }
}

locals {
  ns = kubernetes_namespace_v1.home.metadata[0].name

  # Read ../.env as KEY=value lines. Skips blanks and comments.
  # NTFY_URL and DB_PATH are dropped because the deployment sets them itself.
  env_lines = [
    for line in split("\n", file(var.env_file)) : trimspace(line)
    if trimspace(line) != "" && !startswith(trimspace(line), "#") && strcontains(line, "=")
  ]
  splitbot_env = {
    for line in local.env_lines :
    trimspace(split("=", line)[0]) => trimspace(join("=", slice(split("=", line), 1, length(split("=", line)))))
    if !contains(["NTFY_URL", "DB_PATH"], trimspace(split("=", line)[0]))
  }
}
