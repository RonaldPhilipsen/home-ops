# The delegation of the domains that are registered at OVH: the name servers and
# the DS records. The DNS records themselves are at Cloudflare. The registration,
# its renewal and the contacts are only in the OVH control panel.
#
# Do not use the resource ovh_domain_name here. It orders a domain when OpenTofu
# creates it, and it ends the registration when OpenTofu destroys it.

# The credentials come from the environment variables OVH_CLIENT_ID and
# OVH_CLIENT_SECRET
provider "ovh" {
  endpoint = "ovh-eu"
}

locals {
  active = { for name, domain in local.domains : name => domain if domain.at_ovh }
  signed = { for name, domain in local.active : name => domain if length(domain.ds_records) > 0 }
}

# A transferred domain already has name servers, so each run adopts them. This
# also restores a lost state.
import {
  for_each = local.active
  to       = ovh_domain_name_servers.this[each.key]
  id       = each.key
}

import {
  for_each = local.signed
  to       = ovh_domain_ds_records.this[each.key]
  id       = each.key
}

resource "ovh_domain_name_servers" "this" {
  for_each = local.active
  domain   = each.key

  dynamic "servers" {
    for_each = local.name_servers
    content {
      host = servers.value
    }
  }

  lifecycle {
    # A destroy sets the name servers of OVH, and the domain goes offline
    prevent_destroy = true
  }
}

resource "ovh_domain_ds_records" "this" {
  for_each = local.signed
  domain   = each.key

  dynamic "ds_records" {
    for_each = each.value.ds_records
    content {
      tag        = ds_records.value.tag
      algorithm  = ds_records.value.algorithm
      flags      = ds_records.value.flags
      public_key = ds_records.value.public_key
    }
  }

  # The key belongs to the zone at Cloudflare
  depends_on = [ovh_domain_name_servers.this]
}
