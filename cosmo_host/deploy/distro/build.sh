#!/usr/bin/env bash
# The BW3 distro pipeline: render -> mkosi build (Format=directory) -> measure.
#
#   cosmo_host/deploy/distro/build.sh
#
# Artefacts land under /data (never in the repo, never on the root fs):
#   OUT        /data/administrator/scratch/distro-build/out
#   BUILD_DIR  /data/administrator/scratch/distro-build/build
# mkosi is user-space tooling: MKOSI names the binary; the default is the
# venv install under the scratch tools dir, falling back to PATH.
#
# Load discipline (estate rule D7): the mkosi build runs only in a load
# window. This script refuses to start the build while the 1-minute load
# average is >= LOAD_MAX (default 40); set ALLOW_HIGH_LOAD=1 to override
# deliberately.
#
# Honesty boundary: a measured manifest and a verified judge verdict prove
# the built tree matches the definition manifest of record. They do not
# prove the image boots; the boot smoke test is BW4.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
scratch=/data/administrator/scratch/distro-build
out=${OUT:-$scratch/out}
build_dir=${BUILD_DIR:-$scratch/build}
name=cosmo-guest-distro

# Canonicalise the artefact paths before anything changes directory, so a
# relative OUT/BUILD_DIR cannot land somewhere else after the cd below.
out=$(mkdir -p "$out" && cd "$out" && pwd)
mkdir -p "$build_dir"
build_dir=$(cd "$build_dir" && pwd)

mkosi_bin=${MKOSI:-$scratch/tools/mkosi-venv/bin/mkosi}
[[ -x $mkosi_bin ]] || mkosi_bin=$(command -v mkosi || true)
[[ -n ${mkosi_bin:-} && -x $mkosi_bin ]] || {
  echo "build: mkosi not found (set MKOSI=/path/to/mkosi)" >&2
  exit 1
}

load1=$(cut -d' ' -f1 /proc/loadavg)
load_max=${LOAD_MAX:-40}
if [[ ${ALLOW_HIGH_LOAD:-0} != 1 ]] &&
  python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) >= float(sys.argv[2]) else 1)' "$load1" "$load_max"; then
  echo "build: load average $load1 >= $load_max; refusing to build outside a load window" >&2
  exit 1
fi

# The overlay carries /usr/local/bin/cosmo-executor (BW3 design: pipeline
# reuse, no rebuild). It is sourced at build time, never checked in: from
# the estate's built cosmo-guest image when one is present on the host,
# else the cargo musl build of cosmo_host/native/cosmo_executor.
# definition.json pins the image-sourced binary's sha256
# (executor_sha256): a sourced or pre-existing binary that does not match
# the pin is refused, so the guest's entry binary is part of the reviewed
# definition, not whatever a local image happens to hold.
executor="$here/definition/files/usr/local/bin/cosmo-executor"
pin=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("executor_sha256", ""))' "$here/definition/definition.json")

executor_ok() {
  # ELF magic + non-empty. The pin is checked separately by the caller:
  # it binds the pre-existing and image-sourced binary (the reviewed
  # path); a cargo fallback build cannot match an image pin by
  # construction, so its digest is printed for the record instead.
  local file=$1
  [[ -s $file ]] || return 1
  [[ $(od -An -tx1 -N4 "$file" | tr -d ' \n') == 7f454c46 ]] || return 1
  return 0
}

pin_ok() {
  [[ -z $pin ]] && return 0
  [[ $(sha256sum "$1" | cut -d' ' -f1) == "$pin" ]]
}

if ! { executor_ok "$executor" && pin_ok "$executor"; }; then
  echo "== sourcing cosmo-executor"
  mkdir -p "$(dirname "$executor")"
  tmp_executor=$(mktemp "$(dirname "$executor")/.executor.XXXXXX")
  trap 'rm -f "$tmp_executor"' EXIT
  image_id=$(docker images --format '{{.ID}} {{.Repository}}' | awk '$2 == "cosmo-guest" {print $1; exit}')
  sourced_from=""
  if [[ -n ${image_id:-} ]]; then
    cid=$(docker create "$image_id")
    if ! docker cp "$cid:/usr/local/bin/cosmo-executor" "$tmp_executor"; then
      docker rm "$cid" > /dev/null
      echo "build: docker cp from cosmo-guest image $image_id failed" >&2
      exit 1
    fi
    docker rm "$cid" > /dev/null
    sourced_from="cosmo-guest image $image_id"
  elif [[ -f $here/../../native/cosmo_executor/Cargo.toml ]]; then
    (cd "$here/../../native/cosmo_executor" && cargo build --release --target x86_64-unknown-linux-musl)
    cp "$here/../../native/cosmo_executor/target/x86_64-unknown-linux-musl/release/cosmo_executor" "$tmp_executor"
    sourced_from="the cargo musl build (unpinned path; digest recorded in the measured manifest)"
  else
    echo "build: no cosmo-guest image and no executor crate; cannot source cosmo-executor" >&2
    exit 1
  fi
  chmod +x "$tmp_executor"
  if ! executor_ok "$tmp_executor"; then
    echo "build: sourced cosmo-executor failed the sanity check; refusing it" >&2
    exit 1
  fi
  if [[ $sourced_from == cosmo-guest* ]] && ! pin_ok "$tmp_executor"; then
    echo "build: image-sourced cosmo-executor does not match the definition's executor_sha256 pin; refusing it" >&2
    exit 1
  fi
  echo "sourced from $sourced_from"
  mv "$tmp_executor" "$executor"
  trap - EXIT
fi

echo "== render"
python3 "$here/manifest.py" render "$here/definition/definition.json" "$build_dir"

echo "== mkosi build (Format=directory) with $mkosi_bin"
(cd "$build_dir" && "$mkosi_bin" --output-dir "$out" build)

tree=$out/$name
[[ -d $tree ]] || { echo "build: mkosi produced no $tree" >&2; exit 1; }

# The overlay is part of the definition: if this mkosi did not apply
# mkosi.extra itself, apply the assembled overlay verbatim and say so.
if [[ ! -e $tree/usr/local/bin/cosmo-executor ]]; then
  echo "== mkosi did not apply mkosi.extra; copying the overlay into the tree verbatim"
  cp -a "$build_dir/mkosi.extra/." "$tree/"
fi

echo "== measure"
python3 "$here/manifest.py" measure "$tree" "$out/measured.manifest.json" --name "$name"

echo "built $tree; measured manifest at $out/measured.manifest.json"
