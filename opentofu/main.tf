module "oci_registry" {
  source = "./modules/oci-registry"

  host               = var.nas_host
  sudo_password      = ephemeral.onepassword_item.nas.password
  oidc_client_secret = ephemeral.onepassword_item.zot.password

  zot = {
    # renovate: datasource=github-release-attachments depName=project-zot/zot
    version = "v2.1.24"
    sha256  = "274b2999fe584d44a8bd004ad60450141d07edbe8763dd840e5daa17dc5776e4"
  }
  flux = {
    # renovate: datasource=github-release-attachments depName=fluxcd/flux2
    version = "v2.10.1"
    sha256  = "da18ddb25c9614405d9e2f13ad014fd660bfcbe7218674cabf9325db73f811e2"
  }
}
