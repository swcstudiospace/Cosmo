<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"cb3079c1f2572caee2e989fcbb7df2bda07814920a0e21e3e75be13526018d7f","sourceSha":"c64337cc524ab95e623ff8c91858c65088b56ea2","sources":["cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/nomad/migrate-databend.sh","cosmo_host/deploy/nomad/net/apply.sh","cosmo_host/deploy/nomad/net/revert.sh","cosmo_host/deploy/nomad/net/tailnet-only-revert.sh","cosmo_host/deploy/nomad/net/tailnet-only.sh","cosmo_host/deploy/nomad/preflight.sh","cosmo_host/deploy/nomad/vm/build.sh","cosmo_host/deploy/nomad/vm/entrypoint.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase contains deployment, provisioning, health-checking, migration, networking, and release scripts for the Cosmo host, its guests, its Kata VM, and its guest distribution image.

## Interface

- `cosmo_host/deploy/cosmo-host-alert.sh` takes a required `UNIT` argument and posts JSON containing the unit, `uname -n` hostname, and UTC time to `$COSMO_ALERT_WEBHOOK_URL`. `cosmo_host/deploy/cosmo-host-health.sh` probes `${HEALTH_URL:-[link removed]`, tracks consecutive failures in `${STATE_DIRECTORY:-/var/lib/cosmo-host-health}/failures`, and restarts at `${HEALTH_FAILS:-3}` failures using `${RESTART_CMD:-systemctl try-restart cosmo-host.service}`.
- `cosmo_host/deploy/release.sh` takes an optional git ref (default `main`) and honours `COSMO_HOST_ROOT`, `COSMO_HOST_SOURCE`, `HEALTH_URL`, `COSMO_HOST_ENV`, and `COSMO_RELEASE_NO_RESTART`.
- `cosmo_host/deploy/distro/manifest.py` provides `render`, `measure`, and `judge` subcommands. `cosmo_host/deploy/distro/build.sh` calls `render` and `measure`, honours `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`. `cosmo_host/deploy/nomad/migrate-databend.sh` accepts `--dry-run`, `--force`, source/target URL, database, credential-file, and user options. `cosmo_host/deploy/nomad/vm/build.sh` accepts `COSMO_RELEASE_DIR` and `COSMO_KATA_IMAGE`. `cosmo_host/deploy/nomad/vm/entrypoint.sh` is configured through `COSMO_VM_ADDR`, `COSMO_VM_GATEWAY`, `COSMO_TAILSCALE_*`, `COSMO_VM_OMEGA_DATABEND_URL`, and `COSMO_BIN`.
- `cosmo_host/deploy/nomad/preflight.sh` takes no arguments and prints `PASS`/`FAIL`/`WARN`. `cosmo_host/deploy/nomad/net/apply.sh` requires `CONFIRM_PUBLIC_IP=1` and honours `AUTO_REVERT_SECONDS`; `cosmo_host/deploy/nomad/net/revert.sh`, `cosmo_host/deploy/nomad/net/tailnet-only.sh`, and `cosmo_host/deploy/nomad/net/tailnet-only-revert.sh` take no arguments.

## Contracts

- Most scripts use `set -euo pipefail`; `cosmo_host/deploy/cosmo-host-alert.sh` and `cosmo_host/deploy/cosmo-host-health.sh` use `set -u`. When the webhook URL is unset, the alert script exits `0` without posting.
- The health script requires `"status":"ok"` and `"native":"loaded"` from `/health`, plus `"agent_supervisor":"ok"` and no `"turn_core":"down"` in `/ready`; success deletes the failure counter. At the limit it uses `reset-failed` plus `start` for a failed unit, otherwise `try-restart`.
- `cosmo_host/deploy/distro/manifest.py` validates definition tokens, user names, absolute paths, service names, and an optional 64-hex `executor_sha256`. `render` rejects symlinked or out-of-root build directories outside `/data/administrator/scratch/` and `/tmp/` before deleting and recreating them. `measure` includes only regular non-symlink files, sorted by UTF-8 path bytes. `judge` enforces frame bounds and requires verified chunk and seal replies with 64-hex digests.
- `cosmo_host/deploy/distro/build.sh` refuses to build when the 1-minute load average is at least `LOAD_MAX` unless `ALLOW_HIGH_LOAD=1`. A pre-existing or image-sourced `cosmo-executor` must be a non-empty ELF and match the definition pin when one is set; the cargo fallback is checked only for ELF shape.
- `cosmo_host/deploy/guests/install.sh` requires root, required tools, pre-existing Wanda Nomad files, an active `wanda-nomad`, both Kata runtimes, and a non-root owner. Verification fails unless each dispatched guest starts, has only `lo`, has an unwritable `/usr/local/bin`, runs `cosmo-executor --sole --wipe`, and ends.
- `cosmo_host/deploy/nomad/migrate-databend.sh` requires a simple-identifier database name, reads credentials from the password file, warns on modes other than `600`/`400`, refuses non-empty target tables without `--force`, and fails on any post-insert row-count mismatch.
- `cosmo_host/deploy/nomad/net/apply.sh` refuses unless `eno1` has `69.30.247.163/25`, the default route is via `69.30.247.129 dev eno1`, and `69.30.247.196` is not assigned elsewhere. `cosmo_host/deploy/nomad/net/revert.sh` deletes `cosmo-vm0` idempotently and fails if `eno1` differs from the recorded baseline.
- `cosmo_host/deploy/nomad/preflight.sh` exits `1` if any required check fails; `WARN` results do not affect the exit code. `cosmo_host/deploy/nomad/vm/entrypoint.sh` refuses to start unless it runs as root and the source mount, ownership, writability, toolchain, release copy, and state directory checks pass; it then `exec`s the host as `administrator` via `setpriv`. `cosmo_host/deploy/release.sh` builds only a verified commit, polls health for up to 90 attempts, and rolls `current` back on restart or health failure unless restart is skipped.

## Connections

These scripts depend on `systemctl`, `curl`, `docker`, `nomad`, `openssl`, `python3`, `cargo`, `mkosi`, `tailscale`/`tailscaled`, `nft`, `iptables`, `ip`, and `ss`. They reference host paths under `/data`, `/etc/cosmo-guest`, `/etc/wanda`, `/opt/kata/bin`, `/run`, and the release layout under `/data/opt/cosmo-host`. `cosmo_host/deploy/guests/install.sh` talks to Nomad at `[link removed]`; `cosmo_host/deploy/nomad/vm/build.sh` prints a next step using `[link removed]`. `cosmo_host/deploy/nomad/migrate-databend.sh` embeds a Python Databend HTTP client.

## Review notes

Check exact JSON substring matching in health and release gating when endpoint payloads change, and keep health criteria consistent between `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh`. Review changes to defaults, state-file locations, and restart commands for operator-stopped units. In the distro pipeline, check pin handling separately for pre-existing, image-sourced, and cargo-built executors, and treat build-directory deletion and overlay copying as destructive surfaces. In guest, VM, and network scripts, check hardcoded addresses, ports, paths, usernames, and certificate/token file modes together across apply, revert, preflight, install, and entrypoint files.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-alert.sh`
- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/distro/build.sh`
- `cosmo_host/deploy/distro/manifest.py`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/nomad/migrate-databend.sh`
- `cosmo_host/deploy/nomad/net/apply.sh`
- `cosmo_host/deploy/nomad/net/revert.sh`
- `cosmo_host/deploy/nomad/net/tailnet-only-revert.sh`
- `cosmo_host/deploy/nomad/net/tailnet-only.sh`
- `cosmo_host/deploy/nomad/preflight.sh`
- `cosmo_host/deploy/nomad/vm/build.sh`
- `cosmo_host/deploy/nomad/vm/entrypoint.sh`
- `cosmo_host/deploy/release.sh`
