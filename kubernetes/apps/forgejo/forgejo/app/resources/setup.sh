#!/bin/sh
# Runs before Forgejo at each start: writes app.ini, updates the database,
# registers the runners, creates the Renovate account and adds the Authelia login source.
set -eu

/usr/local/bin/docker-setup.sh
mkdir -p "$GITEA_CUSTOM/public"
cp /setup/robots.txt "$GITEA_CUSTOM/public/robots.txt"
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

# The account of Renovate. It is restricted, so it sees only the repositories
# that have it as a collaborator. Nobody needs the password: Renovate uses an
# access token (kubernetes/apps/renovate/renovate-operator/config).
if ! forgejo admin user list | awk '$2 == "renovate" { found = 1 } END { exit !found }'; then
  forgejo admin user create --username renovate --fullname Renovate \
    --email renovate@git.rphilipsen.nl --random-password \
    --must-change-password=false --restricted >/dev/null ||
    echo "warning: renovate account not created"
fi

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
