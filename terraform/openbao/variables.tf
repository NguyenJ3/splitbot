variable "kubeconfig_path" {
  description = "kubeconfig for the k3s cluster"
  type        = string
  default     = "~/.kube/config"
}

variable "data_root" {
  description = "Folder on the server holding all app data"
  type        = string
  default     = "/srv/homelab"
}

variable "openbao_image" {
  description = "OpenBao image. Pin a version tag once it's running (see README)."
  type        = string
  default     = "quay.io/openbao/openbao:latest"
}

variable "openbao_uid" {
  description = "User OpenBao runs as. /srv/homelab/openbao must be owned by this user."
  type        = number
  default     = 10002
}

variable "listen_port" {
  description = "Port on the server's 127.0.0.1 where OpenBao answers (not reachable from the network)"
  type        = number
  default     = 8200
}
