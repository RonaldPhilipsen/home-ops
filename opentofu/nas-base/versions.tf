terraform {
  required_version = ">= 1.11"

  required_providers {
    onepassword = {
      source  = "1Password/onepassword"
      version = "~> 3.5"
    }
  }
}
