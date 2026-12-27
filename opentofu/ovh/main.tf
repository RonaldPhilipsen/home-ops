# The delegation of the domains that are registered at OVH: the name servers and
# the DS records. The DNS records themselves are at deSEC (desec.tf) or at
# Cloudflare. The registration, its renewal and the contacts are only in the OVH
# control panel.
#
# Do not use the resource ovh_domain_name here. It orders a domain when OpenTofu
# creates it, and it ends the registration when OpenTofu destroys it.

# The credentials come from the environment variables OVH_CLIENT_ID and
# OVH_CLIENT_SECRET
provider "ovh" {
  endpoint = "ovh-eu"
}

locals {
  # deSEC signs with one key. Its DNSKEY record is "flags protocol algorithm key",
  # and its DS record starts with the tag.
  desec_ds_records = {
    for name, zone in desec_domain.this : name => [
      for key in zone.keys : {
        tag        = tonumber(split(" ", key.ds[0])[0])
        algorithm  = local.dnssec_algorithms[split(" ", key.dnskey)[2]]
        flags      = "KEY_SIGNING_KEY"
        public_key = join("", slice(split(" ", key.dnskey), 3, length(split(" ", key.dnskey))))
      } if key.managed && startswith(key.dnskey, "257 ")
    ]
  }
  dnssec_algorithms = {
    "8"  = "RSASHA256"
    "10" = "RSASHA512"
    "13" = "ECDSAP256SHA256"
    "14" = "ECDSAP384SHA384"
    "15" = "ED25519"
  }

  # Only the names, because the keys of a new zone are not known in the plan
  signed = toset([
    for name, domain in local.domains : name
    if local.stage[name] == 3 || (local.stage[name] < 2 && length(domain.ds_records) > 0)
  ])
}

# A transferred domain already has name servers, so each run adopts them. This
# also restores a lost state.
import {
  for_each = local.domains
  to       = ovh_domain_name_servers.this[each.key]
  id       = each.key
}

import {
  for_each = local.signed
  to       = ovh_domain_ds_records.this[each.key]
  id       = each.key
}

resource "ovh_domain_name_servers" "this" {
  for_each = local.domains
  domain   = each.key

  dynamic "servers" {
    for_each = local.stage[each.key] >= 2 ? local.desec_name_servers : local.cloudflare_name_servers
    content {
      host = servers.value
    }
  }

  lifecycle {
    # A destroy sets the name servers of OVH, and the domain goes offline
    prevent_destroy = true
  }

  # deSEC must have the records before it serves the domain
  depends_on = [desec_records.this]
}

resource "ovh_domain_ds_records" "this" {
  for_each = local.signed
  domain   = each.key

  dynamic "ds_records" {
    for_each = local.stage[each.key] == 3 ? local.desec_ds_records[each.key] : local.domains[each.key].ds_records
    content {
      tag        = ds_records.value.tag
      algorithm  = ds_records.value.algorithm
      flags      = ds_records.value.flags
      public_key = ds_records.value.public_key
    }
  }

  # The key belongs to the zone at these name servers
  depends_on = [ovh_domain_name_servers.this]
}
