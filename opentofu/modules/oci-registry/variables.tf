variable "host" {
  description = "SSH destination"
  type        = string
}

variable "sudo_password" {
  description = "Sudo password of the SSH user on the host"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "oidc_client_secret" {
  description = "Secret of the zot client in Authelia"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "github_actions_password" {
  description = "Password of the github-actions user, which pushes the signed manifests"
  type        = string
  ephemeral   = true
  sensitive   = true
}

variable "arch" {
  description = "Architecture of the release binaries"
  type        = string
  default     = "arm64"
}

variable "zot" {
  description = "Zot release and the SHA-256 of zot-linux-<arch>"
  type        = object({ version = string, sha256 = string })
}

variable "flux" {
  description = "Flux CLI release and the SHA-256 of flux_<version>_linux_<arch>.tar.gz"
  type        = object({ version = string, sha256 = string })
}
