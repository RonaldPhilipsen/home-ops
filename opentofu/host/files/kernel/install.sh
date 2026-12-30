#!/usr/bin/env bash
# Take the kernel, and only the kernel, from forky (Debian testing). Install it
# without a reboot, tell the cluster when a reboot is needed, and install
# nas-reboot, which checks the next start first. This script does not install a
# kernel. OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

# Without one of these, a new kernel gets no initrd, no board file or no entry in
# the boot menu, and the NAS does not start it
for hook in initramfs-tools z-cm3588-dtbo zz-u-boot-menu; do
    [[ -x /etc/kernel/postinst.d/${hook} ]] \
        || { echo "the kernel hook ${hook} is missing. Nothing changed." >&2; exit 1; }
done

sources=/etc/apt/sources.list.d/testing-kernel.sources
pin=/etc/apt/preferences.d/testing-kernel
unattended=/etc/apt/apt.conf.d/53unattended-kernel
files=("${sources}" "${pin}" "${unattended}" /usr/local/sbin/{kernel-metrics,nas-reboot}
    /etc/systemd/system/kernel-metrics.{service,timer})
backup=/var/backups/opentofu-kernel.tar

previous=()
for file in "${files[@]}"; do [[ ! -e ${file} ]] || previous+=("${file#/}"); done
rm -f "${backup}"
((${#previous[@]} == 0)) || tar -C / -cpf "${backup}" "${previous[@]}"

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous files" >&2
    journalctl -u kernel-metrics.service -n 20 --no-pager >&2
    systemctl disable --quiet --now kernel-metrics.timer
    rm -f "${files[@]}"
    [[ ! -f ${backup} ]] || tar -C / -xpf "${backup}"
    systemctl daemon-reload
    [[ ! -f /etc/systemd/system/kernel-metrics.timer ]] || systemctl enable --quiet --now kernel-metrics.timer
    exit 1
}
trap rollback ERR

install -m 0644 testing-kernel.sources "${sources}"
install -m 0644 testing-kernel.pref "${pin}"
apt-get -o DPkg::Lock::Timeout=600 update -q

# "Debian:testing" is forky. Only names that start with linux- may come from it.
other=$(LC_ALL=C apt-get -s dist-upgrade | awk '$1 == "Inst" && /Debian:testing/ && $2 !~ /^linux-/ { print $2 }')
[[ -z ${other} ]] || { echo "these packages would also come from forky: ${other//$'\n'/ }" >&2; false; }
# Only now, so that unattended-upgrades never sees the source without the pins
install -m 0644 53unattended-kernel "${unattended}"

install -m 0755 kernel-metrics nas-reboot /usr/local/sbin/
install -m 0644 kernel-metrics.service kernel-metrics.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --quiet kernel-metrics.timer
systemctl restart kernel-metrics.timer
# On a new installation of the NAS, "services" installs the agent later
if systemctl is-active --quiet otelcol.service; then systemctl start kernel-metrics.service; fi

echo "the kernel comes from forky, without automatic reboots"
