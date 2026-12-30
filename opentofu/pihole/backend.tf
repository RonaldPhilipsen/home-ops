# The state is the secret tfstate-default-pihole in the cluster, see "The state" in
# ../README.md. Your workstation uses this file. tofu-controller writes a
# backend_override.tf with the same secret and lock, and that replaces this block.
terraform {
  backend "kubernetes" {
    namespace      = "tofu-pihole"
    secret_suffix  = "pihole"
    config_path    = "../../kubeconfig"
    config_context = "admin@kubernetes"
  }
}
