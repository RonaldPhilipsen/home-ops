locals {
  # Set at_ovh to true after the transfer of the domain to OVH is complete.
  # OpenTofu ignores a domain until then.
  #
  # ds_records holds the DNSSEC key of the zone at Cloudflare (DNS > Settings >
  # DNSSEC). An incorrect key makes the domain unreachable. An empty list means
  # that OpenTofu does not manage the DS records of the domain.
  domains = {
    "lisro.nl" = {
      at_ovh     = false
      ds_records = []
    }
    "philipsen.dev" = {
      at_ovh     = false
      ds_records = []
    }
    "rphilipsen.nl" = {
      at_ovh = false
      ds_records = [{
        tag        = 2371
        algorithm  = "ECDSAP256SHA256"
        flags      = "KEY_SIGNING_KEY"
        public_key = "mdsswUyr3DPW132mOi8V9xESWE8jTo0dxCjjnopKl+GqJxpVXckHAeF+KkxLbxILfDLUT0rAK9iUzy1L53eKGQ=="
      }]
    }
  }

  # Cloudflare gave the same pair to all three zones
  name_servers = ["aitana.ns.cloudflare.com", "norm.ns.cloudflare.com"]
}
