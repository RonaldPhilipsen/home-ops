locals {
  # Add a domain only after its transfer to OVH is complete. The import fails for
  # a domain that is not at OVH.
  #
  # ds_records holds the DNSSEC key of the zone at Cloudflare (DNS > Settings >
  # DNSSEC). An incorrect key makes the domain unreachable. An empty list means
  # that OpenTofu does not manage the DS records of the domain.
  domains = {
    "lisro.nl" = {
      ds_records = []
    }
    "philipsen.dev" = {
      ds_records = []
    }
    "rphilipsen.nl" = {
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
