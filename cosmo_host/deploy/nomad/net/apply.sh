#!/usr/bin/env bash
# Apply the gated public .196 macvlan link (cosmo-vm0) on eno1 for the Cosmo
# VM stack. Requires CONFIRM_PUBLIC_IP=1 and records the eno1 baseline; an
# auto-revert timer (10 minutes by default) deletes the link unless the unit
# is cancelled or AUTO_REVERT_SECONDS=0 is set.
#
# WARNING: cosmo-vm0 is for a manual/test netns or pre-CNI setup. Do not keep
# it active while Nomad's cosmo-vm CNI network (macvlan on eno1) assigns the
# same 69.30.247.196 to the Kata VM; run net/revert.sh first.
#
# Usage: CONFIRM_PUBLIC_IP=1 cosmo_host/deploy/nomad/net/apply.sh
# Env:   AUTO_REVERT_SECONDS (default 600; 0 skips auto-revert, keeping the
#        link until net/revert.sh is run). The link is not persistent across
#        reboot; re-run apply.sh after a reboot.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
revert="$here/revert.sh"
baseline_file=/run/cosmo-net-baseline.txt
unit_file=/run/cosmo-net-revert.unit

die() { printf 'apply.sh: ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf 'apply.sh: %s\n' "$*"; }

if (($# > 0)); then
	die "takes no positional arguments (use CONFIRM_PUBLIC_IP=1 and AUTO_REVERT_SECONDS=<secs>)"
fi

[[ ${CONFIRM_PUBLIC_IP:-0} == 1 ]] ||
	die "refusing to assign public IP 69.30.247.196 without CONFIRM_PUBLIC_IP=1"

# Baseline guards: never touch eno1 when the host is not in the expected state.
if ! ip -br addr show dev eno1 2>/dev/null | grep -qF '69.30.247.163/25'; then
	die "eno1 does not have 69.30.247.163/25; refusing to modify networking"
fi
if ! ip route show default 2>/dev/null | grep -Eq '^default via 69\.30\.247\.129 dev eno1( |$)'; then
	die "default route is not via 69.30.247.129 dev eno1; refusing to modify networking"
fi

# Do not let .196 exist on any other interface (host NIC, other macvlan, or a
# running CNI allocation in another netns is not visible here but link names are).
if ip -br addr show 2>/dev/null | grep -v '^cosmo-vm0' | grep -qF '69.30.247.196/'; then
	die "69.30.247.196 is already assigned to another interface; run net/revert.sh or stop the other holder first"
fi

if [[ $(id -u) != 0 ]]; then
	command -v sudo >/dev/null || die "sudo is required when not running as root"
	SUDO=(sudo)
else
	SUDO=()
fi

# Record the baseline before changing anything.
{
	echo "recorded_at=$(date -u +%FT%TZ)"
	echo "# eno1 addr"
	ip -br addr show dev eno1
	echo "# eno1 default route"
	ip route show default
} | "${SUDO[@]}" tee "$baseline_file" >/dev/null
chmod 644 "$baseline_file" 2>/dev/null || true
log "baseline recorded in $baseline_file"

if ip link show dev cosmo-vm0 >/dev/null 2>&1; then
	log "cosmo-vm0 already exists; ensuring it is up with 69.30.247.196/25"
else
	"${SUDO[@]}" ip link add link eno1 name cosmo-vm0 type macvlan mode bridge
fi
"${SUDO[@]}" ip link set cosmo-vm0 up
if ! ip -br addr show dev cosmo-vm0 | grep -qF '69.30.247.196/25'; then
	"${SUDO[@]}" ip addr add 69.30.247.196/25 dev cosmo-vm0
fi
ip -br addr show dev cosmo-vm0

# Auto-revert: a transient systemd service fires revert.sh after the delay.
seconds=${AUTO_REVERT_SECONDS:-600}
[[ $seconds =~ ^[0-9]+$ ]] || die "AUTO_REVERT_SECONDS must be a non-negative integer, got: $seconds"
if ((seconds > 0)); then
	[[ -x $revert ]] || die "$revert is not executable; install the scripts with mode 755"
	unit="cosmo-net-revert-$(date +%s)"
	"${SUDO[@]}" systemd-run \
		--quiet \
		--unit="$unit" \
		--description="Auto-revert Cosmo public .196 macvlan link" \
		--on-active="${seconds}s" \
		--collect \
		"$revert"
	printf '%s\n' "$unit" | "${SUDO[@]}" tee "$unit_file" >/dev/null
	log "auto-revert scheduled in ${seconds}s (unit $unit; stop with: sudo systemctl stop $unit)"
else
	log "AUTO_REVERT_SECONDS=0: link kept until $revert is run"
	"${SUDO[@]}" rm -f "$unit_file"
fi

cat <<EOF
apply.sh: cosmo-vm0 is up: 69.30.247.196/25 on eno1 (macvlan bridge)
Next steps:
  - verify: ip -br addr show dev cosmo-vm0; ip route show dev cosmo-vm0
  - revert: $revert   (idempotent; restores/verifies eno1 baseline)
  - do NOT run this host link together with Nomad CNI network cosmo-vm (.196 is the same address)
  - the link is runtime-only and gone after reboot; re-run apply.sh if needed
EOF
