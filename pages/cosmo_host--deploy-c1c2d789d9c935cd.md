<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"f998216aebda0ce55411d5144e834b65f2dbf52841862e68a58d0ddd39f9f7f3","sourceSha":"42aef36726a086582b7e0abb13b02654452c2ba6","sources":["cosmo_host/deploy/agentos.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh","cosmo_host/deploy/rivet.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module contains the host-side deployment scripts for Cosmo, covering release installation, auxiliary service setup, guest provisioning, health-triggered restart, and distro image building.

## Interface

- `cosmo_host/deploy/release.sh` is invoked with an optional git ref (default `main`); it clones the source directory, builds the Elixir and Rust artifacts, switches the `current` symlink, restarts `cosmo-host`, and checks `HEALTH_URL` (default `[link removed]`).
- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` take no arguments, honour `COSMO_AGENTOS_ROOT`/`COSMO_RIVET_ROOT`, `COSMO_HOST_ENV`, and `COSMO_RIVET_PORT`, and write `COSMO_AGENTOS_*` or `COSMO_RIVET_*` entries into the host env file.
- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments; it is configured by `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, and `RESTART_CMD`, and persists its failure count in a file under `STATE_DIRECTORY`.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`, requires root, and writes Nomad credentials to `/etc/cosmo-guest/guests.env`.
- `cosmo_host/deploy/distro/build.sh` takes no arguments, honours `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`, and calls `cosmo_host/deploy/distro/manifest.py` for its `render` and `measure` steps.
- `cosmo_host/deploy/distro/manifest.py` exposes CLI subcommands `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BIN --definition PATH --measured PATH`, plus internal helpers including `validate_definition`, `render`, `measure`, `judge`, `Port`, `chunked`, and `chunk_digest`. No caller outside `cosmo_host/deploy/distro/build.sh` is shown in the given source.

## Contracts

- `cosmo_host/deploy/agentos.sh`, `cosmo_host/deploy/rivet.sh`, `cosmo_host/deploy/release.sh`, `cosmo_host/deploy/guests/install.sh`, and `cosmo_host/deploy/distro/build.sh` run under `set -euo pipefail`; `cosmo_host/deploy/cosmo-host-health.sh` runs under `set -u` only.
- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` exit 1 on non-`x86_64` hosts, download over HTTPS only, verify downloads against hard-coded SHA-256 values via `matches`, delete the `.part` file and exit 1 on mismatch, and only then move the file into place.
- `cosmo_host/deploy/agentos.sh` rewrites the three `COSMO_AGENTOS_*` lines in the env file while keeping all other lines; `cosmo_host/deploy/rivet.sh` does the same for two `COSMO_RIVET_*` lines, preserves an existing `RIVET_TOKEN` from `rivet.env`, and applies mode 600 to that file and the env file.
- `cosmo_host/deploy/cosmo-host-health.sh` treats a probe as healthy only when the body contains both `"status":"ok"` and `"native":"loaded"`; it increments the persisted count otherwise, exits 0 below `HEALTH_FAILS` (default 3), and at the limit clears the count and runs `${RESTART_CMD:-systemctl try-restart cosmo-host.service}`.
- `cosmo_host/deploy/release.sh` copies only the resolved commit (`git rev-parse --verify`), checks health for up to 90 attempts at 2-second intervals, and on restart failure or unhealthy result repoints `current` to the previous release, restarts, and rechecks health before reporting rollback.
- `cosmo_host/deploy/guests/install.sh` exits 1 when not run as root, when required tools or Wanda-provided files under `/etc/wanda` are missing, when `wanda-nomad` is inactive, when the owner is root or unknown, or when Docker lacks both `kata-linux` and `kata-asterinas` runtimes; its verification loop requires each dispatched guest to expose only the `lo` interface, reject a write to `/usr/local/bin/probe`, and reach a terminal allocation state.
- `cosmo_host/deploy/distro/build.sh` canonicalises `OUT`/`BUILD_DIR` before changing directory, exits 1 when no executable `mkosi` is found, and refuses to build when the 1-minute load average is at least `LOAD_MAX` (default 40) unless `ALLOW_HIGH_LOAD=1`; it sources `cosmo-executor` from a `cosmo-guest` Docker image or a cargo musl build, rejects non-ELF or empty binaries, and rejects an image-sourced binary whose SHA-256 differs from `executor_sha256` in `definition.json`.
- `cosmo_host/deploy/distro/manifest.py` validates definition fields with `TOKEN`, `USER_NAME`, `SERVICE_NAME`, and `HEX64` patterns before rendering, rejects service names containing `..` or `/`, and refuses a render target that is a symlink or whose real path is outside `/data/administrator/scratch/` or `/tmp/`, deleting and recreating that directory. Its `measure` skips symlinks and non-regular files and emits entries sorted by UTF-8 path bytes. Its `judge` sends framed requests (4-byte big-endian length prefix plus JSON, capped at `MAX_FRAME`) to the port binary, requires `verdict == "verified"` and a 64-hex `sha256` on every chunk and on the seal, and returns failure on any mismatch, missing digest, oversized frame, or closed stream.

## Connections

- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` fetch pinned binaries from `[link removed]` using `curl` and `sha256sum`.
- `cosmo_host/deploy/release.sh` depends on `git`, `mix`, `cargo`, `curl`, `systemctl`, `/data/dev/env.sh`, and the systemd unit `cosmo-host` (plus `cosmo-actors` when enabled).
- `cosmo_host/deploy/guests/install.sh` depends on Docker, Nomad, `curl`, `python3`, `openssl`, `systemctl`, the Wanda installation under `/etc/wanda`, and the sibling files `Dockerfile`, `host-policy.hcl`, and `cosmo-guest.nomad.hcl`, none of which are shown.
- `cosmo_host/deploy/distro/build.sh` depends on `mkosi`, Docker or the `cosmo_executor` cargo crate, `python3`, and definition files under its `definition/` directory, which are not shown.
- `cosmo_host/deploy/distro/manifest.py` depends only on the Python standard library and on an external distro port binary speaking the framed stdio protocol.

## Review notes

- Check that any change to the pinned `version`, `sidecar_sha`, `coreutils_sha`, or `engine_sha` values keeps the download URL, the destination filename, and the checksum argument consistent in the same edit.
- Check env-file rewrites for loss of unrelated lines, ordering changes, or mode changes, especially the `umask 077` creation path in `cosmo_host/deploy/agentos.sh` and the explicit `chmod 600` in `cosmo_host/deploy/rivet.sh`.
- Check that health-probe string matching in `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` stays aligned with the actual `/health` response shape, and that the failure-count file cannot be shared between hosts or services.
- Check rollback paths in `cosmo_host/deploy/release.sh` for the case where `previous` is empty or equal to the new release directory.
- Check changes to `cosmo_host/deploy/distro/manifest.py` validation patterns, `BUILD_DIR_ROOTS`, `CHUNK_SIZE`, and frame limits against both the render output format and the port binary's expectations, and confirm `measure` ordering remains strictly increasing.
- Check `cosmo_host/deploy/guests/install.sh` for token and certificate handling: tokens are passed via process-substitution headers rather than arguments, and any new credential write should preserve the 0400/0600 modes the script applies.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/agentos.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
- `cosmo_host/deploy/rivet.sh`
