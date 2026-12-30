# The state is the secret tfstate-default-services in the cluster, see "The state" in
# ../README.md. Your workstation uses this file. tofu-controller writes a
# backend_override.tf with the same secret and lock, and that replaces this block.
terraform {
  backend "kubernetes" {
    namespace      = "tofu-services"
    secret_suffix  = "services"
    config_path    = "../../kubeconfig"
    config_context = "admin@kubernetes"
  }
}
