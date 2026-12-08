# OpenTofu

This directory holds the OpenTofu configuration for the NAS, 172.16.20.7. It manages the OCI registry (a container registry that can also hold manifests), the publisher that fills it, and the Pi-hole settings. It does not manage Garage, the other nginx sites, or the installation of Pi-hole itself.

## Registry and publisher

Zot is the registry. It listens on 127.0.0.1:5000, and nginx serves it as `https://registry.rphilipsen.nl`. Everyone on the LAN can read `home-ops/**`, because the Git repository is public. Only the `flux-publisher` and `github-actions` users can write, and only to `home-ops/manifests`.

A systemd timer runs `flux-publish` every minute. If `main` on GitHub has a new commit, the script pushes the `kubernetes/` directory to `home-ops/manifests`. It tags the artifact with the commit hash, and then it moves the `latest` tag. The registry keeps the 100 newest commits.

GitHub Actions can push to port 8443 as the `github-actions` user. The Actions runner also executes code from public pull requests, so nginx serves only `home-ops/manifests` on that port. The network policy of the runner blocks all other ports on the NAS and the rest of the LAN.

OpenTofu copies the files to the NAS with your SSH client and runs `install.sh` there with sudo. The publisher password is created on the NAS and stays there.

## Pi-hole

`pihole.tf` holds the upstream servers, the block and allow lists, the single domains, and the main DNS settings. These parts stay outside OpenTofu:

- The local DNS and CNAME records, because external-dns writes them.
- The groups and clients.
- The conditional forwarding, because the provider does not support it.
- The web server settings and the passwords.

Pi-hole downloads a new list at the next weekly update. To use it immediately, run `sudo pihole -g` on the NAS. Blocky mirrors the lists, so also change `kubernetes/apps/network/blocky/app/resources/config.yml`.

The provider has its own default for each DNS setting that `pihole_config_dns` does not name, and it writes all of them. Read the plan before you apply a change to that resource.

## Secrets and state

The 1Password provider reads the secrets from the 1Password desktop app each time you run OpenTofu. They are ephemeral values, so they are not in the plan or the state. `onepassword.tf` names the items.

Prepare your workstation once:

1. In the 1Password app, open Settings > Developer, and turn on "Integrate with 1Password SDKs".
2. Set `OP_ACCOUNT` to the ID of your account. In fish, run `set -Ux OP_ACCOUNT (op account list --format json | jq -r '.[0].account_uuid')`.

Create a login item with the name `nas` in the `Personal` vault, and store your sudo password for the NAS in its `password` field. Do not put it in the `Kubernetes` vault, because the cluster can read that vault.

Create a login item with the name `zot-github-actions` in the `Personal` vault, with a generated password. GitHub needs the same password as the secret `REGISTRY_PASSWORD` in the environment `registry`. Only the `main` branch can use that environment. If you change the password, also install the registry again with the command in "Repair manual changes".

The state is a local file, and Git ignores it. If you lose it, do the first install again. The registry keeps its password and its artifacts, and OpenTofu adopts the Pi-hole settings.

## Install or update

You need `jq`, the 1Password desktop app, and an SSH key that the NAS accepts. For the first install, run these commands:

```sh
cd opentofu
tofu init
tofu apply -var import_pihole=true
```

Make sure that the plan shows no changes to Pi-hole, only imports. The first plan also shows the warning `Check block assertion known after apply`. This is normal, because OpenTofu can compare the NAS only after the install.

For later changes, leave out the import, because it fails for a list that Pi-hole does not have yet:

```sh
tofu apply
```

To update Zot or the Flux CLI, change the version and the checksum in `main.tf`, and then apply again.

The name `registry.rphilipsen.nl` comes from `dnsendpoint-nas.yaml` in the cluster. If you build a new Pi-hole and a new cluster at the same time, add the record to Pi-hole by hand first.

`tofu destroy` deletes the lists, domains and upstream servers from Pi-hole, so DNS stops working. It does not uninstall the registry.

## Repair manual changes

For the registry, each plan compares the installed files and services with this directory. If they differ, the plan shows a warning with the names. To install the registry again, run this command:

```sh
tofu apply -replace=module.oci_registry.terraform_data.install
```

## Log in to the web page

Reading needs no login. For full access, open `https://registry.rphilipsen.nl` and sign in with Authelia. Members of the `lldap_admin` group are administrators. Other users can only read.

Command-line clients cannot use the Authelia login. Create an API key on the web page after you sign in. Then run `docker login registry.rphilipsen.nl` with your email address as the username and the key as the password.

The `password` field of the `zot` item in the `Kubernetes` vault holds the client secret. Authelia and Zot both use it. OpenTofu does not detect a new secret. If you change it, install the registry again with the command in "Repair manual changes".

Authelia runs in the cluster. If the cluster is down, use a local `admin` user. Create it on the NAS before you need it, and then restart Zot:

```sh
sudo htpasswd -B /etc/zot/htpasswd admin
sudo systemctl restart zot
```

## Publish when GitHub is down

Copy a clone of the repository to the NAS, for example to `/srv/home-ops`. The `flux-publisher` user must own the clone, because Git refuses a repository of another user. Then run this command on the NAS:

```sh
sudo -u flux-publisher env REPO_URL=/srv/home-ops DOCKER_CONFIG=/etc/flux-publisher \
    HOME=/var/lib/flux-publisher STATE_DIRECTORY=/var/lib/flux-publisher flux-publish
```

Push the same commits to GitHub when it is available again. If `main` on GitHub differs from the last published commit, the timer publishes the GitHub version.

## Roll back

Revert the commit on `main`. If GitHub is down, move the tag on the NAS. The tag stays there until `main` gets a new commit.

```sh
sudo -u flux-publisher env DOCKER_CONFIG=/etc/flux-publisher HOME=/var/lib/flux-publisher \
    flux tag artifact oci://127.0.0.1:5000/home-ops/manifests:<commit> --tag latest
```
