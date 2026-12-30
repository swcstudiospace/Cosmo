<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"df737a549b15530c9f0f8a296d86f997bfd3b3b809a1df5fd58341b36c67098b","sourceSha":"1bead02830b828ad8ee75e2285856141dc64f561","sources":["cosmo_host/deploy/agentos.sh","cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/nomad/migrate-databend.sh","cosmo_host/deploy/nomad/net/apply.sh","cosmo_host/deploy/nomad/net/revert.sh","cosmo_host/deploy/nomad/preflight.sh","cosmo_host/deploy/nomad/vm/build.sh","cosmo_host/deploy/nomad/vm/entrypoint.sh","cosmo_host/deploy/release.sh","cosmo_host/deploy/rivet.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module contains the scripts that provision, build, release, monitor, and remove the Cosmo host, its side services, guest VMs, and distro image on a host.

## Interface

- Directly run shell entry points: `cosmo_host/deploy/release.sh` `[ref]`, `cosmo_host/deploy/agentos.sh`, `cosmo_host/deploy/rivet.sh`, `cosmo_host/deploy/cosmo-host-health.sh`, `cosmo_host/deploy/cosmo-host-alert.sh` `UNIT`, `cosmo_host/deploy/guests/install.sh` `[--user NAME|--uninstall]`, `cosmo_host/deploy/nomad/preflight.sh`, `cosmo_host/deploy/nomad/migrate-databend.sh` `[--dry-run|--force|...]`, `cosmo_host/deploy/nomad/net/apply.sh`, `cosmo_host/deploy/nomad/net/revert.sh`, `cosmo_host/deploy/nomad/vm/build.sh`, `cosmo_host/deploy/nomad/vm/entrypoint.sh`, and `cosmo_host/deploy/distro/build.sh`.
- `cosmo_host/deploy/distro/manifest.py` provides `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name N]`, and `judge --port B --definition F --measured F`; within the given source, `cosmo_host/deploy/distro/build.sh` calls the first two.
- `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` print status through `systemctl` actions; no other callers are shown in the given source.

## Contracts

- Most scripts use `set -euo pipefail`; `cosmo_host/deploy/cosmo-host-alert.sh` and `cosmo_host/deploy/cosmo-host-health.sh` use only `set -u`. Several scripts exit `1` with a message on unmet preconditions.
- `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh` exit `1` unless `uname -m` is `x86_64`, download only over HTTPS, verify pinned SHA-256 digests before keeping files, and delete the `.part` file on mismatch.
- `cosmo_host/deploy/distro/manifest.py` `validate_definition` rejects non-token `name`/`base`/`release`/`architecture`/`kernel`/`packages`, non-absolute or whitespace-containing paths, invalid user/service names including `..` or `/` in services, and a non-hex `executor_sha256`; `render` refuses a symlinked build dir or one outside `/data/administrator/scratch/` or `/tmp/`, then removes and recreates it. `measure` skips symlinks and non-regular files and sorts entries by UTF-8 path. `judge` enforces frame bounds, `verified` verdicts, and hex digests.
- `cosmo_host/deploy/distro/build.sh` refuses to start when 1-minute load is at or above `LOAD_MAX` unless `ALLOW_HIGH_LOAD=1`, requires an executable `mkosi`, checks the executor for ELF magic and non-empty size, and requires the pin match for a pre-existing or image-sourced executor.
- `cosmo_host/deploy/cosmo-host-health.sh` clears its failure counter on success; after `HEALTH_FAILS` consecutive failures it resets and starts a failed unit, otherwise it runs `${RESTART_CMD:-systemctl try-restart cosmo-host.service}`.
- `cosmo_host/deploy/release.sh` resolves the argument to a commit, swaps the `current` symlink, restarts, polls health for up to 90 attempts, and on failure re-points `current` to the previous release and restarts again.
- `cosmo_host/deploy/nomad/migrate-databend.sh` validates the database as a simple identifier and, without `--force`, fails if a target table already has rows; it compares source and target row counts per table and fails on any mismatch.
- `cosmo_host/deploy/nomad/net/apply.sh` refuses to run without `CONFIRM_PUBLIC_IP=1` and refuses when `eno1`, the default route, or an existing `69.30.247.196` assignment does not match the coded expectations.
- `cosmo_host/deploy/nomad/vm/entrypoint.sh` refuses to start unless it runs as root and the coded mount, ownership, writability, and release-copy checks pass.

## Connections

- External commands used across the module include `curl`, `sha256sum`, `git`, `cargo`, `docker`, `nomad`, `systemctl`, `systemd-run`, `ip`, `openssl`, `python3`, `mkosi`, and `tailscale`/`tailscaled`.
- Network endpoints referenced include `[link removed]`, the release URLs built in `cosmo_host/deploy/agentos.sh`, Databend HTTP endpoints in `cosmo_host/deploy/nomad/migrate-databend.sh`, Nomad at `[link removed]` in `cosmo_host/deploy/guests/install.sh`, and `[link removed]` and `/ready` in the health and release scripts.
- Filesystem paths are hard-coded or environment-overridable under `/data`, `$HOME/.omega-host/env`, `/etc/cosmo-guest`, `/etc/wanda`, `/run`, and `/var/lib/cosmo-host-health`.

## Review notes

- Check version and digest pairs together in `cosmo_host/deploy/agentos.sh` and `cosmo_host/deploy/rivet.sh`, and the `executor_sha256` pin against `cosmo_host/deploy/distro/build.sh` and `cosmo_host/deploy/distro/manifest.py`.
- Check every hard-coded IP, port, unit name, path, and the exact `/health` and `/ready` substrings grepped in `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` against the services they address.
- Review destructive paths closely: `shutil.rmtree` in `render`, job/token/namespace purge and `rm -rf` in `cosmo_host/deploy/guests/install.sh`, `TRUNCATE` under `--force` in `cosmo_host/deploy/nomad/migrate-databend.sh`, symlink replacement and rollback in `cosmo_host/deploy/release.sh`, and link creation/deletion in `cosmo_host/deploy/nomad/net/apply.sh` and `cosmo_host/deploy/nomad/net/revert.sh`.
- Verify environment-variable names written to env files match the consumers named in the scripts, and that file modes set after writing (`chmod 600`, `chmod 700`, `chmod 0400`) are preserved.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/agentos.sh`
- `cosmo_host/deploy/cosmo-host-alert.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/nomad/migrate-databend.sh`
- `cosmo_host/deploy/nomad/net/apply.sh`
- `cosmo_host/deploy/nomad/net/revert.sh`
- `cosmo_host/deploy/nomad/preflight.sh`
- `cosmo_host/deploy/nomad/vm/build.sh`
- `cosmo_host/deploy/nomad/vm/entrypoint.sh`
- `cosmo_host/deploy/release.sh`
- `cosmo_host/deploy/rivet.sh`
