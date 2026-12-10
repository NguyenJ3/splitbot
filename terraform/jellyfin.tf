# Optional: set enable_jellyfin = true in terraform.tfvars

resource "kubernetes_deployment_v1" "jellyfin" {
  count = var.enable_jellyfin ? 1 : 0
  metadata {
    name      = "jellyfin"
    namespace = local.ns
  }
  spec {
    replicas = 1
    strategy {
      type = "Recreate"
    }
    selector {
      match_labels = { app = "jellyfin" }
    }
    template {
      metadata {
        labels = { app = "jellyfin" }
      }
      spec {
        container {
          name  = "jellyfin"
          image = "jellyfin/jellyfin:latest"
          port {
            container_port = 8096
          }
          env {
            name  = "TZ"
            value = var.timezone
          }
          volume_mount {
            name       = "config"
            mount_path = "/config"
          }
          volume_mount {
            name       = "cache"
            mount_path = "/cache"
          }
          volume_mount {
            name       = "media"
            mount_path = "/media"
            read_only  = true
          }
          dynamic "volume_mount" {
            for_each = var.jellyfin_hw_transcode ? [1] : []
            content {
              name       = "dri"
              mount_path = "/dev/dri"
            }
          }
          security_context {
            privileged = var.jellyfin_hw_transcode # simplest way to use /dev/dri
          }
          readiness_probe {
            http_get {
              path = "/health"
              port = 8096
            }
          }
          liveness_probe {
            http_get {
              path = "/health"
              port = 8096
            }
            initial_delay_seconds = 60
            period_seconds        = 30
          }
          resources {
            requests = { cpu = "250m", memory = "512Mi" }
            limits   = { memory = "4Gi" }
          }
        }
        volume {
          name = "config"
          host_path {
            path = "${var.data_root}/jellyfin"
            type = "DirectoryOrCreate"
          }
        }
        volume {
          name = "cache"
          empty_dir {}
        }
        volume {
          name = "media"
          host_path {
            path = var.jellyfin_media_path
            type = "Directory"
          }
        }
        dynamic "volume" {
          for_each = var.jellyfin_hw_transcode ? [1] : []
          content {
            name = "dri"
            host_path {
              path = "/dev/dri"
            }
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "jellyfin" {
  count = var.enable_jellyfin ? 1 : 0
  metadata {
    name      = "jellyfin"
    namespace = local.ns
  }
  spec {
    type     = "NodePort"
    selector = { app = "jellyfin" }
    port {
      port        = 8096
      target_port = 8096
      node_port   = var.jellyfin_node_port
    }
  }
}
