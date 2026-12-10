terraform {
  # 1.11+ for write-only attributes, so secrets never land in the state file
  required_version = ">= 1.11"

  # The state backend is in backend.tf.

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 3.2.1" # data_wo on kubernetes_secret_v1 (3.2.1 fixed a data_wo bug)
    }
    vault = {
      # Works with OpenBao, which speaks the same API
      source  = "hashicorp/vault"
      version = ">= 5.0" # ephemeral vault_kv_secret_v2
    }
  }
}

provider "kubernetes" {
  config_path = pathexpand(var.kubeconfig_path)
}

# OpenBao. The token is the read-only one from terraform/openbao/README.md step 9.
provider "vault" {
  address = var.openbao_addr
  token   = trimspace(file(pathexpand(var.openbao_token_file)))
}
