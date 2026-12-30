#!/usr/bin/env bash
# Entrypoint of the Cosmo Kata Ubuntu VM (cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl).
#
# Refuses to start when the host mounts are missing or wrong, optionally brings
# Tailscale up from /run/secrets/tailscale-authkey (COSMO_TAILSCALE_REQUIRED=1
# makes a missing file fatal), then execs the Cosmo host as user administrator
# (uid 1000) from the release copy inside the image:
#   source /home/administrator/.omega-host/env  (SECRET_KEY_BASE etc.)
#   source /data/dev/env.sh                     (toolchain, COSMO_CONNECTOR_ALLOW)
#   MIX_ENV=prod exec mix phx.server
# The host env file and /data/dev are runtime mounts (cosmo_state, cosmo_dev).
set -euo pipefail

cosmo_src=/home/administrator/src/repos/Cosmo
cosmo_dev=/data/dev
release_dir=/data/opt/cosmo-host/current/cosmo_host
state_dir=/home/administrator/.omega-host

log() { printf '[cosmo-vm] %s\n' "$*"; }
die() { printf '[cosmo-vm] ERROR: %s\n' "$*" >&2; exit 1; }

[[ $(id -u) -eq 0 ]] || die "entrypoint must start as root (mount checks, tailscaled, then drops to uid 1000)"

# The checkout is bind-mounted from the host volume cosmo_src. Without it the
# agent would silently work on the image's stale copy or fail mid-turn.
mountpoint -q "$cosmo_src" || die "$cosmo_src is not a mountpoint; mount host volume cosmo_src at $cosmo_src"
[[ -d $cosmo_src ]] || die "$cosmo_src does not exist"
src_uid=$(stat -c '%u' "$cosmo_src")
src_gid=$(stat -c '%g' "$cosmo_src")
[[ $src_uid == 1000 && $src_gid == 1000 ]] ||
	die "$cosmo_src is owned by ${src_uid}:${src_gid}, expected 1000:1000 (administrator)"
setpriv --reuid=administrator --regid=administrator --init-groups -- test -w "$cosmo_src" ||
	die "$cosmo_src is not writable by administrator (uid 1000)"

# /data/dev carries the toolchains (elixir/erlang/mix/etc); it is mounted
# read-only by the job. Refuse to start without it rather than fail obscurely.
mountpoint -q "$cosmo_dev" || die "$cosmo_dev is not a mountpoint; mount host volume cosmo_dev at $cosmo_dev"
[[ -r $cosmo_dev/env.sh ]] || die "$cosmo_dev/env.sh is missing or unreadable"

[[ -f $release_dir/mix.exs && -d $release_dir/_build/prod ]] ||
	die "release copy $release_dir is incomplete (mix.exs or _build/prod missing); rebuild the image with vm/build.sh"
[[ -d $state_dir ]] || die "$state_dir is missing; mount host volume cosmo_state at $state_dir"

# The conflist includes the loopback plugin; keep this fallback for --network
# none smoke runs (it logs WARN when the guest lacks NET_ADMIN).
ip link set lo up 2>/dev/null || log "WARN: could not bring lo up"

# Kata tcfilter networking keeps the CNI address on the host-side pause
# netns eth0; the guest eth0 starts down with no address. Configure the
# static private address and default route here (needs NET_ADMIN).
vm_addr=${COSMO_VM_ADDR:-10.99.0.10/24}
vm_gw=${COSMO_VM_GATEWAY:-10.99.0.1}
if [[ -d /sys/class/net/eth0 ]]; then
	ip addr replace "$vm_addr" dev eth0 2>/dev/null || log "WARN: could not assign $vm_addr to eth0"
	ip link set eth0 up 2>/dev/null || log "WARN: could not bring eth0 up"
	ip route replace default via "$vm_gw" dev eth0 2>/dev/null ||
		log "WARN: could not set default route via $vm_gw"
fi

# DNS fallback: the cosmo-vm CNI network sets 1.1.1.1, but Docker/Kata may
# leave a stale resolv.conf. The VM is rootfs-writable; never fail here.
if ! grep -qs '^nameserver 1\.1\.1\.1$' /etc/resolv.conf; then
	printf 'nameserver 1.1.1.1\n' >/etc/resolv.conf 2>/dev/null ||
		log "WARN: could not write /etc/resolv.conf (CNI DNS 1.1.1.1 expected)"
fi

authkey_file=${COSMO_TAILSCALE_AUTHKEY_FILE:-/run/secrets/tailscale-authkey}
if [[ -s $authkey_file && -f $authkey_file ]]; then
	# State stays in the VM container (/var/lib/tailscale) so the root
	# entrypoint never needs to write into the host-mounted cosmo_state.
	state_file=${COSMO_TAILSCALE_STATE:-/var/lib/tailscale/tailscaled.state}
	mkdir -p "$(dirname "$state_file")" /run/tailscale
	log "starting tailscaled (state $state_file)"
	# Kata guests often lack /dev/net/tun until created; tailscaled needs it
	# for a kernel TUN interface.
	if [[ ! -e /dev/net/tun ]]; then
		mkdir -p /dev/net
		mknod /dev/net/tun c 10 200 2>/dev/null || true
		chmod 600 /dev/net/tun 2>/dev/null || true
	fi
	tailscaled --state="$state_file" --socket=/run/tailscale/tailscaled.sock >/var/log/tailscaled.log 2>&1 &
	ts_pid=$!
	sock=/run/tailscale/tailscaled.sock
	for _ in {1..60}; do
		[[ -S $sock ]] && break
		kill -0 "$ts_pid" 2>/dev/null || {
			tail -n 40 /var/log/tailscaled.log >&2 || true
			die "tailscaled exited before creating $sock"
		}
		sleep 1
	done
	[[ -S $sock ]] || {
		tail -n 40 /var/log/tailscaled.log >&2 || true
		die "tailscaled socket $sock did not appear within 60s"
	}
	log "bringing tailscale up as cosmo-vm"
	tailscale --socket="$sock" up --auth-key="file:$authkey_file" --hostname=cosmo-vm --timeout=60s ||
		die "tailscale up failed (check the auth key in $authkey_file; tailscaled log above)"
else
	if [[ ${COSMO_TAILSCALE_REQUIRED:-0} == 1 ]]; then
		die "missing or empty tailscale authkey at $authkey_file; on the host create /home/administrator/.omega-host/vm/tailscale-authkey (mode 600) and restart the allocation"
	fi
	log "no tailscale authkey at $authkey_file; starting without Tailscale (COSMO_TAILSCALE_REQUIRED=0)"
fi

env_file=$state_dir/env
[[ -r $env_file ]] || log "WARN: $env_file is not readable; prod may boot without SECRET_KEY_BASE"

log "starting Cosmo host as administrator in $release_dir (MIX_ENV=prod)"
# Drop to uid 1000 for the agent. The child shell sources the host env file
# (the systemd unit's EnvironmentFile equivalent), loads the toolchain and
# execs mix phx.server, mirroring deploy/cosmo-host.service.
exec setpriv --reuid=administrator --regid=administrator --init-groups -- \
	/bin/bash -c '
		set -euo pipefail
		if [[ -r "$1" ]]; then
			set -a
			# shellcheck disable=SC1090
			source "$1"
			set +a
		fi
		# VM-specific override for the ledger URL (the host env file points it
		# at loopback, which is the VM itself; the job names a reachable host).
		if [[ -n "${COSMO_VM_OMEGA_DATABEND_URL:-}" ]]; then
			export OMEGA_DATABEND_URL="$COSMO_VM_OMEGA_DATABEND_URL"
		fi
		# shellcheck disable=SC1091
		source /data/dev/env.sh
		export MIX_ENV=prod
		# setpriv keeps HOME=/root; every ~/.omega-bridge path (ledger password,
		# NATS token) must resolve for the administrator user.
		export HOME=/home/administrator
		export USER=administrator
		export XDG_RUNTIME_DIR=/run/user/1000
		export COSMO_APP_ROOT=/home/administrator/src/repos/Cosmo/cosmo_host
		# Mirrors deploy/cosmo-host.service; sockets may be absent in the VM.
		export REALM_ALLOW_ROOTFUL_PODMAN=1
		export REALM_OMP_ENABLED=1
		export REALM_DRIVER_SOCKET=/home/administrator/.local/state/realm/gateway/driver.sock
		export REALM_DRIVER_GATEWAY_ENDPOINT=https://127.0.0.1:17674
		export REALM_DRIVER_GATEWAY_CA=/home/administrator/.local/state/realm/gateway/pki/ca.crt
		cd "$2"
		read -r -a cosmo_cmd <<< "${COSMO_BIN:-mix phx.server}"
		exec "${cosmo_cmd[@]}"
	' bash "$env_file" "$release_dir"
