# The parts of the NAS that need root. Apply this from your workstation, because
# the cluster must not have your sudo password.

variable "nas_host" {
  description = "SSH destination of the NAS. Your SSH client supplies the user, the key and the host key."
  type        = string
  default     = "172.16.20.7"
}

# The provider talks to the 1Password desktop app. OP_ACCOUNT names the account.
provider "onepassword" {}

# Not in the Kubernetes vault, because the cluster can read that vault
ephemeral "onepassword_item" "nas" {
  vault = "Personal"
  title = "nas"
}

locals {
  files = { for service in ["nginx", "garage"] : service => "${path.module}/files/${service}" }
}

resource "terraform_data" "nginx" {
  triggers_replace = {
    host  = var.nas_host
    files = { for file in fileset(local.files.nginx, "*") : file => filesha256("${local.files.nginx}/${file}") }
  }

  provisioner "local-exec" {
    command = "${path.module}/deploy.sh"

    # The password is sensitive, so OpenTofu hides the output of deploy.sh. If the
    # script fails, the error still shows the output. Never print a secret there.
    environment = {
      SUDO_PASSWORD = ephemeral.onepassword_item.nas.password
      NAS_HOST      = var.nas_host
      FILES         = local.files.nginx
    }
  }
}

moved {
  from = terraform_data.install
  to   = terraform_data.nginx
}

resource "terraform_data" "garage" {
  triggers_replace = {
    host  = var.nas_host
    files = { for file in fileset(local.files.garage, "*") : file => filesha256("${local.files.garage}/${file}") }
  }

  provisioner "local-exec" {
    command = "${path.module}/deploy.sh"

    environment = {
      SUDO_PASSWORD = ephemeral.onepassword_item.nas.password
      NAS_HOST      = var.nas_host
      FILES         = local.files.garage
    }
  }

  # One service at a time
  depends_on = [terraform_data.nginx]
}
