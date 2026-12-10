# OpenBao has its own state file, separate from the apps.
terraform {
  backend "local" {
    path = "/srv/homelab/terraform/openbao.tfstate"
  }
}
