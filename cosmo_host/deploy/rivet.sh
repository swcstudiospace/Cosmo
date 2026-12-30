#!/usr/bin/env bash
# Set up what Cosmo's Rivet Actors need on this host (priv/spec/actors/SPEC.md):
# the pinned rivet engine (checked against its SHA-256), its data folder, its
# settings and token in rivet.env, and the two settings in the host's env file.
# It needs no sudo, starts nothing and restarts nothing.
# Usage: deploy/rivet.sh
set -euo pipefail

# The version native/cosmo_actors pins; the digest is from that release's SHA256SUMS.
version=3.1.7
engine_sha=9c9763ad2643ae83f1a994f644e2db8009fbc4236ce0c0bbcf70894ad6c00483
url=https://releases.rivet.dev/rivet/$version/engine/rivet-engine-x86_64-unknown-linux-musl

root=${COSMO_RIVET_ROOT:-/data/administrator/rivet}
env_file=${COSMO_HOST_ENV:-$HOME/.omega-host/env}
# Guard; the peer listener is one above and metrics ten above. 6420 is another project's.
port=${COSMO_RIVET_PORT:-6520}
engine=$root/$version/rivet-engine
settings=$root/rivet.env
deploy=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

[[ $(uname -m) == x86_64 ]] || {
	echo "rivet.sh: only x86_64 is pinned here" >&2
	exit 1
}

matches() {
	[[ -f $2 ]] && echo "$1  $2" | sha256sum --check --status
}

mkdir -p "$root/$version" "$root/data/log" "$root/data/objects"
chmod 700 "$root"

if ! matches "$engine_sha" "$engine"; then
	echo "fetching $url"
	curl --fail --silent --show-error --location --proto '=https' --output "$engine.part" "$url"
	matches "$engine_sha" "$engine.part" || {
		rm -f "$engine.part"
		echo "rivet.sh: $url does not have the pinned SHA-256; nothing kept" >&2
		exit 1
	}
	mv "$engine.part" "$engine"
fi
chmod 755 "$engine"
ln -sfn "$engine" "$root/rivet-engine"

# The token is made once and kept: changing it would lock out a running host.
token=
[[ -f $settings ]] && token=$(sed -n 's/^RIVET_TOKEN=//p' "$settings")
[[ -n $token ]] || token=$(openssl rand -hex 32)

umask 077
cat >"$root/config.json" <<EOF
{"topology":{"datacenter_label":1,"datacenters":{"default":{"datacenter_label":1,"is_leader":true,"public_url":"http://127.0.0.1:$port/","peer_url":"http://127.0.0.1:$((port + 1))"}}}}
EOF

cat >"$settings" <<EOF
RIVET__AUTH__ADMIN_TOKEN=$token
RIVET__GUARD__HOST=127.0.0.1
RIVET__GUARD__PORT=$port
RIVET__API_PEER__HOST=127.0.0.1
RIVET__API_PEER__PORT=$((port + 1))
RIVET__METRICS__HOST=127.0.0.1
RIVET__METRICS__PORT=$((port + 10))
RIVET__STORAGE__LOG_DIRECTORY=$root/data/log
RIVET__OBJECT_STORAGE__PRIMARY__FILE_SYSTEM__PATH=$root/data/objects
RIVET__STORAGE__BALANCING__ENABLED=false
RIVET__STORAGE__AUTO_PROVISION_PARTITIONS=1
RIVET__STORAGE__LOG_SHARD__MAX_DISK_BYTES=4294967296
RIVET__STORAGE__COLD_STORE__DISK_CACHE_BYTES=0
RIVET__STORAGE__WRITE_TO_COLD_AFTER_MS=5000
RIVET__STORAGE__STOP_TIMEOUT_MS=6000
RIVET__STORAGE__STOP_TEARDOWN_MS=2000
RIVET__PEGBOARD__NODE_LOST_THRESHOLD=7000
RIVET__RUNTIME__WORKER_SHUTDOWN_DURATION=1
RIVET__RUNTIME__GUARD_SHUTDOWN_DURATION=1
RIVET__RUNTIME__FORCE_SHUTDOWN_DURATION=10
RIVET_ENDPOINT=http://127.0.0.1:$port
RIVET_TOKEN=$token
RIVETKIT_ENGINE_SPAWN=never
EOF
chmod 600 "$settings"

# Replace the two lines and keep every other one. The file now holds the engine token, so only
# its owner may read it.
mkdir -p "$(dirname "$env_file")"
[[ -f $env_file ]] || : >"$env_file"
kept=$(grep -v -E '^COSMO_RIVET_(ENDPOINT|TOKEN)=' "$env_file" || true)
{
	[[ -z $kept ]] || printf '%s\n' "$kept"
	printf 'COSMO_RIVET_ENDPOINT=http://127.0.0.1:%s\n' "$port"
	printf 'COSMO_RIVET_TOKEN=%s\n' "$token"
} >"$env_file"
chmod 600 "$env_file"

echo "The rivet engine $version is set up under $root and named in $env_file."
echo "Next, in this order:"
echo "  $deploy/release.sh"
echo "  sudo install -m 644 $deploy/cosmo-rivet-engine.service $deploy/cosmo-actors.service /etc/systemd/system/"
echo "  sudo systemctl daemon-reload && sudo systemctl enable --now cosmo-rivet-engine cosmo-actors"
