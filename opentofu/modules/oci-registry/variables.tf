variable "host" {
  description = "SSH destination"
  type        = string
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
