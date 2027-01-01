<div>
<img src="https://github.com/kubernetes/kubernetes/raw/master/logo/logo.svg" align="left" width="144px" height="144px"/>

#### home-ops - a mono-repo for my homelab

_... automated via [Flux](https://fluxcd.io), [Renovate](https://github.com/renovatebot/renovate) and [Forgejo Actions](https://forgejo.org/docs/latest/user/actions/)_ 🐟

</div>

<div align="center">

[![Discord](https://img.shields.io/discord/673534664354430999?style=for-the-badge&label&logo=discord&logoColor=white&color=blue)](https://discord.gg/home-operations)&nbsp;&nbsp;

</div>

---

## Overview

This is a monorepository for my home Kubernetes cluster.
I try to adhere to Infrastructure as Code (IaC) and GitOps practices using tools like, [Kubernetes](https://kubernetes.io/), [Flux](https://github.com/fluxcd/flux2), [Renovate](https://github.com/renovatebot/renovate), and [Forgejo Actions](https://forgejo.org/docs/latest/user/actions/).

The purpose here is to learn Kubernetes, while practicing GitOps. I have a few longer-term goals:

1. ~~migrate many of the services that I currently run on different raspberry pi's or servers around the house into a single, congruous k8s environment~~
2. ~~Learn more about managing K8s clusters in prod~~
3. ~~Get some decent NVME SSD's to use as boot drives~~
4. ~~Set up replicated block storage instead of NFS for PVCs~~ (first Ceph, now [Piraeus](https://piraeus.io/) and LINSTOR)
5. ~~Set up OIDC for more applications~~
6. ~~Learn about SPIFFE/SPIRE~~

---

## ⛵ Kubernetes

There is a template over at [onedr0p/flux-cluster-template](https://github.com/onedr0p/flux-cluster-template) if you want to try and follow along with some of the practices I use here.

### Installation

My cluster runs [Talos](https://talos.dev/) on bare metal. The nodes boot the installer over the network from [netboot.xyz](https://netboot.xyz/). This is a hyper-converged cluster: workloads and block storage share the same nodes. Piraeus replicates the block storage across the nodes with DRBD. I also have a separate NAS for NFS shares, bulk file storage, backups, and the NAS half of the [multi-homed storage](#-multi-homed-storage).

[Setup.md](./Setup.md) describes how to build the cluster and maintain its nodes. [Disaster-recovery.md](./Disaster-recovery.md) describes how to restore the cluster and the NAS, and [Debugging.md](./Debugging.md) how to find the cause of a problem.

## Core Components

- [Cilium](https://cilium.io/): CNI, network policies and load balancer IPs.
- [Envoy Gateway](https://gateway.envoyproxy.io/): the [Gateway API](https://gateway-api.sigs.k8s.io/) implementation for the gateways `envoy-external`, `envoy-internal` and `public`.
- [cert-manager](https://cert-manager.io/docs/) and [trust-manager](https://cert-manager.io/docs/trust/trust-manager/): Let's Encrypt certificates for the gateways, and internal CAs for TLS between services.
- [external-dns](https://github.com/kubernetes-sigs/external-dns): writes DNS records for the gateway routes to Pi-hole, the Omada controller, and deSEC (see [DNS](#-dns)).
- [external-secrets](https://github.com/external-secrets/external-secrets/): Kubernetes secrets from [1Password](https://1password.com/).
- [Piraeus](https://piraeus.io/): replicated block storage with LINSTOR and DRBD.
- [kopiur](https://github.com/home-operations/kopiur): backups of the volumes to the NAS, with a copy outside the house.
- [CloudNativePG](https://cloudnative-pg.io/): Postgres clusters, with backups to Garage.
- [SPIRE](https://spiffe.io/): workload identities, for example for database access without passwords.
- [Authelia](https://www.authelia.com/) and [LLDAP](https://github.com/lldap/lldap): OIDC login and the user directory.
- [VictoriaMetrics](https://victoriametrics.com/) and [Grafana](https://grafana.com/): metrics, logs, traces, and dashboards.
- [Spegel](https://spegel.dev/): shares container images between the nodes.
- [tofu-controller](https://github.com/flux-iac/tofu-controller): applies the [OpenTofu](./opentofu/) configuration of the NAS, the LLDAP groups and the domains.
- [tuppr](https://tuppr.home-operations.com/): upgrades Talos and Kubernetes on the nodes.
- [Arbinel](https://codefloe.com/arbinel/arbinel), a soft fork of Forgejo: hosts my Git repositories and runs their workflows. GitHub has a mirror.
- [actions-runner-controller](https://github.com/actions/actions-runner-controller): GitHub runners for this repository only.

### GitOps

[Flux](https://github.com/fluxcd/flux2) applies the [kubernetes](./kubernetes/) folder (see Directories below) to my cluster. Flux does not read the Git repository directly. After a merge to `main`, a Forgejo Actions workflow pushes the repository as a signed OCI artifact to the two [Zot registries](#-multi-homed-storage). Flux pulls that artifact from `manifests.rphilipsen.nl`.

The way Flux works for me here is it will recursively search the `kubernetes/apps` folder until it finds the most top level `kustomization.yaml` per directory and then apply all the resources listed in it. That aforementioned `kustomization.yaml` will generally only have a namespace resource and one or many Flux kustomizations. Those Flux kustomizations will generally have a `HelmRelease` or other resources related to the application underneath it which will be applied.

[Renovate](https://github.com/renovatebot/renovate) runs in the cluster through renovate-operator. It watches my **entire** repository for dependency updates and opens a PR for each update. When I merge a PR, Flux applies the change to my cluster.

### Directories

This Git repository contains the following directories.

```sh
📁 bootstrap          # bootstrap procedures (helmfile)
📁 kubernetes
├── 📁 apps           # applications
├── 📁 components     # re-useable components
└── 📁 flux           # core flux configuration
📁 opentofu           # configuration of the NAS, the LLDAP groups, the domains and the VPS firewall
📁 scripts            # bootstrap, publish and lint scripts
📁 talos              # Talos node configuration
📁 workstation        # the Tdarr node on my desktop
```

---

## ☁️ Cloud Dependencies

While most of my infrastructure and workloads are self-hosted I do rely upon the cloud for certain key parts of my setup. This saves me from having to worry about two things. (1) Dealing with chicken/egg scenarios and (2) services I critically need whether my cluster is online or not.

The alternative solution to these two problems would be to host a Kubernetes cluster in the cloud and deploy applications like [HCVault](https://www.vaultproject.io/), [Vaultwarden](https://github.com/dani-garcia/vaultwarden), [ntfy](https://ntfy.sh/), and [Gatus](https://gatus.io/). However, maintaining another cluster and monitoring another group of workloads is a lot more time and effort than I am willing to put in for now.

| Service                                   | Use                                                            | Cost          |
| ----------------------------------------- | -------------------------------------------------------------- | ------------- |
| [1Password](https://1password.com/)       | Secrets with [External Secrets](https://external-secrets.io/)  | ~$60/yr       |
| [deSEC](https://desec.io/)                | Public DNS                                                     | Free          |
| [GitHub](https://github.com/)             | Mirror of this repository and second way to publish the manifests | Free          |
|                                           |                                                                | Total: ~$5/mo |

---

## 🌐 DNS

### Home DNS

I run Pi-hole on the CM3588, so that DNS stays up when I work on the cluster. The `external-dns-pihole` instance writes the records of the gateways `envoy-external` and `envoy-internal` to Pi-hole. The `external-dns-omada` instance writes the same records to the Omada controller.

[Blocky](https://0xerr0r.github.io/blocky/) runs in the cluster as a fallback resolver. It uses the same upstreams and block lists as Pi-hole. It gets the local names from [k8s_gateway](https://codeberg.org/k8s-gateway/k8s_gateway), which reads the routes, services and DNSEndpoints of the cluster. For this reason, local names also resolve when the NAS is down.

### Public DNS

Two more `external-dns` instances write to [deSEC](https://desec.io/):

- `external-dns-desec-routes` reads the HTTPRoutes and GRPCRoutes on the gateway `public`. The names point to a VPS, and [Towonel](./kubernetes/apps/network/towonel-agent/) carries the traffic from there to the cluster.
- `external-dns-desec` reads the DNSEndpoints with the label `dns.rphilipsen.nl/public`. It publishes the other records, such as mail and the WAN address for `home`, `mc` and `vpn`. It never publishes a LAN address.

---

## 💾 Multi-homed storage

Two services run both in the cluster and natively on the CM3588. If the cluster or the NAS is down, the other copy keeps working.

[Garage](https://garagehq.deuxfleurs.fr/) is the S3 object store for backups, such as the CloudNativePG and VictoriaMetrics backups. It is one cluster of three nodes, one per zone. Two pods run on `k8s-neo-alpha` and `k8s-neo-beta` with local disks, and the third node runs on the NAS. With `replication_factor = 3`, every node holds a full copy of the data.

[Zot](https://zotregistry.dev/) is the OCI registry and the pull-through image cache. One instance runs on `k8s-neo-alpha` from [storage/zot](./kubernetes/apps/storage/zot/), and the other runs on the NAS through [OpenTofu](./opentofu/). The two instances sync the `home-ops/manifests` artifacts from each other. Flux pulls the cluster manifests from `manifests.rphilipsen.nl`, which resolves to both registries. Spegel sends image pulls to the cluster cache first and to the NAS second.

---

## 🔧 Hardware

### Main Kubernetes Cluster

| Node            | Hardware         | CPU                      | RAM         | Storage                                    | Function                               | OS    |
| --------------- | ---------------- | ------------------------ | ----------- | ------------------------------------------ | -------------------------------------- | ----- |
| k8s-neo-alpha   | Minisforum MS-A2 | AMD Ryzen 9 7945HX (16c) | 64GB DDR5   | 3.84TB Samsung PM9A3 + 1TB WD Black SN850X | control-plane, Radeon GPU, Garage, Zot | Talos |
| k8s-neo-beta    | iKOOLCORE R2     | Intel Core i3-N300 (8c)  | 16GB LPDDR5 | 1TB Transcend MTE400S                      | worker, HDMI kiosk, Garage             | Talos |
| k8s-neo-charlie | Beelink EQ13     | Intel N200 (4c)          | 32GB DDR4   | 512GB Samsung PM961                        | worker, HDMI kiosk                     | Talos |

### Bulk storage

| Node   | Hardware            | CPU                               | RAM  | Storage            | Function                  | OS     |
| ------ | ------------------- | --------------------------------- | ---- | ------------------ | ------------------------- | ------ |
| CM3588 | FriendlyElec CM3588 | Rockchip RK3588 (4x A76 + 4x A55) | 16GB | 4x 4TB Lexar NM790 | NFS, Garage, Zot, Pi-hole | Debian |

Big shout out to original [flux-cluster-template](https://github.com/onedr0p/flux-cluster-template), and the [Home Operations](https://discord.gg/home-operations) Discord community.

Be sure to check out [kubesearch.dev](https://kubesearch.dev/) for ideas on how to deploy applications or get ideas on what you may deploy.
