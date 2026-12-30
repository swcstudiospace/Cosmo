#!/usr/bin/env bash
# Read-only preflight for the Cosmo Nomad + Kata Ubuntu VM stack.
# Checks the host facts the deploy depends on and prints PASS/FAIL/WARN lines;
# changes nothing. Exit 0 when every required check passes (WARN is allowed),
# exit 1 if any required check fails.
# Usage: cosmo_host/deploy/nomad/preflight.sh
set -euo pipefail

fails=0
pass() { printf 'PASS  %-24s %s\n' "$1" "$2"; }
fail() { printf 'FAIL  %-24s %s\n' "$1" "$2"; fails=$((fails + 1)); }
warn() { printf 'WARN  %-24s %s\n' "$1" "$2"; }

# 1. Kata binaries. /opt/kata/bin holds the runtime, the containerd shim and the
#    QEMU binary the Kata runtime starts.
missing_kata=()
for bin in kata-runtime containerd-shim-kata-v2 qemu-system-x86_64; do
	[[ -x /opt/kata/bin/$bin ]] || missing_kata+=("/opt/kata/bin/$bin")
done
if ((${#missing_kata[@]} == 0)); then
	pass "kata binaries" "/opt/kata/bin/{kata-runtime,containerd-shim-kata-v2,qemu-system-x86_64}"
else
	fail "kata binaries" "missing or not executable: ${missing_kata[*]}"
fi

# 2. /dev/kvm: Kata runs the guest with KVM acceleration.
if [[ -c /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then
	pass "kvm" "/dev/kvm present and rw"
else
	fail "kvm" "/dev/kvm missing or not readable/writable by $(id -un)"
fi

# 3. Nomad.
nomad_bin=$(command -v nomad || true)
if [[ -n $nomad_bin ]] && nomad_version=$("$nomad_bin" version 2>/dev/null) &&
	printf '%s\n' "$nomad_version" | grep -q '^Nomad v'; then
	pass "nomad" "$(printf '%s\n' "$nomad_version" | head -n 1) at $nomad_bin"
else
	fail "nomad" "nomad not found or 'nomad version' failed"
fi

# 4. Ports 5646 (HTTP), 5647 (RPC), 5648 (Serf) free. Wanda's 4646-4648 are
#    deliberately not checked and must stay untouched.
busy_ports=()
for port in 5646 5647 5648; do
	if ss -H -ltnu "sport = :$port" 2>/dev/null | grep -q .; then
		busy_ports+=("$port")
	fi
done
if ((${#busy_ports[@]} == 0)); then
	pass "ports 5646-5648" "free on TCP and UDP"
else
	fail "ports 5646-5648" "in use: ${busy_ports[*]}"
fi

# 5. Public NIC address on eno1.
if eno1_addrs=$(ip -br addr show dev eno1 2>/dev/null); then
	if grep -qF '69.30.247.163/25' <<<"$eno1_addrs"; then
		pass "eno1 address" "69.30.247.163/25 present ($(awk '{for (i=3;i<=NF;i++) if ($i ~ /\//) printf "%s ", $i}' <<<"$eno1_addrs" | sed 's/ $//'))"
	else
		fail "eno1 address" "expected 69.30.247.163/25 on eno1, got: $eno1_addrs"
	fi
else
	fail "eno1 address" "eno1 missing or 'ip -br addr show eno1' failed"
fi

# 6. Default route via the host gateway on eno1.
route=$(ip route show default 2>/dev/null || true)
if grep -Eq '^default via 69\.30\.247\.129 dev eno1( |$)' <<<"$route"; then
	pass "default route" "default via 69.30.247.129 dev eno1"
else
	fail "default route" "expected default via 69.30.247.129 dev eno1, got: ${route:-none}"
fi

# 7. Tailscale up on the host's tailnet address.
ts_bin=$(command -v tailscale || true)
ts_status=
if [[ -n $ts_bin ]] && ts_status=$("$ts_bin" status --json 2>/dev/null) &&
	grep -q '"BackendState": "Running"' <<<"$ts_status"; then
	ts_ip=$("$ts_bin" ip -4 2>/dev/null | head -n 1 || true)
	if [[ $ts_ip == 100.93.222.46 ]]; then
		pass "tailscale" "Running, IPv4 100.93.222.46"
	else
		fail "tailscale" "Running but IPv4 is ${ts_ip:-none}, expected 100.93.222.46"
	fi
else
	fail "tailscale" "tailscale not installed or not Running"
fi

# 8. Container engines the Nomad docker plugin and Kata runtime use.
if systemctl is-active --quiet docker; then
	pass "docker" "active"
else
	fail "docker" "systemd unit docker is not active"
fi
if systemctl is-active --quiet containerd; then
	pass "containerd" "active"
else
	fail "containerd" "systemd unit containerd is not active"
fi

# --- Non-fatal preparation checks (WARN) -----------------------------------
# 9. CNI plugins (host-local, portmap, bridge, loopback) needed by the
#    cosmo-vm private bridge CNI network. Install into /opt/cni/bin (cni_path in
#    /etc/cosmo-nomad.d/cosmo-nomad.hcl).
missing_cni=()
for plugin in host-local portmap bridge loopback; do
	found=0
	for dir in /opt/cni/bin /usr/lib/cni /usr/libexec/cni; do
		if [[ -x $dir/$plugin ]]; then
			found=1
			break
		fi
	done
	((found == 1)) || missing_cni+=("$plugin")
done
if ((${#missing_cni[@]} == 0)); then
	pass "cni plugins" "host-local, portmap, bridge, loopback found"
else
	warn "cni plugins" "missing: ${missing_cni[*]} (install CNI reference plugins into /opt/cni/bin or /usr/lib/cni before cosmo-vm CNI jobs)"
fi

# 10. Docker runtime kata-linux, registered in /etc/docker/daemon.json.
if docker info --format '{{range $k,$v := .Runtimes}}{{$k}} {{end}}' 2>/dev/null | grep -qw 'kata-linux'; then
	pass "docker kata-linux" "runtime registered"
else
	warn "docker kata-linux" "docker runtime kata-linux not registered (needed by cosmo-host job)"
fi

# 11. Release copy the VM image is built from.
if [[ -f /data/opt/cosmo-host/current/cosmo_host/mix.exs ]]; then
	pass "release copy" "/data/opt/cosmo-host/current/cosmo_host"
else
	warn "release copy" "/data/opt/cosmo-host/current/cosmo_host/mix.exs missing (run deploy/release.sh first)"
fi

# 12. State/data directories the jobs bind-mount.
missing_dirs=()
for dir in /data/nomad-cosmo /data/nomad-cosmo/databend/meta /data/nomad-cosmo/databend/data \
	/data/nomad-cosmo/iceberg/pg /data/nomad-cosmo/objectstore /data/nomad-cosmo/nats; do
	[[ -d $dir ]] || missing_dirs+=("$dir")
done
if ((${#missing_dirs[@]} == 0)); then
	pass "data dirs" "/data/nomad-cosmo/* present"
else
	warn "data dirs" "missing: ${missing_dirs[*]}"
fi

# 13. Tailscale-only: the VM has no public IP. The retired macvlan address
#     69.30.247.196 must not be assigned on the host; host bridge cosmo-br0 is
#     created by the CNI bridge plugin when the VM starts (missing is a WARN).
if ip -br addr show 2>/dev/null | grep -qF '69.30.247.196/'; then
	fail "retired .196" "69.30.247.196 is assigned on this host; remove the old macvlan link (net/revert.sh) and keep networking Tailscale-only"
else
	pass "retired .196" "69.30.247.196 not assigned on host"
fi

if ip link show dev cosmo-br0 >/dev/null 2>&1; then
	pass "cosmo-br0" "host bridge present"
else
	warn "cosmo-br0" "host bridge not present yet (created by the cosmo-vm CNI bridge plugin when the VM starts)"
fi

if ip link show dev cosmo-vm0 >/dev/null 2>&1; then
	warn "cosmo-vm0" "legacy macvlan link exists; the retired .196 design is unused, run net/revert.sh to remove it"
fi

echo
if ((fails > 0)); then
	echo "preflight: $fails required check(s) FAILED"
	exit 1
fi
echo "preflight: all required checks passed"
