# Where Terraform keeps its state (its record of what it deployed).
# It's a local file next to the app data, so /srv/homelab is the one folder to
# back up or move. It contains .env values like the Google secret: never commit it.
#
# Terraform loads every .tf file in this folder, so this block applies
# automatically. A configuration can have only one backend block.
terraform {
  backend "local" {
    path = "/srv/homelab/terraform/terraform.tfstate"
  }
}
