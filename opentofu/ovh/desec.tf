# The zones at deSEC and their records. deSEC signs each zone with DNSSEC.

# The token comes from the environment variable DESEC_API_TOKEN
provider "desec" {}

locals {
  # The stage of each domain as a number. An unknown stage is an error.
  stage = { for name, domain in local.domains : name => index(["off", "zone", "delegated", "signed"], domain.desec) }

  desec_zones = toset([for name, stage in local.stage : name if stage >= 1])

  # All records of the zones. OpenTofu deletes other records.
  desec_records = {
    "lisro.nl" = concat(local.proton_mail["lisro.nl"], [
      { subname = "", type = "TXT", rdata = [
        "\"protonmail-verification=3b6ea0b5a4dbd525594530e5d44dff2084496004\"",
        "\"v=spf1 include:_spf.protonmail.ch mx ip6:2a02:58:cd:1300::/64 ~all\"",
      ] },
      { subname = "_dmarc", type = "TXT", rdata = ["\"v=DMARC1; p=none; rua=mailto:webmaster@rphilipsen.nl\""] },
    ])
    "philipsen.dev" = concat(local.proton_mail["philipsen.dev"], [
      { subname = "", type = "TXT", rdata = [
        "\"protonmail-verification=d7abbdc4f138cf2275556102351fd31dcc971cbd\"",
        "\"v=spf1 include:_spf.protonmail.ch ~all\"",
      ] },
      { subname = "_dmarc", type = "TXT", rdata = ["\"v=DMARC1; p=quarantine\""] },
    ])
  }

  # Proton Mail gives each domain its own name for the DKIM keys
  proton_dkim = {
    "lisro.nl"      = "dfonhvjxw3fn5cjklzxu7fnlatttxdmv52w6t5mk32mpf6q3k7hsq"
    "philipsen.dev" = "d3ogkv2g53bgxdramht4vnr4tfw5m66d252oubjpkv7x63bmpmmja"
  }
  proton_mail = {
    for name, id in local.proton_dkim : name => concat(
      [{ subname = "", type = "MX", rdata = ["10 mail.protonmail.ch.", "20 mailsec.protonmail.ch."] }],
      [for selector in ["protonmail", "protonmail2", "protonmail3"] : {
        subname = "${selector}._domainkey"
        type    = "CNAME"
        rdata   = ["${selector}.domainkey.${id}.domains.proton.ch."]
      }],
    )
  }
}

data "desec_domains" "live" {}

# Each run adopts the zones that exist. This also restores a lost state.
import {
  for_each = toset([for domain in data.desec_domains.live.domains : domain.name if contains(local.desec_zones, domain.name)])
  to       = desec_domain.this[each.key]
  id       = each.key
}

resource "desec_domain" "this" {
  for_each = local.desec_zones
  name     = each.key

  lifecycle {
    # A new zone has a new DNSSEC key, and the DS record at OVH is then incorrect
    prevent_destroy = true
  }
}

resource "desec_records" "this" {
  for_each  = local.desec_zones
  domain    = desec_domain.this[each.key].name
  exclusive = true
  rrsets    = [for record in local.desec_records[each.key] : merge(record, { ttl = 3600 })]
}
