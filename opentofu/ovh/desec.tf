# The zones at deSEC. deSEC signs each zone with DNSSEC. The records come from
# external-dns (kubernetes/apps/network/external-dns-desec).

# The token comes from the environment variable DESEC_API_TOKEN
provider "desec" {}

locals {
  # The stage of each domain as a number. An unknown stage is an error.
  stage = { for name, domain in local.domains : name => index(["off", "zone", "delegated", "signed"], domain.desec) }

  desec_zones = toset([for name, stage in local.stage : name if stage >= 1])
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

# external-dns manages the records now. This block makes OpenTofu forget them
# without deleting them. Remove it after one run.
removed {
  from = desec_records.this

  lifecycle {
    destroy = false
  }
}
