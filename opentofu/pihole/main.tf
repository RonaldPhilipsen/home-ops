# external-dns writes the local DNS and CNAME records, so they are not here.
# Blocky mirrors the lists, domains and upstreams. When you change them, also
# change kubernetes/apps/network/blocky/app/resources/config.yml.

# The password comes from the environment variable PIHOLE_PASSWORD
provider "pihole" {
  url = var.pihole_url
}

locals {
  pihole_upstreams = [
    "1.1.1.1",
    "1.0.0.1",
    "9.9.9.11",
    "149.112.112.11",
    "149.112.112.112",
    "9.9.9.9",
    "208.67.222.222",
    "208.67.220.220",
  ]

  # URL => comment
  pihole_lists = {
    block = {
      "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts"                                                                = "Migrated from /etc/pihole/adlists.list"
      "https://raw.githubusercontent.com/PolishFiltersTeam/KADhosts/master/KADhosts.txt"                                                = null
      "https://raw.githubusercontent.com/FadeMind/hosts.extras/master/add.Spam/hosts"                                                   = null
      "https://v.firebog.net/hosts/static/w3kbl.txt"                                                                                    = null
      "https://adaway.org/hosts.txt"                                                                                                    = null
      "https://v.firebog.net/hosts/AdguardDNS.txt"                                                                                      = null
      "https://v.firebog.net/hosts/Admiral.txt"                                                                                         = null
      "https://raw.githubusercontent.com/anudeepND/blacklist/master/adservers.txt"                                                      = null
      "https://s3.amazonaws.com/lists.disconnect.me/simple_ad.txt"                                                                      = null
      "https://v.firebog.net/hosts/Easylist.txt"                                                                                        = null
      "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext"                                   = null
      "https://raw.githubusercontent.com/FadeMind/hosts.extras/master/UncheckyAds/hosts"                                                = null
      "https://raw.githubusercontent.com/bigdargon/hostsVN/master/hosts"                                                                = null
      "https://v.firebog.net/hosts/Easyprivacy.txt"                                                                                     = null
      "https://v.firebog.net/hosts/Prigent-Ads.txt"                                                                                     = null
      "https://raw.githubusercontent.com/FadeMind/hosts.extras/master/add.2o7Net/hosts"                                                 = null
      "https://raw.githubusercontent.com/crazy-max/WindowsSpyBlocker/master/data/hosts/spy.txt"                                         = null
      "https://hostfiles.frogeye.fr/firstparty-trackers-hosts.txt"                                                                      = null
      "https://raw.githubusercontent.com/DandelionSprout/adfilt/master/Alternate%20versions%20Anti-Malware%20List/AntiMalwareHosts.txt" = null
      "https://osint.digitalside.it/Threat-Intel/lists/latestdomains.txt"                                                               = null
      "https://s3.amazonaws.com/lists.disconnect.me/simple_malvertising.txt"                                                            = null
      "https://v.firebog.net/hosts/Prigent-Crypto.txt"                                                                                  = null
      "https://raw.githubusercontent.com/FadeMind/hosts.extras/master/add.Risk/hosts"                                                   = null
      "https://phishing.army/download/phishing_army_blocklist_extended.txt"                                                             = null
      "https://gitlab.com/quidsup/notrack-blocklists/raw/master/notrack-malware.txt"                                                    = null
      "https://v.firebog.net/hosts/RPiList-Malware.txt"                                                                                 = null
      "https://v.firebog.net/hosts/RPiList-Phishing.txt"                                                                                = null
      "https://raw.githubusercontent.com/Spam404/lists/master/main-blacklist.txt"                                                       = null
      "https://raw.githubusercontent.com/AssoEchap/stalkerware-indicators/master/generated/hosts"                                       = null
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.lgwebos-onlydomains.txt"                                = "lg webos"
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.lgwebos.txt"                                            = null
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.txt"                                                       = null
    }
    allow = {
      "https://raw.githubusercontent.com/anudeepND/whitelist/master/domains/whitelist.txt"  = null
      "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/native.tiktok.txt" = null
    }
  }

  pihole_lists_flat = merge([
    for type, lists in local.pihole_lists : {
      for address, comment in lists : "${type}/${address}" => { type = type, address = address, comment = comment }
    }
  ]...)

  # type/kind/domain => comment
  pihole_domains = {
    "allow/exact/fpt.live.com"         = "Added from Query Log"
    "deny/exact/nl.info.lgsmartad.com" = "Added from Query Log"
  }
}

# The provider writes its own default for every setting that is not listed here.
# An update of the provider can change a default, so list all settings.
resource "pihole_config_dns" "this" {
  block_esni           = true
  block_ttl            = 2
  blocking_active      = true
  blocking_mode        = "NULL"
  # Answer reverse lookups of private addresses locally. Pi-hole knows the
  # local records itself, and the gateway serves no DNS, so nothing upstream
  # can answer them.
  bogus_priv           = true
  cache_optimizer      = 3600
  cache_size           = 10000
  cname_deep_inspect   = true
  dnssec               = true
  domain_local         = true
  domain_name          = "rphilipsen.nl"
  domain_needed        = false
  expand_hosts         = false
  icloud_private_relay = true
  interface            = ""
  listening_mode       = "ALL"
  mozilla_canary       = true
  pihole_ptr           = "PI.HOLE"
  port                 = 53
  query_logging        = true
  rate_limit_count     = 5000
  rate_limit_interval  = 60
  reply_when_busy      = "ALLOW"
}

# nginx on the NAS serves the web interface and the API on 443 with a Let's
# Encrypt certificate, and passes the requests to 127.0.0.1:81. Pi-hole's own
# web server sends the password in clear, so it listens on localhost only.
# A change of port, domain or threads restarts pihole-FTL, which stops DNS on
# the NAS for a few seconds. Like pihole_config_dns, the resource names all
# settings, because the provider writes its default for each missing one.
resource "pihole_config_webserver" "this" {
  domain          = "pihole.rphilipsen.nl"
  port            = "127.0.0.1:81o"
  threads         = 50
  serve_all       = false
  session_timeout = 1800
  session_restore = true
  interface_boxed = true
  interface_theme = "default-auto"
}

resource "pihole_dns_upstream" "this" {
  for_each = toset(local.pihole_upstreams)
  upstream = each.value

  lifecycle {
    precondition {
      condition     = length(local.pihole_upstreams) >= 2
      error_message = "Pi-hole needs at least two upstream servers. The cluster and the LAN use it for DNS."
    }
  }
}

resource "pihole_list" "this" {
  for_each = local.pihole_lists_flat
  type     = each.value.type
  address  = each.value.address
  comment  = each.value.comment
}

resource "pihole_domain" "this" {
  for_each = local.pihole_domains
  type     = split("/", each.key)[0]
  kind     = split("/", each.key)[1]
  domain   = split("/", each.key)[2]
  comment  = each.value
}

import {
  for_each = var.import_pihole ? toset(["dns"]) : toset([])
  to       = pihole_config_dns.this
  id       = each.value
}

import {
  for_each = var.import_pihole ? toset(["webserver"]) : toset([])
  to       = pihole_config_webserver.this
  id       = each.value
}

import {
  for_each = var.import_pihole ? toset(local.pihole_upstreams) : toset([])
  to       = pihole_dns_upstream.this[each.value]
  id       = each.value
}

import {
  for_each = var.import_pihole ? local.pihole_lists_flat : {}
  to       = pihole_list.this[each.key]
  id       = each.key
}

import {
  for_each = var.import_pihole ? local.pihole_domains : {}
  to       = pihole_domain.this[each.key]
  id       = each.key
}
