resource "kubernetes_namespace_v1" "openbao" {
  metadata {
    name = "openbao"
  }
}

locals {
  ns = kubernetes_namespace_v1.openbao.metadata[0].name

  # Single server, data stored with OpenBao's built-in (raft) storage.
  # TLS is off because OpenBao only listens on the server's 127.0.0.1 and inside the cluster.
  config = <<-EOT
    ui            = true
    disable_mlock = true

    api_addr     = "http://127.0.0.1:8200"
    cluster_addr = "http://127.0.0.1:8201"

    # Tokens may last up to a year (the default cap is 32 days)
    default_lease_ttl = "768h"
    max_lease_ttl     = "8760h"

    listener "tcp" {
      address     = "0.0.0.0:8200"
      tls_disable = true
    }

    storage "raft" {
      path    = "/openbao/data"
      node_id = "openbao-0"
    }
  EOT

  # Healthy as long as the process answers, even while sealed,
  # so Kubernetes doesn't restart it while it waits to be unsealed.
  health_path = "/v1/sys/health?uninitcode=200&sealedcode=200&standbyok=true"
}

resource "kubernetes_config_map_v1" "openbao" {
  metadata {
    name      = "openbao-config"
    namespace = local.ns
  }
  data = {
    "config.hcl" = local.config
  }
}

resource "kubernetes_deployment_v1" "openbao" {
  metadata {
    name      = "openbao"
    namespace = local.ns
  }
  spec {
    replicas = 1
    strategy {
      type = "Recreate"
    }
    selector {
      match_labels = { app = "openbao" }
    }
    template {
      metadata {
        labels      = { app = "openbao" }
        annotations = { "checksum/config" = sha256(local.config) }
      }
      spec {
        security_context {
          run_as_user     = var.openbao_uid
          run_as_group    = var.openbao_uid
          run_as_non_root = true
        }
        container {
          name    = "openbao"
          image   = var.openbao_image
          command = ["bao", "server", "-config=/openbao/config/config.hcl"]
          env {
            # So "bao" commands run through kubectl exec reach this server
            name  = "BAO_ADDR"
            value = "http://127.0.0.1:8200"
          }
          env {
            name  = "HOME"
            value = "/tmp"
          }
          port {
            name           = "api"
            container_port = 8200
            # Reachable from the server itself only, for Terraform. Not from the LAN.
            host_ip   = "127.0.0.1"
            host_port = var.listen_port
          }
          volume_mount {
            name       = "config"
            mount_path = "/openbao/config"
            read_only  = true
          }
          volume_mount {
            name       = "data"
            mount_path = "/openbao/data"
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
          readiness_probe {
            http_get {
              path = local.health_path
              port = 8200
            }
            period_seconds = 10
          }
          liveness_probe {
            http_get {
              path = local.health_path
              port = 8200
            }
            initial_delay_seconds = 30
            period_seconds        = 30
          }
          resources {
            requests = { cpu = "50m", memory = "128Mi" }
            limits   = { memory = "512Mi" }
          }
          security_context {
            allow_privilege_escalation = false
            capabilities {
              drop = ["ALL"]
            }
          }
        }
        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.openbao.metadata[0].name
          }
        }
        volume {
          name = "data"
          # Create it first: sudo mkdir -p /srv/homelab/openbao && sudo chown 10002:10002 /srv/homelab/openbao
          host_path {
            path = "${var.data_root}/openbao"
            type = "Directory"
          }
        }
        volume {
          name = "tmp"
          empty_dir {}
        }
      }
    }
  }
}

# For apps inside the cluster that may read from OpenBao later
resource "kubernetes_service_v1" "openbao" {
  metadata {
    name      = "openbao"
    namespace = local.ns
  }
  spec {
    selector = { app = "openbao" }
    port {
      name        = "api"
      port        = 8200
      target_port = 8200
    }
  }
}
