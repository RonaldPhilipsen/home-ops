# The state is the secret tfstate-default-netcup in the cluster, see "The state" in
# ../README.md. No controller runs netcup.
terraform {
  backend "kubernetes" {
    namespace      = "tofu-workstation"
    secret_suffix  = "netcup"
    config_path    = "../../kubeconfig"
    config_context = "admin@kubernetes"
  }
}
