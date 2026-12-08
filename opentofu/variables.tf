variable "nas_host" {
  description = "SSH destination of the NAS. Your SSH client supplies the user, the key and the host key."
  type        = string
  default     = "172.16.20.7"
}

variable "pihole_url" {
  description = "Base URL of Pi-hole. The password comes from PIHOLE_PASSWORD."
  type        = string
  default     = "https://pihole.rphilipsen.nl"
}

variable "import_pihole" {
  description = "Adopt the settings that Pi-hole already has. Use it for the first apply and after you lose the state."
  type        = bool
  default     = false
}
