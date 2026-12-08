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

resource "terraform_data" "install" {
  triggers_replace = {
    host  = var.nas_host
    files = { for file in fileset("${path.module}/files", "*") : file => filesha256("${path.module}/files/${file}") }
  }

  provisioner "local-exec" {
    command = "${path.module}/deploy.sh"

    # The password is sensitive, so OpenTofu hides the output of deploy.sh. If the
    # script fails, the error still shows the output. Never print a secret there.
    environment = {
      SUDO_PASSWORD = ephemeral.onepassword_item.nas.password
      NAS_HOST      = var.nas_host
      FILES         = "${path.module}/files"
    }
  }
}
