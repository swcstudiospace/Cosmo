#!/usr/bin/env bash
# Idempotently remove the gated host macvlan link cosmo-vm0 and verify eno1 is
# unchanged from the recorded baseline. Run directly or via the auto-revert
# systemd unit scheduled by net/apply.sh.
# Usage: cosmo_host/deploy/nomad/net/revert.sh
set -euo pipefail

baseline_file=/run/cosmo-net-baseline.txt
die() { printf 'revert.sh: ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf 'revert.sh: %s\n' "$*"; }

if [[ $(id -u) != 0 ]]; then
	command -v sudo >/dev/null || die "sudo is required when not running as root"
	SUDO=(sudo)
else
	SUDO=()
fi

if ip link show dev cosmo-vm0 >/dev/null 2>&1; then
	log "deleting macvlan link cosmo-vm0"
	"${SUDO[@]}" ip link del dev cosmo-vm0
else
	log "cosmo-vm0 already absent"
fi

if ip link show dev cosmo-vm0 >/dev/null 2>&1; then
	die "cosmo-vm0 still exists after delete"
fi

# Verify the host NIC state expected by the stack, and compare to the baseline
# recorded by apply.sh when present.
if ! ip -br addr show dev eno1 2>/dev/null | grep -qF '69.30.247.163/25'; then
	die "eno1 does not have 69.30.247.163/25 after revert"
fi
if ! ip route show default 2>/dev/null | grep -Eq '^default via 69\.30\.247\.129 dev eno1( |$)'; then
	die "default route is not via 69.30.247.129 dev eno1 after revert"
fi

if [[ -s $baseline_file ]]; then
	baseline_eno1=$(grep -E '^eno1[[:space:]]' "$baseline_file" | head -n 1 || true)
	current_eno1=$(ip -br addr show dev eno1)
	if [[ -n $baseline_eno1 && $baseline_eno1 != "$current_eno1" ]]; then
		echo "revert.sh: baseline eno1: $baseline_eno1" >&2
		echo "revert.sh: current  eno1: $current_eno1" >&2
		die "eno1 changed since apply.sh recorded the baseline"
	fi
	if ! grep -Eq '^default via 69\.30\.247\.129 dev eno1( |$)' "$baseline_file"; then
		die "baseline file does not show the expected default route"
	fi
	log "eno1 matches recorded baseline"
else
	log "no baseline file at $baseline_file; checked required eno1 address and route"
fi

if ip -br addr show 2>/dev/null | grep -qF '69.30.247.196/'; then
	log "WARN: 69.30.247.196 is still assigned on an interface other than cosmo-vm0 (e.g. Nomad CNI allocation)"
fi
log "revert complete"
