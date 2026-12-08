# OCI registry on the NAS

Flux can read the cluster manifests from an OCI artifact (a versioned bundle in a container registry) instead of from Git. This directory installs the registry and the publisher on the NAS, 172.16.20.7.

Zot is the registry. It listens on 127.0.0.1:5000, and nginx serves it as `https://registry.rphilipsen.nl`. Everyone on the LAN can read `home-ops/**`, because the Git repository is public. Only the `flux-publisher` user can write there.

A systemd timer runs `flux-publish` every minute. If `main` on GitHub has a new commit, the script pushes the `kubernetes/` directory to `home-ops/manifests`. It tags the artifact with the commit hash, and then it moves the `latest` tag. The registry keeps the 100 newest commits.

The NAS fetches from GitHub, and GitHub Actions does not push to the NAS. The Actions runner executes code from public pull requests, so its network policy blocks the LAN. Do not open that policy for this registry.

## Install or update

1. On your workstation, copy this directory to the NAS: `scp -r nas/registry 172.16.20.7:`
2. Run the installer on the NAS: `ssh -t 172.16.20.7 sudo ./registry/install.sh`
3. Make sure that the artifact is there: `flux pull artifact oci://registry.rphilipsen.nl/home-ops/manifests:latest --output (mktemp -d)`

Step 3 uses fish syntax and needs the DNS record from `dnsendpoint-nas.yaml`. If you build a new Pi-hole and a new cluster at the same time, add the record to Pi-hole by hand first.

To update Zot or the Flux CLI, change the version and the checksum in `install.sh`, and then do the steps again.

To log in to the web page with full access, create the `admin` user on the NAS: `sudo htpasswd -B /etc/zot/htpasswd admin`. Then restart Zot: `sudo systemctl restart zot`.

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
