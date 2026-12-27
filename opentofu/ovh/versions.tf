terraform {
  required_version = ">= 1.11"

  required_providers {
    desec = {
      source  = "timofurrer/desec"
      version = "0.8.0"
    }
    ovh = {
      source  = "ovh/ovh"
      version = "2.27.0"
    }
  }
}
