locals {
  ntfy_config = yamlencode({
    "base-url"          = "https://${var.tailscale_host}:8443"
    "cache-file"        = "/var/cache/ntfy/cache.db"
    "cache-duration"    = "72h"
    "upstream-base-url" = "https://ntfy.sh" # instant pushes on iPhone
    "behind-proxy"      = true
  })
}

resource "kubernetes_config_map_v1" "ntfy" {
  metadata {
    name      = "ntfy-config"
    namespace = local.ns
  }
  data = {
    "server.yml" = local.ntfy_config
  }
}

resource "kubernetes_deployment_v1" "ntfy" {
  metadata {
    name      = "ntfy"
    namespace = local.ns
  }
  spec {
    replicas = 1
    strategy {
      type = "Recreate"
    }
    selector {
      match_labels = { app = "ntfy" }
    }
    template {
      metadata {
        labels = { app = "ntfy" }
        # restart ntfy when its config changes
        annotations = { "checksum/config" = sha256(local.ntfy_config) }
      }
      spec {
        container {
          name  = "ntfy"
          image = var.ntfy_image
          args  = ["serve"]
          port {
            container_port = 80
          }
          volume_mount {
            name       = "config"
            mount_path = "/etc/ntfy"
          }
          volume_mount {
            name       = "cache"
            mount_path = "/var/cache/ntfy"
          }
          readiness_probe {
            http_get {
              path = "/v1/health"
              port = 80
            }
          }
          resources {
            requests = { cpu = "10m", memory = "32Mi" }
            limits   = { memory = "256Mi" }
          }
        }
        volume {
          name = "config"
          config_map {
            name = kubernetes_config_map_v1.ntfy.metadata[0].name
          }
        }
        volume {
          name = "cache"
          host_path {
            path = "${var.data_root}/ntfy"
            type = "DirectoryOrCreate"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "ntfy" {
  metadata {
    name      = "ntfy"
    namespace = local.ns
  }
  spec {
    type     = "NodePort"
    selector = { app = "ntfy" }
    port {
      port        = 80
      target_port = 80
      node_port   = var.ntfy_node_port
    }
  }
}
