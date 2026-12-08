terraform {
  required_version = ">= 1.11"
}

variable "host" {
  description = "SSH destination"
  type        = string
}

variable "name" {
  description = "Name of the directory in files"
  type        = string
}

variable "files" {
  description = "Directory with lib.sh and one directory for each service"
  type        = string
}

variable "settings" {
  description = "Values for the deployment script. A change starts a deployment."
  type        = map(string)
  default     = {}
}

variable "secrets" {
  description = "Secret values for the deployment script. OpenTofu cannot detect a change."
  type        = map(string)
  default     = {}
  ephemeral   = true
  sensitive   = true
}

resource "terraform_data" "deploy" {
  triggers_replace = {
    host     = var.host
    settings = var.settings
    files = {
      for file in setunion(["lib.sh"], [for file in fileset("${var.files}/${var.name}", "*") : "${var.name}/${file}"]) :
      file => filesha256("${var.files}/${file}")
    }
  }

  provisioner "local-exec" {
    command = "${path.module}/push.sh"

    # The secrets are sensitive, so OpenTofu hides the output of push.sh. If the
    # script fails, the error still shows the output. Never print a secret there.
    environment = {
      NAS_HOST = var.host
      FILES    = var.files
      SERVICE  = var.name
      SETTINGS = jsonencode(merge(var.settings, var.secrets))
    }
  }
}
