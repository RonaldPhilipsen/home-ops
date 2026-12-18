#!/usr/bin/env bash
# Run certbot as its own user. The user tofu installs certbot and the configuration.
# OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

dpkg -s python3-venv &>/dev/null || apt-get install -y python3-venv

id certbot &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /var/lib/certbot --shell /usr/sbin/nologin certbot

# The earlier setup ran certbot as root, from the crontab and with a hook for nginx
rm -f /etc/letsencrypt/renewal-hooks/deploy/nginx
if grep -q certbot /etc/crontab || grep -q /etc/letsencrypt /etc/crontab; then
    install -m 0600 /etc/crontab /var/backups/opentofu-certbot-crontab
    sed -i -e '/certbot/d' -e '\#/etc/letsencrypt#d' /etc/crontab
fi
# It also upgraded certbot with pip each month, from the crontab of root. That
# job no longer finds pip and mails an error, and tofu installs certbot now.
if crontab -l -u root 2>/dev/null | grep -q /opt/certbot/bin/pip; then
    (umask 077 && crontab -l -u root >/var/backups/opentofu-certbot-root-crontab)
    crontab -l -u root | { grep -v /opt/certbot/bin/pip || true; } | crontab -u root -
fi

# tofu installs each version of certbot in its own directory
install -d -m 0755 -o tofu -g tofu /opt/certbot
# tofu owns the files. New files get the group certbot, so certbot can read them.
install -d -m 2750 -o tofu -g certbot /etc/certbot
# certbot owns the certificates of nginx. New files get the group nginx.
install -d -m 2750 -o certbot -g nginx /etc/nginx/tls
chown -R -h certbot:nginx /etc/nginx/tls
# certbot runs a program that tofu installs, so it can swap a directory for a link.
# chmod follows links, so it runs as certbot. The group nginx keeps the setgid bit.
runuser -u certbot -g nginx -- find /etc/nginx/tls -mindepth 1 -type d -exec chmod 2750 {} +

install -m 0755 certbot-sites /usr/local/lib/certbot-sites
install -m 0644 certbot.service certbot.timer /etc/systemd/system/
rm -f /etc/systemd/system/certbot.service.d/user.conf
# The earlier setup used the packages of Debian
if dpkg -s certbot &>/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get remove -y certbot python3-certbot python3-certbot-dns-cloudflare
fi
systemctl daemon-reload
systemctl enable --quiet --now certbot.timer

echo "certbot is ready"
