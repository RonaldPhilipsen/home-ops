variable "pihole_url" {
  description = "Base URL of Pi-hole."
  type        = string
  default     = "https://pihole.rphilipsen.nl"
}

variable "import_pihole" {
  description = "Adopt the settings that Pi-hole already has. Use it for the first apply and after you lose the state."
  type        = bool
  default     = false
}
