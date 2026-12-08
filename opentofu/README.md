# OpenTofu

This directory holds the OpenTofu configuration for the NAS, 172.16.20.7. It manages the OCI registry (a container registry that can also hold manifests) and the publisher that fills it. Garage, Pi-hole and the other nginx sites on the NAS are not managed here.

## How it works

Zot is the registry. It listens on 127.0.0.1:5000, and nginx serves it as `https://registry.rphilipsen.nl`. Everyone on the LAN can read `home-ops/**`, because the Git repository is public. Only the `flux-publisher` user can write there.

A systemd timer runs `flux-publish` every minute. If `main` on GitHub has a new commit, the script pushes the `kubernetes/` directory to `home-ops/manifests`. It tags the artifact with the commit hash, and then it moves the `latest` tag. The registry keeps the 100 newest commits.

The NAS fetches from GitHub, and GitHub Actions does not push to the NAS. The Actions runner executes code from public pull requests, so its network policy blocks the LAN. Do not open that policy for this registry.

OpenTofu copies the files to the NAS with your SSH client and runs `install.sh` there with sudo. The publisher password is created on the NAS and stays there. The state is a local file without secrets, and Git ignores it. If you lose the state, the next apply installs everything again and keeps the password and the artifacts.

## Install or update

You need `jq` on your workstation and an SSH key that the NAS accepts. These commands use fish syntax:

```fish
cd opentofu
tofu init
read --silent --export --prompt-str "NAS sudo password: " SUDO_PASSWORD
tofu apply
set --erase SUDO_PASSWORD
```

The first plan shows the warning `Check block assertion known after apply`. This is normal, because OpenTofu can compare the NAS only after the install.

To update Zot or the Flux CLI, change the version and the checksum in `main.tf`, and then apply again.

The name `registry.rphilipsen.nl` comes from `dnsendpoint-nas.yaml` in the cluster. If you build a new Pi-hole and a new cluster at the same time, add the record to Pi-hole by hand first.

`tofu destroy` only removes the state. It does not uninstall anything from the NAS.

## Repair manual changes

Each plan compares the installed files and services with this directory. If they differ, the plan shows a warning with the names. To install everything again, set `SUDO_PASSWORD` and run this command:

```fish
tofu apply -replace=module.oci_registry.terraform_data.install
```

## Log in to the web page

Reading needs no login. For full access, create the `admin` user on the NAS, and then restart Zot:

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
