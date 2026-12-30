# Who can use what. Authelia and the apps check these groups, see
# kubernetes/apps/security/authelia/app/config/configuration.yaml.
#
# A user must exist in LLDAP before you add the name here. If you remove a
# group, OpenTofu deletes it. LLDAP cannot nest groups, so administrators are
# in both groups of an app.
locals {
  groups = {
    # Apps for people
    immich        = ["lisa", "ronald245"]
    hass          = ["lisa", "ronald245"]
    matrix        = ["lisa", "ronald245"]
    trek          = ["lisa", "ronald245"]
    trek_admin    = ["ronald245"]
    forgejo       = ["ronald245"]
    forgejo_admin = ["ronald245"]
    # Members of lldap_admin are the administrators in Silo
    silo = ["lisa", "ronald245"]

    # ai: Turnstone. ai_admin: administrator in Turnstone, and ToolHive. The MCP
    # tools behind both control Home Assistant, the network and Flux, so
    # ai_admin is almost as powerful as cluster_admin.
    ai       = ["lisa", "ronald245"]
    ai_admin = ["lisa", "ronald245"]

    # Sonarr, Radarr, Prowlarr, Lidarr, qBittorrent and SABnzbd
    downloads = ["lisa", "ronald245"]

    # Grafana as viewer, and the pages for metrics, logs, traces and flows
    observability = ["ronald245"]

    # Flux, Renovate, VerneMQ, Restfox, pgAdmin, and administrator in Zot and
    # Grafana
    cluster_admin = ["ronald245"]

    # The settings of Jellyfin, which are not in Git, use these names
    JellyfinAdministrator = ["ronald245"]
    JellyfinUsers         = ["lisa", "ronald245"]

    # Old groups. Remove them when the apps use the groups above.
    grafana-admins = ["ronald245"]
    grafana-write  = []
    immich_users   = ["lisa", "ronald245"]
  }

  # LLDAP creates these groups itself, so OpenTofu manages only the members.
  # They give rights in LLDAP.
  builtin_groups = {
    lldap_admin = ["admin", "ronald245"]
    # Authelia logs in as authelia_bind. This group can search all users and
    # groups, and set a new password for everybody who is not in lldap_admin.
    # So an administrator cannot reset their password in Authelia. They change
    # it in LLDAP.
    lldap_password_manager = ["authelia_bind"]
    lldap_strict_readonly  = []
  }
}
