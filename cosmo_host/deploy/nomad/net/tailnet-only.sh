#!/usr/bin/env bash
# Apply the Tailscale-only host bindings for the Cosmo Kata VM:
#   - table inet cosmo_tailnet (tailnet-only.nft): tcp/8000 and tcp/14222 are
#     dropped on every interface except lo, tailscale0 and cosmo-br0.
#   - iptables FORWARD accepts for cosmo-br0 egress (provider API, DNS) and
#     established/related returns. The host FORWARD policy is DROP, and an nft
#     base chain's accept does not bypass the iptables-nft FORWARD chain, so the
#     accept rules go in iptables FORWARD directly.
# Idempotent. Revert with net/tailnet-only-revert.sh.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SUDO=()
[[ $EUID -ne 0 ]] && SUDO=(sudo)

"${SUDO[@]}" nft delete table inet cosmo_tailnet 2>/dev/null || true
"${SUDO[@]}" nft -f "$here/tailnet-only.nft"

if ! "${SUDO[@]}" iptables -C FORWARD -i cosmo-br0 -j ACCEPT 2>/dev/null; then
	"${SUDO[@]}" iptables -I FORWARD 1 -i cosmo-br0 -j ACCEPT
fi
if ! "${SUDO[@]}" iptables -C FORWARD -o cosmo-br0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null; then
	"${SUDO[@]}" iptables -I FORWARD 2 -o cosmo-br0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
fi

echo "cosmo tailnet-only rules applied"
