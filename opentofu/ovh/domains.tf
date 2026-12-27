locals {
  # Add a domain only after its transfer to OVH is complete. The import fails for
  # a domain that is not at OVH.
  #
  # ds_records holds the DNSSEC key of the zone at Cloudflare (DNS > Settings >
  # DNSSEC). An incorrect key makes the domain unreachable. An empty list means
  # that OpenTofu does not manage the DS records of the domain. For a domain
  # with the stage "signed", the key comes from deSEC and this list is ignored.
  #
  # desec is the stage of the move from Cloudflare to deSEC. Move one stage at a
  # time, see "Move a domain to deSEC" in README.md:
  #   off        Cloudflare serves the domain
  #   zone       deSEC has the zone and its records, but Cloudflare serves it
  #   delegated  the name servers at OVH are those of deSEC
  #   signed     OVH also has the DS record, so resolvers check DNSSEC
  domains = {
    # deSEC refuses a second domain until philipsen.dev is signed: the limit of
    # the account grows with each signed domain.
    "lisro.nl" = {
      desec      = "off"
      ds_records = []
    }
    "philipsen.dev" = {
      desec      = "signed"
      ds_records = []
    }
    # Stays at Cloudflare for the tunnel, external-dns and the certificates
    "rphilipsen.nl" = {
      desec = "off"
      ds_records = [{
        tag        = 2371
        algorithm  = "ECDSAP256SHA256"
        flags      = "KEY_SIGNING_KEY"
        public_key = "mdsswUyr3DPW132mOi8V9xESWE8jTo0dxCjjnopKl+GqJxpVXckHAeF+KkxLbxILfDLUT0rAK9iUzy1L53eKGQ=="
      }]
    }
  }

  # Cloudflare gave the same pair to all three zones
  cloudflare_name_servers = ["aitana.ns.cloudflare.com", "norm.ns.cloudflare.com"]
  desec_name_servers      = ["ns1.desec.io", "ns2.desec.org"]
}
