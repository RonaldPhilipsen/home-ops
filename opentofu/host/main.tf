# The parts of the NAS that need root. Apply this from your workstation, because
# the cluster must not have your sudo password.

variable "nas_host" {
  description = "SSH destination of the NAS. Your SSH client supplies the user, the key and the host key."
  type        = string
  default     = "172.16.20.7"
}

# The provider talks to the 1Password desktop app. OP_ACCOUNT names the account.
provider "onepassword" {}

# Not in the Kubernetes vault, because the cluster can read that vault
ephemeral "onepassword_item" "nas" {
  vault = "Personal"
  title = "nas"
}

# The modules depend on each other, so that only one service changes at a time.
# All of them need the user tofu.
module "tofu" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/tofu"
  sudo_password = ephemeral.onepassword_item.nas.password
}

module "nginx" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/nginx"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.tofu]
}

# After nginx, because the certificate gets the group nginx
module "certbot" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/certbot"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.nginx]
}

module "zot" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/zot"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.certbot]
}

module "garage" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/garage"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.zot]
}

# Moves the query database of Pi-hole to the RAID, so it does not wear out the eMMC
module "pihole" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/pihole"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.garage]
}

# After the services, because it restarts them
module "log2ram" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/log2ram"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.pihole]
}

# The root part of the OpenTelemetry agent, and the node exporter for the RAID
# state. The user tofu installs the agent itself.
module "otelcol" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/otelcol"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.log2ram]
}

# The DNS servers of the NAS, and names that it must resolve without DNS, such as
# registry-cluster for Zot
module "hosts" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/hosts"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.otelcol]
}

# The data disk and the shares without setuid programs and device files
module "mounts" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/mounts"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.hosts]
}

# The NFS exports, and an NFS server with only NFSv4
module "nfs" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/nfs"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.mounts]
}

# Only the ports in use, each from the networks that need it. After garage,
# because the script checks that Garage stays healthy.
module "firewall" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/firewall"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.nfs]
}

# The IPv6 router of the home network, with a WireGuard tunnel to the VPS. After
# the firewall, because its rules also protect the IPv6 address of the NAS.
module "ipv6" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/ipv6"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.firewall]
}

# The kernel from the next Debian release, and nas-reboot. After otelcol, because
# the node exporter must read the state of the kernel.
module "kernel" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/kernel"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.ipv6]
}

# The health of the disks for the alerts, and the monthly btrfs scrub
module "disks" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/disks"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.kernel]
}

# Moves the package lists and the cache of apt to the RAID, so they do not wear out
# the eMMC
module "apt" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/apt"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.disks]
}

# Last, because a mistake here stops the SSH login of the other modules
module "sshd" {
  source = "./service"

  host          = var.nas_host
  files         = "${path.module}/files/sshd"
  sudo_password = ephemeral.onepassword_item.nas.password

  depends_on = [module.apt]
}
