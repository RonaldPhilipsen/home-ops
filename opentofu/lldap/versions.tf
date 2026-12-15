terraform {
  required_version = ">= 1.11"

  required_providers {
    lldap = {
      source  = "tasansga/lldap"
      version = "0.5.0"
    }
  }
}
