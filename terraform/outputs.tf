output "splitbot_url" {
  value = "https://${var.tailscale_host}"
}

output "ntfy_server_for_phones" {
  value = "https://${var.tailscale_host}:8443"
}

output "jellyfin_url" {
  value = var.enable_jellyfin ? "https://${var.tailscale_host}:10000" : null
}

output "tailscale_serve_commands" {
  description = "Run these once on the server to publish the apps over HTTPS"
  value = join("\n", compact([
    "sudo tailscale serve --bg --https 443 http://localhost:${var.splitbot_node_port}",
    "sudo tailscale serve --bg --https 8443 http://localhost:${var.ntfy_node_port}",
    var.enable_jellyfin ? "sudo tailscale serve --bg --https 10000 http://localhost:${var.jellyfin_node_port}" : "",
  ]))
}
