#!/usr/bin/env bash
# Build the Cosmo Kata Ubuntu image cosmo-kata-ubuntu:0.1.
# Build context is the repository root; the prod release copy
# /data/opt/cosmo-host/current/cosmo_host is passed as the named BuildKit
# context `release` and copied into the image at the same path.
# Usage: cosmo_host/deploy/nomad/vm/build.sh
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../../../.." && pwd)
release_dir=${COSMO_RELEASE_DIR:-/data/opt/cosmo-host/current/cosmo_host}
image=${COSMO_KATA_IMAGE:-cosmo-kata-ubuntu:0.1}
# The image mirrors the host release layout (releases/<name>/cosmo_host) and
# name so Mix's absolute-path compile manifest stays valid inside the VM.
release_name=$(basename "$(dirname "$(readlink -f "$release_dir")")")

[[ -d $repo/cosmo_host ]] || {
	echo "build.sh: repository root not found at $repo" >&2
	exit 1
}
[[ "$(uname -m)" == x86_64 ]] || {
	echo "build.sh: only x86_64 is supported by the pinned Kata binaries here" >&2
	exit 1
}
[[ -f $release_dir/mix.exs ]] || {
	echo "build.sh: release copy $release_dir/mix.exs missing; run cosmo_host/deploy/release.sh first" >&2
	exit 1
}
[[ -d $release_dir/_build/prod ]] || {
	echo "build.sh: $release_dir/_build/prod missing; release.sh runs MIX_ENV=prod and must complete first" >&2
	exit 1
}
command -v docker >/dev/null || {
	echo "build.sh: docker not found" >&2
	exit 1
}

docker build \
	--file "$repo/cosmo_host/deploy/nomad/vm/Dockerfile" \
	--build-context "release=$release_dir" \
	--build-arg "RELEASE_NAME=$release_name" \
	--tag "$image" \
	"$repo"

id=$(docker image inspect --format '{{.Id}}' "$image")
echo "built $image ($id) from release copy $release_dir"
echo "Next: nomad job run -address=http://127.0.0.1:5646 $repo/cosmo_host/deploy/nomad/jobs/cosmo.nomad.hcl"
echo "The cosmo-nomad agent must have docker runtime kata-linux and the cosmo-vm CNI network provisioned."
