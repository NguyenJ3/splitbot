resource "kubernetes_secret_v1" "splitbot_env" {
  metadata {
    name      = "splitbot-env"
    namespace = local.ns
  }
  # Write-only: sent to Kubernetes but never stored in Terraform's state.
  # Terraform only resends it when the revision changes.
  data_wo          = local.splitbot_env
  data_wo_revision = var.secrets_revision
}

resource "kubernetes_deployment_v1" "splitbot" {
  metadata {
    name      = "splitbot"
    namespace = local.ns
  }
  spec {
    replicas = 1 # SQLite: keep this at 1
    strategy {
      type = "Recreate"
    }
    selector {
      match_labels = { app = "splitbot" }
    }
    template {
      metadata {
        labels = { app = "splitbot" }
        # restart the app when its secrets change
        annotations = { "splitbot/secrets-revision" = tostring(var.secrets_revision) }
      }
      spec {
        security_context {
          run_as_user  = 10001
          run_as_group = 10001
          fs_group     = 10001
        }
        container {
          name              = "splitbot"
          image             = var.splitbot_image
          image_pull_policy = "Never" # built locally and imported into k3s
          env_from {
            secret_ref {
              name = kubernetes_secret_v1.splitbot_env.metadata[0].name
            }
          }
          env {
            name  = "DB_PATH"
            value = "/data/splitbot.db"
          }
          env {
            name  = "NTFY_URL"
            value = "http://${kubernetes_service_v1.ntfy.metadata[0].name}.${local.ns}.svc.cluster.local"
          }
          port {
            container_port = 8000
          }
          volume_mount {
            name       = "data"
            mount_path = "/data"
          }
          readiness_probe {
            http_get {
              path = "/login"
              port = 8000
            }
          }
          liveness_probe {
            http_get {
              path = "/login"
              port = 8000
            }
            initial_delay_seconds = 10
            period_seconds        = 30
          }
          resources {
            requests = { cpu = "50m", memory = "128Mi" }
            limits   = { memory = "512Mi" }
          }
          security_context {
            allow_privilege_escalation = false
          }
        }
        volume {
          name = "data"
          # Create it first: sudo mkdir -p /srv/homelab/splitbot && sudo chown 10001:10001 /srv/homelab/splitbot
          host_path {
            path = "${var.data_root}/splitbot"
            type = "Directory"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "splitbot" {
  metadata {
    name      = "splitbot"
    namespace = local.ns
  }
  spec {
    type     = "NodePort"
    selector = { app = "splitbot" }
    port {
      port        = 80
      target_port = 8000
      node_port   = var.splitbot_node_port
    }
  }
}
