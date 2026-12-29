#!/usr/bin/env bash
# Set up what Cosmo's AgentOS side machine needs on this host: the pinned
# sidecar and coreutils package (checked against their SHA-256), the shared
# folder, and the three settings in the host's env file. It needs no sudo and
# restarts nothing; deploy/release.sh does that.
# Usage: deploy/agentos.sh
set -euo pipefail

# The version native/cosmo_agentos_port pins; the digests are that release's.
version=0.5.0-rc.7
sidecar_sha=e50a3f75abe0ef2540d6a041313fa23cb9c3b7d3013b02f7e834363cf2ed746e
coreutils_sha=e4332fc047af3abc5235b79d74d51ccdb6e77c892036f31ec8308c7e4b9e549e
base=https://releases.rivet.dev/agent-os/$version

root=${COSMO_AGENTOS_ROOT:-/data/administrator/agentos}
env_file=${COSMO_HOST_ENV:-$HOME/.omega-host/env}
sidecar=$root/$version/agentos-sidecar
coreutils=$root/$version/coreutils.aospkg

[[ $(uname -m) == x86_64 ]] || {
	echo "agentos.sh: only x86_64 is pinned here" >&2
	exit 1
}

matches() {
	[[ -f $2 ]] && echo "$1  $2" | sha256sum --check --status
}

fetch() {
	local url=$1 sha=$2 dest=$3
	matches "$sha" "$dest" && return 0
	echo "fetching $url"
	curl --fail --silent --show-error --location --proto '=https' --output "$dest.part" "$url"
	matches "$sha" "$dest.part" || {
		rm -f "$dest.part"
		echo "agentos.sh: $url does not have the pinned SHA-256; nothing kept" >&2
		exit 1
	}
	mv "$dest.part" "$dest"
}

mkdir -p "$root/$version" "$root/shared"
chmod 700 "$root/shared"
fetch "$base/sidecar/agentos-sidecar-x86_64-unknown-linux-gnu" "$sidecar_sha" "$sidecar"
chmod 755 "$sidecar"
fetch "$base/software/packages/coreutils/$coreutils_sha.aospkg" "$coreutils_sha" "$coreutils"

# Replace the three lines, keep every other one and the file's mode.
mkdir -p "$(dirname "$env_file")"
[[ -f $env_file ]] || (umask 077 && : >"$env_file")
kept=$(grep -v -E '^COSMO_AGENTOS_(SHARED|SIDECAR|SOFTWARE)=' "$env_file" || true)
{
	[[ -z $kept ]] || printf '%s\n' "$kept"
	printf 'COSMO_AGENTOS_SHARED=%s\n' "$root/shared"
	printf 'COSMO_AGENTOS_SIDECAR=%s\n' "$sidecar"
	printf 'COSMO_AGENTOS_SOFTWARE=%s\n' "$coreutils"
} >"$env_file"

echo "AgentOS is set up under $root and named in $env_file."
echo "Next: deploy/release.sh (it asks for sudo to restart cosmo-host)."
