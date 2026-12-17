# The groups of LLDAP and their members. Users, passwords and email addresses
# are only in LLDAP.

# The default is for the runner in the cluster. LLDAP cannot serve HTTPS itself,
# and https://ldap.rphilipsen.nl needs an Authelia login. workstation.sh sets
# the address of a port-forward.
variable "lldap_http_url" {
  description = "The address of the LLDAP API"
  type        = string
  default     = "http://lldap.security.svc.cluster.local:17170"
}

# The password comes from the environment variable LLDAP_PASSWORD
provider "lldap" {
  http_url = var.lldap_http_url
  # Required, but the provider uses it only to change passwords
  ldap_url = "ldaps://lldap.security.svc.cluster.local:6360"
  base_dn  = "dc=rphilipsen,dc=nl"
}

data "lldap_groups" "live" {}

locals {
  all_groups = merge(local.builtin_groups, local.groups)
  live_ids   = { for group in data.lldap_groups.live.groups : group.display_name => group.id }
  undeclared = setsubtract(keys(local.live_ids), keys(local.all_groups))
}

# The provider cannot add a member who is already in the group, so each run
# adopts the groups that exist. This also restores a lost state.
import {
  for_each = { for name, id in local.live_ids : name => id if contains(keys(local.groups), name) }
  to       = lldap_group.this[each.key]
  id       = each.value
}

import {
  for_each = { for name, id in local.live_ids : name => id if contains(keys(local.all_groups), name) }
  to       = lldap_group_memberships.this[each.key]
  id       = each.value
}

resource "lldap_group" "this" {
  for_each     = local.groups
  display_name = each.key
}

# Removes members that are not in groups.tf
resource "lldap_group_memberships" "this" {
  for_each = local.all_groups
  group_id = try(lldap_group.this[each.key].id, local.live_ids[each.key])
  user_ids = each.value

  lifecycle {
    precondition {
      condition     = contains(local.builtin_groups.lldap_admin, "admin")
      error_message = "The user admin must stay in lldap_admin. OpenTofu logs in with it."
    }
  }
}

# Only a warning in the plan
check "undeclared_groups" {
  assert {
    condition     = length(local.undeclared) == 0
    error_message = "These groups are in LLDAP but not in groups.tf: ${join(", ", local.undeclared)}"
  }
}
