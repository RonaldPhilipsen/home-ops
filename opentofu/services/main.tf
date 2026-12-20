# The parts of the NAS that the cluster manages. The scripts log in as the user
# tofu, see host.

terraform {
  required_version = ">= 1.11"
}

variable "nas_host" {
  description = "SSH destination of the NAS. The SSH client supplies the key and the host key."
  type        = string
  default     = "tofu@172.16.20.7"
}

variable "zot_oidc_client_secret" {
  description = "Secret of the zot client in Authelia"
  type        = string
  ephemeral   = true
  sensitive   = true
}

# tofu-controller can pass only strings from a secret
variable "garage_rpc_secret" {
  description = "RPC secret that all Garage nodes share"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "garage_admin_token" {
  description = "Token for the admin API of Garage"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "garage_metrics_token" {
  description = "Token for the metrics of Garage"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "otlp_nas_token" {
  description = "Bearer token of the NAS for the OTLP receiver in the cluster"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "cloudflare_api_token" {
  description = "Cloudflare token that can change the DNS records of rphilipsen.nl"
  type        = string
  ephemeral   = true
  sensitive   = true
}

locals {
  files = "${path.module}/files"
  arch  = "arm64"

  # OpenTofu does not store the secrets, so it cannot see that one changed. Raise
  # this number after you change a secret.
  secrets_revision = "1"
}

# The modules depend on each other, so that only one service changes at a time
module "zot" {
  source = "./service"

  host  = var.nas_host
  name  = "zot"
  files = local.files

  settings = {
    arch             = local.arch
    secrets_revision = local.secrets_revision
    # renovate: datasource=github-release-attachments depName=project-zot/zot
    version = "v2.1.24"
    sha256  = "274b2999fe584d44a8bd004ad60450141d07edbe8763dd840e5daa17dc5776e4"
  }
  secrets = { oidc_client_secret = var.zot_oidc_client_secret }
}

# Right after Zot, so that the agent runs before nginx and Garage send traces to
# it. If the agent fails, the chain stops before they start to trace. The agent
# can start before the other services: a failed scrape or a missing log file does
# no harm.
module "otelcol" {
  source = "./service"

  host  = var.nas_host
  name  = "otelcol"
  files = local.files

  settings = {
    arch             = local.arch
    secrets_revision = local.secrets_revision
    # renovate: datasource=github-release-attachments depName=open-telemetry/opentelemetry-collector-releases
    version = "v0.167.0"
    sha256  = "2d5c09d39b8bfb3d5d86c6d5646388ffbd59c08262129e1efa0e24a969ee14ad"
  }
  secrets = {
    token                = var.otlp_nas_token
    garage_metrics_token = var.garage_metrics_token
  }

  depends_on = [module.zot]
}

module "garage" {
  source = "./service"

  host  = var.nas_host
  name  = "garage"
  files = local.files

  settings = {
    arch             = local.arch
    secrets_revision = local.secrets_revision
    # renovate: datasource=docker depName=docker.io/dxflrs/garage
    version = "v2.6.0"
    digest  = "sha256:4b5a318fc9fe2fbec5d3af590eeafe05d83492e6411266fa0b9e215c20264013"
  }
  secrets = {
    rpc_secret    = var.garage_rpc_secret
    admin_token   = var.garage_admin_token
    metrics_token = var.garage_metrics_token
  }

  depends_on = [module.otelcol]
}

# Before nginx, because the sites need the certificate
module "certbot" {
  source = "./service"

  host  = var.nas_host
  name  = "certbot"
  files = local.files

  settings = {
    secrets_revision = local.secrets_revision
    # One certificate for each site
    sites = join(" ", sort(fileset("${local.files}/nginx", "*.rphilipsen.nl")))
  }
  secrets = { cloudflare_api_token = var.cloudflare_api_token }

  depends_on = [module.garage]
}

# After Zot and Garage, because the script tests the sites and the services behind them
module "nginx" {
  source = "./service"

  host  = var.nas_host
  name  = "nginx"
  files = local.files

  depends_on = [module.certbot]
}

module "pihole" {
  source = "./service"

  host  = var.nas_host
  name  = "pihole"
  files = local.files

  settings = {
    # renovate: datasource=github-releases depName=pi-hole/pi-hole
    core = "v6.7"
    # renovate: datasource=github-releases depName=pi-hole/web
    web = "v6.6.2"
    # renovate: datasource=github-releases depName=pi-hole/FTL
    ftl = "v6.9.1"
  }

  depends_on = [module.nginx]
}
