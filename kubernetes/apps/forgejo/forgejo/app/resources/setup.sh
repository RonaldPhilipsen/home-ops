#!/bin/sh
# Runs before Forgejo at each start: writes app.ini, installs the theme, updates
# the database, registers the runners, creates the accounts of Renovate and Konflate
# and adds the Authelia login source.
set -eu

/usr/local/bin/docker-setup.sh
mkdir -p "$GITEA_CUSTOM/public"
cp /setup/robots.txt "$GITEA_CUSTOM/public/robots.txt"

# The theme stays on the data volume, so only a new version needs GitHub. If
# the download fails, keep the old files, so that git starts anyway.
install_theme() {
  curl -fsSL --retry 2 --max-time 30 -o /tmp/theme.tar.gz "$THEME_URL" &&
    echo "$THEME_SHA256  /tmp/theme.tar.gz" | sha256sum -c - >/dev/null &&
    mkdir -p "$GITEA_CUSTOM/public/assets/css" &&
    tar -xzf /tmp/theme.tar.gz -C "$GITEA_CUSTOM/public/assets/css" &&
    echo "$THEME_SHA256" >"$GITEA_CUSTOM/theme.sha256"
}
if [ "$(cat "$GITEA_CUSTOM/theme.sha256" 2>/dev/null)" != "$THEME_SHA256" ]; then
  install_theme || echo "warning: theme not installed"
fi

forgejo migrate

# The runners, with the secrets that the runner pods use. A scope limits the
# runner to one repository. This is safe to repeat. Without a runner only the
# jobs wait, so git starts anyway.
register() {
  forgejo forgejo-cli actions register --name "$1" --scope "$2" --keep-labels \
    --secret-file "/runners/$1/token" >/dev/null ||
    echo "warning: $1 not registered"
}
register forgejo-runner ""
register forgejo-runner-docker ""
register forgejo-runner-light ""
# Its jobs can reach the Omada controller
register forgejo-runner-omada ronald245/omada
# Its jobs can reach the registries with the Flux manifests
register forgejo-runner-home-ops ronald245/home-ops
# Its jobs can reach the S3 API of Garage, to deploy the website
register forgejo-runner-site ronald245/Site
# The same runner as forgejo-runner-site, to upload the pages of the plugin
register forgejo-runner-jellyfin ronald245/grayjay-jellyfin-plugin
# The same runner again, to upload the slides to the website
register forgejo-runner-slides ronald245/slides

# The accounts of Renovate and Konflate. They are restricted, so they see only
# public repositories and those that have them as a collaborator. Nobody needs the
# passwords, because all use an access token (kubernetes/apps/renovate/
# renovate-operator/config and kubernetes/apps/flux-system/konflate).
account() {
  forgejo admin user list | awk -v name="$1" '$2 == name { found = 1 } END { exit !found }' ||
    forgejo admin user create --username "$1" --fullname "$2" \
      --email "$1@git.rphilipsen.nl" --random-password \
      --must-change-password=false --restricted >/dev/null ||
    echo "warning: $1 account not created"
}
account renovate Renovate
# Manages the webhooks of the Renovate operator. Add it as a collaborator with
# admin access to each repository that has the account "renovate".
account renovate-webhook "Renovate webhooks"
account konflate Konflate

set -- --name authelia --provider openidConnect \
  --key forgejo --secret "$OIDC_CLIENT_SECRET" \
  --auto-discover-url https://auth.rphilipsen.nl/.well-known/openid-configuration \
  --scopes email --scopes profile --scopes groups \
  --group-claim-name groups --admin-group forgejo_admin

sources=$(forgejo admin auth list)
id=$(echo "$sources" | awk '$2 == "authelia" { print $1 }')
if [ -z "$id" ]; then
  # First start: without the source nobody can log in, so fail and try again
  forgejo admin auth add-oauth "$@"
else
  # Forgejo checks the address of Authelia here. If Authelia is down, keep the
  # saved source, so that git starts anyway.
  forgejo admin auth update-oauth --id "$id" "$@" ||
    echo "warning: Authelia login source not updated"
fi
