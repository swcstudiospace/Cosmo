#!/usr/bin/env bash
# Remove the Tailscale-only host bindings added by net/tailnet-only.sh.
# Idempotent.
set -euo pipefail

SUDO=()
[[ $EUID -ne 0 ]] && SUDO=(sudo)

"${SUDO[@]}" nft delete table inet cosmo_tailnet 2>/dev/null || true
"${SUDO[@]}" iptables -D FORWARD -i cosmo-br0 -j ACCEPT 2>/dev/null || true
"${SUDO[@]}" iptables -D FORWARD -o cosmo-br0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true

echo "cosmo tailnet-only rules removed"
