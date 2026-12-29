#!/usr/bin/env bash
# Install or update the connector on the Cosmo server.
#   sudo ./deploy/install.sh cosmo.example.com
# Needs: node 22+, npm, nginx, certbot, and a DNS A record for the name that
# points at this server. Safe to run again; existing secrets are kept.
set -euo pipefail

name="${1:-}"
[[ "$name" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || { echo "usage: sudo $0 cosmo.example.com" >&2; exit 2; }
[[ $EUID -eq 0 ]] || { echo "run this with sudo" >&2; exit 1; }
owner="${SUDO_USER:-}"
[[ -n "$owner" && "$owner" != root ]] || { echo "run it with sudo from the account that runs Cosmo" >&2; exit 1; }
home="$(getent passwd "$owner" | cut -d: -f6)"
group="$(id -gn "$owner")"
node="$(command -v node)" || { echo "node 22 or newer is needed" >&2; exit 1; }
(( $("$node" -p 'process.versions.node.split(".")[0]') >= 22 )) || { echo "node 22 or newer is needed" >&2; exit 1; }
for tool in npm nginx certbot; do command -v "$tool" >/dev/null || { echo "$tool is needed" >&2; exit 1; }; done
getent ahostsv4 "$name" >/dev/null || { echo "$name has no DNS record yet: add an A record to this server, then run again" >&2; exit 1; }
[[ -f "$home/.omega-host/connector-token" ]] || { echo "no $home/.omega-host/connector-token: the Cosmo host has no connector surface" >&2; exit 1; }

source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app=/opt/cosmo-duet-connector
service=cosmo-duet-connector

echo "== code to $app"
install -d -m 755 "$app"
rm -rf "$app/src" "$app/bin" "$app/node_modules"
cp -r "$source_dir/src" "$source_dir/bin" "$source_dir/package.json" "$source_dir/package-lock.json" "$app/"
(cd "$app" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund)
chmod -R a+rX,go-w "$app"

echo "== sign-in secrets"
if [[ -f "$home/.omega-host/duet-connector.env" ]]; then
  echo "keeping $home/.omega-host/duet-connector.env"
else
  runuser -u "$owner" -- env HOME="$home" "$node" "$app/bin/setup.mjs" "https://$name"
fi

if [[ ! -f "$home/.omega-host/duet-queue-token" ]]; then
  runuser -u "$owner" -- env HOME="$home" bash -c 'umask 077 && "$1" -e "console.log(require(\"node:crypto\").randomBytes(32).toString(\"base64url\"))" >"$HOME/.omega-host/duet-queue-token"' _ "$node"
fi

echo "== service"
sed -e "s|@OWNER@|$owner|" -e "s|@GROUP@|$group|" -e "s|@HOME@|$home|" -e "s|@NODE@|$node|" \
  "$source_dir/deploy/$service.service" >"/etc/systemd/system/$service.service"
systemctl daemon-reload
systemctl enable "$service"
systemctl restart "$service"

echo "== HTTPS"
[[ -f "/etc/letsencrypt/live/$name/fullchain.pem" ]] || certbot certonly --nginx -d "$name"
sed "s/cosmo\.example\.com/$name/g" "$source_dir/deploy/nginx.conf" >"/etc/nginx/sites-available/$service"
ln -sfn "/etc/nginx/sites-available/$service" "/etc/nginx/sites-enabled/$service"
nginx -t
systemctl reload nginx

echo "== check"
sleep 2
systemctl is-active --quiet "$service" || { journalctl -u "$service" -n 30 --no-pager; exit 1; }
curl -fsS -m 10 http://127.0.0.1:8790/health >/dev/null
curl -fsS -m 10 http://127.0.0.1:8791/health >/dev/null
echo "Done. Add https://$name/mcp in Claude, with the OAuth client ID and secret under Advanced settings."
