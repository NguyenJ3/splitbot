output "openbao_address_on_server" {
  value = "http://127.0.0.1:${var.listen_port}"
}

output "openbao_address_in_cluster" {
  value = "http://openbao.openbao.svc.cluster.local:8200"
}
