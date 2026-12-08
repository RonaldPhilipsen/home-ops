terraform {
  required_version = ">= 1.11"
}

variable "host" {
  description = "SSH destination"
  type        = string
}

variable "files" {
  description = "Directory with install.sh and the files that it installs"
  type        = string
}

variable "sudo_password" {
  description = "Sudo password of the SSH user on the host"
  type        = string
  ephemeral   = true
  sensitive   = true
}

resource "terraform_data" "install" {
  triggers_replace = {
    host  = var.host
    files = { for file in fileset(var.files, "*") : file => filesha256("${var.files}/${file}") }
  }

  provisioner "local-exec" {
    command = "${path.module}/deploy.sh"

    # The password is sensitive, so OpenTofu hides the output of deploy.sh. If the
    # script fails, the error still shows the output. Never print a secret there.
    environment = {
      SUDO_PASSWORD = var.sudo_password
      NAS_HOST      = var.host
      FILES         = var.files
    }
  }
}
