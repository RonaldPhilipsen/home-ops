# The state is the secret tfstate-default-host in the cluster, see "The state" in
# ../README.md. No controller runs host.
terraform {
  backend "kubernetes" {
    namespace      = "tofu-workstation"
    secret_suffix  = "host"
    config_path    = "../../kubeconfig"
    config_context = "admin@kubernetes"
  }
}
