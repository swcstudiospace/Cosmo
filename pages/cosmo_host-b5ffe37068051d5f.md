<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"6008aca8f0680a94ee279d68365ffc3352efbfab098b8b9c54d5edd9a8a9ace2","sourceSha":"04aa0dc4941e1c85eac2348244b3191878535e2c","sources":["cosmo_host/deploy/agentos.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

These deployment scripts provision host-side artefacts, build a guest distro image, install guest infrastructure, release the host service, and restart it after repeated health failures.

## Interface

- `cosmo_host/deploy/agentos.sh` takes no arguments; it reads `COSMO_AGENTOS_ROOT` and `COSMO_HOST_ENV`, writes pinned artefacts under the root, and updates `COSMO_AGENTOS_SHARED`, `COSMO_AGENTOS_SIDECAR`, and `COSMO_AGENTOS_SOFTWARE` in the env file.
- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments; it reads `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, and `RESTART_CMD`, probes the health URL, and invokes the restart command after consecutive failures.
- `cosmo_host/deploy/distro/build.sh` takes no arguments; it reads `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`, and calls `cosmo_host/deploy/distro/manifest.py` for its `render` and `measure` modes.
- `cosmo_host/deploy/distro/manifest.py` exposes CLI modes `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BINARY --definition PATH --measured PATH`; `main()` returns `0` on success, `1` for a failed judgement, and `2` otherwise.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`, defaults the owner from `SUDO_USER`, and must run with `EUID` 0.
- `cosmo_host/deploy/release.sh` accepts an optional ref argument defaulting to `main`; it reads `COSMO_HOST_ROOT`, `COSMO_HOST_REPO`, and `HEALTH_URL`.

## Contracts

- `cosmo_host/deploy/agentos.sh` exits `1` unless `uname -m` is `x86_64`; its `fetch` reuses an existing file only when `sha256sum --check --status` matches, otherwise downloads to `.part`, deletes a mismatching `.part`, and exits `1`.
- `cosmo_host/deploy/cosmo-host-health.sh` treats a probe as healthy only when `curl -fsS` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`; success deletes the failure count, failure increments it, and reaching the limit deletes it and runs `systemctl try-restart cosmo-host.service` by default.
- `cosmo_host/deploy/distro/build.sh` runs under `set -euo pipefail`, refuses to start when the 1-minute load average is at least `LOAD_MAX` unless `ALLOW_HIGH_LOAD=1`, and requires an executable mkosi binary.
- In `cosmo_host/deploy/distro/build.sh`, a pre-existing executor must be non-empty with ELF magic and match `executor_sha256` when pinned; an image-sourced executor is also pin-checked, while a cargo fallback is only sanity-checked and its digest is not pin-checked in this script.
- `cosmo_host/deploy/distro/manifest.py` validates definition fields before rendering, restricts `render` build directories to real paths under `/data/administrator/scratch/` or `/tmp/`, deletes and recreates an existing build directory, skips symlinks and non-regular files in `measure`, sorts entries by UTF-8 path bytes, and bounds port frames by `MAX_FRAME`.
- `cosmo_host/deploy/guests/install.sh` exits through `die` when required tools, Wanda files, the Nomad service, a non-root owner, or both Kata runtimes are missing; uninstall purges jobs, deletes matching tokens and policy, retries namespace deletion, removes images, and deletes `/etc/cosmo-guest`.
- `cosmo_host/deploy/release.sh` checks out a detached commit under a release directory, repoints `current`, restarts the service, and rolls back to the previous `current` target when restart or the health check fails.

## Connections

- `cosmo_host/deploy/agentos.sh` depends on `curl`, `sha256sum`, and HTTPS access to `releases.rivet.dev`.
- `cosmo_host/deploy/distro/build.sh` depends on `docker` or a cargo musl build, `python3`, an mkosi binary, `/proc/loadavg`, and files under its `definition/` directory.
- `cosmo_host/deploy/distro/manifest.py` depends only on the Python standard library plus a separate distro port binary spoken to over stdio with 4-byte big-endian length-prefixed JSON.
- `cosmo_host/deploy/guests/install.sh` depends on `docker`, `nomad`, `curl`, `python3`, `openssl`, `systemctl`, and pre-existing files under `/etc/wanda`.
- `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `mix`, `cargo`, `curl`, `sudo systemctl`, and native manifests under the cloned checkout.

## Review notes

- Check that version and digest changes in `cosmo_host/deploy/agentos.sh` stay consistent as a set, and that env-file rewriting preserves unrelated lines.
- Check any change to the health JSON strings in `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` against the actual `/health` response shape.
- Check load-gate, executor-sourcing, and pin changes in `cosmo_host/deploy/distro/build.sh` for paths that could accept an unpinned or non-ELF executor.
- Check validation regexes, allowed build roots, symlink handling, and chunk/seal logic in `cosmo_host/deploy/distro/manifest.py` before changing generated files or manifest shape.
- Check token, certificate, purge-order, and guest-probe changes in `cosmo_host/deploy/guests/install.sh`, especially the loopback-only and read-only-root assertions.
- Check rollback conditions in `cosmo_host/deploy/release.sh` so a failed restart cannot be masked by the previous process still answering health probes.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/agentos.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
