# OpenTofu

This directory holds the OpenTofu configuration for the NAS, 172.16.20.7. It manages the OCI registry (a container registry that can also hold manifests) and the Pi-hole settings. It does not manage Garage, the other nginx sites, or the installation of Pi-hole itself.

## Registry

Zot is the registry. It listens on 127.0.0.1:5000, and nginx serves it as `https://registry.rphilipsen.nl`. Everyone on the LAN can read `home-ops/**`, because the Git repository is public. Only the publish workflow on GitHub and the administrators can write.

When `kubernetes/` changes on `main`, the workflow `publish-manifests.yaml` pushes that directory to `home-ops/manifests` and signs it. Flux refuses artifacts without that signature. It tags the artifact with the commit hash, and then it moves the `latest` tag. The registry keeps the 100 newest commits.

The workflow pushes to port 8443. The job logs in with a short-lived identity token from GitHub, so there is no password. Zot accepts the token only from `publish-manifests.yaml` on `main`. The Actions runner also executes code from public pull requests, so nginx serves only `home-ops/manifests` on that port. The network policy of the runner blocks all other ports on the NAS and the rest of the LAN.

Zot scans container images for known vulnerabilities and shows the results on the web page. It cannot scan the Flux manifests. The vulnerability databases use about 3.5 GB.

The registry stores all its data in `/mnt/storage/zot` on the data disk, because frequent writes wear out the eMMC. Zot does not start without `/mnt/storage`.

OpenTofu copies the files to the NAS with your SSH client and runs `install.sh` there with sudo.

## Image cache

Zot also keeps copies of images from `docker.io`, `ghcr.io`, `quay.io` and `registry.k8s.io`. It downloads an image when a client first asks for it. It stores the image under the name of the original registry, for example `ghcr.io/home-operations/prowlarr`. It deletes an image that nobody pulled for 90 days.

Spegel configures the cache on the nodes. containerd, the container runtime on the nodes, adds the name of the original registry to each request, for example `?ns=ghcr.io`. nginx puts that name in the path. If Zot does not have the image and cannot download it, containerd uses the original registry.

Zot has no credentials for the original registries, so the cache holds only public images. Everyone on the LAN can read them.

## nginx

`nas-base` is a separate OpenTofu root for the parts of the NAS that need root. It makes all of nginx run as the user `nginx`, and Garage as the user `garage`. To apply it, prepare your workstation as in "Secrets and state", and then run these commands:

```sh
cd opentofu/nas-base
tofu init
tofu apply
```

The script compares the answers of all sites before and after the change. If they differ, it restores the previous setup.

Only root can read the certificates of certbot. After each renewal, a certbot hook copies them to `/etc/nginx/tls` and reloads nginx. A new site must use the paths in that directory.

To test a changed site, run `sudo systemctl reload nginx`. The service tests the sites first, and it keeps the old ones if the test fails. `nas-base` does not manage the other sites yet, only their certificate paths.

## Garage

`nas-base` manages the systemd unit of Garage and the owner of its files. It does not manage the Garage version or `/etc/garage.toml`, only the permissions of that file.

The NAS is one of three Garage nodes, and the other two are pods in the cluster. The script stops before any change if a node is not healthy. If Garage is not healthy after the restart, it restores the previous unit.

Only root and `garage` can read `/etc/garage.toml`, because it holds secrets. To use the command line, run `sudo -u garage garage status`.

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

The state is a local file, and Git ignores it. If you lose it, do the first install again. The registry keeps its users and its artifacts, and OpenTofu adopts the Pi-hole settings.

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

Renovate opens pull requests for new versions of Zot and the OpenTofu providers. After you merge one, pull `main` and apply again. If the pull request changes a provider, run `tofu init` first. Renovate does not update Pi-hole itself. To update it, run `sudo pihole -up` on the NAS.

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

Flux accepts only artifacts that the workflow signed. Turn off this check first:

```sh
kubectl -n flux-system annotate fluxinstance flux fluxcd.controlplane.io/reconcile=disabled --overwrite
kubectl -n flux-system patch ocirepository flux-system --type=json -p '[{"op":"remove","path":"/spec/verify"}]'
```

Log in to the registry as an administrator, see "Log in to the web page". Then run these commands in a clean checkout of the commit:

```sh
tree=$(mktemp -d)
git archive HEAD kubernetes | tar -x -C "$tree"
flux push artifact "oci://registry.rphilipsen.nl/home-ops/manifests:$(git rev-parse HEAD)" --path="$tree" \
    --source=https://github.com/RonaldPhilipsen/home-ops.git --revision="main@sha1:$(git rev-parse HEAD)"
flux tag artifact "oci://registry.rphilipsen.nl/home-ops/manifests:$(git rev-parse HEAD)" --tag latest
```

Push the same commits to GitHub when it is available again. When the workflow has published them, turn the check on again:

```sh
kubectl -n flux-system annotate fluxinstance flux fluxcd.controlplane.io/reconcile=enabled --overwrite
```

## Roll back

Revert the commit on `main`. If GitHub is down, log in to the registry as an administrator and move the tag. The tag stays there until the workflow publishes again.

```sh
flux tag artifact oci://registry.rphilipsen.nl/home-ops/manifests:<commit> --tag latest
```
