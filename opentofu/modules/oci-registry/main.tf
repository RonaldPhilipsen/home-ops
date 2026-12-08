locals {
  files = "${path.module}/files"

  # Installed path => source file. The check block compares these.
  installed = {
    "/etc/zot/config.json"                              = "zot.json"
    "/etc/systemd/system/zot.service"                   = "zot.service"
    "/etc/systemd/system/flux-publish.service"          = "flux-publish.service"
    "/etc/systemd/system/flux-publish.timer"            = "flux-publish.timer"
    "/etc/nginx/sites-available/registry.rphilipsen.nl" = "registry.rphilipsen.nl.conf"
    "/usr/local/bin/flux-publish"                       = "flux-publish.sh"
  }

  expected = merge(
    { for path, file in local.installed : path => filesha256("${local.files}/${file}") },
    {
      "/usr/local/bin/zot"      = var.zot.sha256
      "unit:zot.service"        = "active"
      "unit:flux-publish.timer" = "active"
    },
  )
}

# The provisioner runs on create and on every change of the triggers. There is
# no destroy provisioner, because it would also run before each replacement.
resource "terraform_data" "install" {
  triggers_replace = {
    host  = var.host
    arch  = var.arch
    zot   = var.zot
    flux  = var.flux
    files = { for file in fileset(local.files, "*") : file => filesha256("${local.files}/${file}") }
  }

  provisioner "local-exec" {
    command = "${path.module}/deploy.sh"

    # The secrets are sensitive, so OpenTofu hides the output of deploy.sh. If the
    # script fails, the error still shows the output. Never print a secret there.
    environment = {
      SUDO_PASSWORD           = var.sudo_password
      ZOT_OIDC_CLIENT_SECRET  = var.oidc_client_secret
      GITHUB_ACTIONS_PASSWORD = var.github_actions_password
      NAS_HOST                = var.host
      FILES                   = local.files
      ARCH                    = var.arch
      ZOT_VERSION             = var.zot.version
      ZOT_SHA256              = var.zot.sha256
      FLUX_VERSION            = var.flux.version
      FLUX_SHA256             = var.flux.sha256
    }
  }
}

# Warns on plan and apply when someone changed the NAS by hand
check "drift" {
  data "external" "actual" {
    program    = ["${path.module}/inspect.sh"]
    query      = { host = var.host, names = join(" ", keys(local.expected)) }
    depends_on = [terraform_data.install]
  }

  assert {
    condition = data.external.actual.result == tomap(local.expected)
    error_message = format(
      "The NAS differs from this repository: %s. To repair it, run: tofu apply -replace=module.oci_registry.terraform_data.install",
      join(", ", [for name, value in local.expected : name if lookup(data.external.actual.result, name, "") != value]),
    )
  }
}
