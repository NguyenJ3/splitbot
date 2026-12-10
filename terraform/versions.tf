terraform {
  required_version = ">= 1.6"

  # State lives next to the app data, so /srv/homelab is the one folder to back up or move.
  backend "local" {
    path = "/srv/homelab/terraform/terraform.tfstate"
  }

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.36"
    }
  }
}

provider "kubernetes" {
  config_path = pathexpand(var.kubeconfig_path)
}
