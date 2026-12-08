terraform {
  required_version = ">= 1.11"

  required_providers {
    # Not in the OpenTofu registry, so the source names the Terraform registry
    pihole = {
      source  = "registry.terraform.io/dklesev/pihole"
      version = "1.0.9"
    }
  }
}
