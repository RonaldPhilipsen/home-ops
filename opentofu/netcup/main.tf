# The firewall policy "public" of the VPS at netcup. Only you run this directory,
# from your workstation, see "Firewall of the VPS" in README.md. The cluster must
# never have the token, because the token can also delete the disks of the VPS.
#
# SSH uses the WireGuard tunnel, so no rule here accepts it. The list of policies on
# the network interface of the VPS is only in the Server Control Panel (SCP). Do not
# manage that list here. In an emergency, you add a policy for SSH there, and an
# apply would then remove it while you need it.

# The token comes from the environment variable NETCUP_SCP_REFRESH_TOKEN
provider "netcup" {}

locals {
  # Do not change the name. The lookup below uses it to find the policy.
  policy_name = "public"

  # All rules accept incoming traffic. netcup drops all other incoming traffic as
  # soon as the first incoming rule exists, so there is no DROP rule at the end.
  # netcup keeps no state for UDP. The answers to our own requests need rules too.
  # A field that is not in a rule means "any".
  #
  # So the UDP rules here are wide. Anyone who sends from port 53 or 123 passes
  # them, to each UDP port of the VPS. The firewall on the VPS itself (nftables,
  # in the image vps-edge) keeps state and is the real filter. Do not make that
  # firewall wider because "netcup blocks it".
  rules = [
    # HTTPS
    { protocol = "TCP", destination_ports = "443" },
    # Towonel tunnel (QUIC)
    { protocol = "UDP", destination_ports = "51820" },
    # DNS answers
    { protocol = "UDP", source_ports = "53" },
    # Time answers (NTP)
    { protocol = "UDP", source_ports = "123" },
    # Ping and control messages. IPv6 does not work without ICMPv6.
    { protocol = "ICMP" },
    { protocol = "ICMPv6" },
    # WireGuard tunnel for the IPv6 of the home network
    { protocol = "UDP", destinations = ["159.195.20.131/32"], destination_ports = "51821" },
    # UDP answers to the devices at home over IPv6
    { protocol = "UDP", destinations = ["2a03:4000:20:367::/64"] },
  ]
}

data "netcup_scp_user_firewall_policies" "live" {
  user_id = var.user_id
  q       = local.policy_name

  lifecycle {
    postcondition {
      condition     = length([for policy in self.scp_user_firewall_policies : policy if policy.name == local.policy_name]) == 1
      error_message = "The SCP must have exactly one firewall policy with the name \"${local.policy_name}\". Nothing was changed."
    }
  }
}

# The first run adopts the policy. This also restores a lost state.
import {
  to = netcup_scp_user_firewall_policy.public
  id = join("/", [
    var.user_id,
    one([for policy in data.netcup_scp_user_firewall_policies.live.scp_user_firewall_policies : policy.id if policy.name == local.policy_name]),
  ])
}

resource "netcup_scp_user_firewall_policy" "public" {
  user_id     = var.user_id
  name        = local.policy_name
  description = "ingress"

  # The order is the order in the SCP
  rules = [
    for rule in local.rules : {
      direction         = "INGRESS"
      action            = "ACCEPT"
      protocol          = rule.protocol
      sources           = try(rule.sources, [])
      source_ports      = try(rule.source_ports, null)
      destinations      = try(rule.destinations, [])
      destination_ports = try(rule.destination_ports, null)
    }
  ]

  lifecycle {
    # Without the policy, the VPS has no incoming rule, and all its ports are open
    prevent_destroy = true

    # The provider does not show a port that is only in the SCP as a change
    postcondition {
      condition = alltrue([
        for index, rule in local.rules :
        try(self.rules[index].source_ports, null) == try(rule.source_ports, null) &&
        try(self.rules[index].destination_ports, null) == try(rule.destination_ports, null)
      ])
      error_message = "The ports of a rule in the SCP are not those in main.tf. If OpenTofu shows another error too, correct that one first. If not, remove the port in the SCP, or add it to main.tf."
    }
  }
}
