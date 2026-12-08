terraform {
  required_version = ">= 1.11"

  required_providers {
    external = {
      source  = "hashicorp/external"
      version = "~> 2.3"
    }
    onepassword = {
      source  = "1Password/onepassword"
      version = "~> 3.5"
    }
    # Not in the OpenTofu registry, so the source names the Terraform registry
    pihole = {
      source  = "registry.terraform.io/dklesev/pihole"
      version = "1.0.9"
    }
  }
}
