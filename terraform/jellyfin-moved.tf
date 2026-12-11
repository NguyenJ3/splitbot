# Jellyfin moved to its own repo (NguyenJ3/jellyfin). These blocks make
# Terraform forget the Jellyfin deployment and service WITHOUT deleting them,
# so the jellyfin repo can take them over. They do nothing if Jellyfin was
# never deployed from here. Safe to delete after one `terraform apply`.

removed {
  from = kubernetes_deployment_v1.jellyfin

  lifecycle {
    destroy = false
  }
}

removed {
  from = kubernetes_service_v1.jellyfin

  lifecycle {
    destroy = false
  }
}
