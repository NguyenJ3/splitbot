variable "kubeconfig_path" {
  description = "kubeconfig for the k3s cluster"
  type        = string
  default     = "~/.kube/config"
}

variable "namespace" {
  description = "Namespace everything runs in"
  type        = string
  default     = "home"
}

variable "tailscale_host" {
  description = "The server's Tailscale name, e.g. j-server.tail4aad0f.ts.net (no trailing dot)"
  type        = string
}

variable "env_file" {
  description = "SplitBot settings file, turned into a Kubernetes Secret"
  type        = string
  default     = "../.env"
}

variable "data_root" {
  description = "Folder on the server holding all app data. Outside k3s, so it survives a k3s reinstall."
  type        = string
  default     = "/srv/homelab"
}

variable "splitbot_image" {
  description = "Locally built SplitBot image. Bump the tag on every rebuild."
  type        = string
  default     = "splitbot:1"
}

variable "ntfy_image" {
  type    = string
  default = "binwiederhier/ntfy:latest"
}

variable "splitbot_node_port" {
  type    = number
  default = 30800
}

variable "ntfy_node_port" {
  type    = number
  default = 30080
}

# --- Jellyfin (optional) ---

variable "enable_jellyfin" {
  description = "Also run Jellyfin"
  type        = bool
  default     = false
}

variable "jellyfin_media_path" {
  description = "Folder on the server with your movies and shows (mounted read-only)"
  type        = string
  default     = "/srv/media"
}

variable "jellyfin_hw_transcode" {
  description = "Pass /dev/dri into Jellyfin for Intel/AMD hardware transcoding"
  type        = bool
  default     = false
}

variable "jellyfin_node_port" {
  type    = number
  default = 30096
}

variable "timezone" {
  type    = string
  default = "America/Chicago"
}
