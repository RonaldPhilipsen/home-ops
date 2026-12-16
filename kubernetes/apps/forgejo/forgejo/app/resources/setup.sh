#!/bin/sh
# Runs before Forgejo at each start: writes app.ini, updates the database,
# registers the runners, creates the accounts of Renovate and Konflate and adds the Authelia login source.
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

# The accounts of Renovate and Konflate. They are restricted, so they see only
# public repositories and those that have them as a collaborator. Nobody needs the
# passwords, because both use an access token (kubernetes/apps/renovate/
# renovate-operator/config and kubernetes/apps/flux-system/konflate).
account() {
  forgejo admin user list | awk -v name="$1" '$2 == name { found = 1 } END { exit !found }' ||
    forgejo admin user create --username "$1" --fullname "$2" \
      --email "$1@git.rphilipsen.nl" --random-password \
      --must-change-password=false --restricted >/dev/null ||
    echo "warning: $1 account not created"
}
account renovate Renovate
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
