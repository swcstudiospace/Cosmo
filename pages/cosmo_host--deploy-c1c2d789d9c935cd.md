<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"16a5722b892b29f10867c475fdaa97a0e7d31a1fe2e1853606ffe98862ee5ec7","sourceSha":"e3a59c692bacca7c1dcbf77c7f4ec6fb5aceb0b7","sources":["cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/nomad/migrate-databend.sh","cosmo_host/deploy/nomad/net/apply.sh","cosmo_host/deploy/nomad/net/revert.sh","cosmo_host/deploy/nomad/preflight.sh","cosmo_host/deploy/nomad/vm/build.sh","cosmo_host/deploy/nomad/vm/entrypoint.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/deploy` contains shell and Python tooling to release, run, monitor, and migrate the Cosmo host and its guest, Nomad, Kata VM, and distro artefacts.

## Interface

- `cosmo_host/deploy/cosmo-host-alert.sh` takes one required `UNIT` argument and posts JSON with `unit`, `host`, and UTC `time` to `$COSMO_ALERT_WEBHOOK_URL`.
- `cosmo_host/deploy/cosmo-host-health.sh` probes `${HEALTH_URL:-[link removed]` and the derived `/ready` URL, using `HEALTH_FAILS` and `STATE_DIRECTORY`; it restarts `cosmo-host.service` via `${RESTART_CMD:-systemctl try-restart cosmo-host.service}` or `reset-failed` plus `start`.
- `cosmo_host/deploy/release.sh` takes an optional git ref, honours `COSMO_HOST_ROOT`, `COSMO_HOST_SOURCE`, `HEALTH_URL`, `COSMO_HOST_ENV`, and `COSMO_RELEASE_NO_RESTART`, switches `$root/current`, and restarts `cosmo-host`.
- `cosmo_host/deploy/distro/build.sh` honours `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, and `ALLOW_HIGH_LOAD`; it calls `cosmo_host/deploy/distro/manifest.py` `render` and `measure`.
- `cosmo_host/deploy/distro/manifest.py` exposes CLI modes `render definition build_dir`, `measure root out [--name NAME]`, and `judge --port BIN --definition PATH --measured PATH`, returning `0`, `1`, or `2` from `main()`.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` and `--uninstall`; `cosmo_host/deploy/nomad/migrate-databend.sh` accepts `--dry-run`, `--source-url`, `--target-url`, `--database`, `--password-file`, `--source-user`, `--target-user`, `--force`, and `-h/--help`.
- `cosmo_host/deploy/nomad/net/apply.sh` takes no positional arguments and uses `CONFIRM_PUBLIC_IP` and `AUTO_REVERT_SECONDS`; `cosmo_host/deploy/nomad/net/revert.sh` takes no arguments shown; `cosmo_host/deploy/nomad/preflight.sh` takes no arguments.
- `cosmo_host/deploy/nomad/vm/build.sh` uses `COSMO_RELEASE_DIR` and `COSMO_KATA_IMAGE`; `cosmo_host/deploy/nomad/vm/entrypoint.sh` uses `COSMO_VM_ADDR`, `COSMO_VM_GATEWAY`, `COSMO_TAILSCALE_AUTHKEY_FILE`, `COSMO_TAILSCALE_STATE`, `COSMO_TAILSCALE_REQUIRED`, `COSMO_VM_OMEGA_DATABEND_URL`, and `COSMO_BIN`.

## Contracts

- `cosmo_host/deploy/cosmo-host-alert.sh` exits `0` without posting when the webhook variable is empty; otherwise it runs `curl -fsS -m 10`.
- `cosmo_host/deploy/cosmo-host-health.sh` clears the failure count only when `/health` contains `"status":"ok"` and `"native":"loaded"` and `/ready` contains `"agent_supervisor":"ok"` without `"turn_core":"down"`; it increments the count otherwise and restarts only after reaching the limit.
- `cosmo_host/deploy/release.sh` verifies the ref with `git rev-parse --verify`, builds with `MIX_ENV=prod`, polls health for 90 attempts at 2-second intervals, and symlinks back to the previous release on restart or health failure.
- `cosmo_host/deploy/distro/manifest.py` `validate_definition()` enforces token, text, absolute-path, user-name, service-name, and optional `executor_sha256` hex patterns; `render()` rejects symlinked or out-of-root build directories outside `/data/administrator/scratch/` and `/tmp/`, deletes an existing resolved directory, and regenerates `mkosi.conf`, `mkosi.extra/`, sysusers lines, and service symlinks.
- `cosmo_host/deploy/distro/manifest.py` `measure()` includes only non-symlink regular files, hashes contents with SHA-256, and sorts entries by UTF-8 path bytes; `judge()` enforces frame bounds, requires `verified` verdicts and 64-hex digests, and compares independently derived chunk-digest lists through `SEAL`.
- `cosmo_host/deploy/distro/build.sh` exits `1` when `mkosi` is missing, when load is at or above the limit without override, when no executor source exists, when a sourced executor fails the ELF/non-empty check, or when an image-sourced executor mismatches the pin; it also exits `1` when the output tree is absent.
- `cosmo_host/deploy/guests/install.sh` requires root, required tools, Wanda files, active `wanda-nomad`, a non-root owner, and both Kata runtimes; uninstall purges jobs, deletes tokens and policy, deletes the namespace, removes images, and removes `/etc/cosmo-guest`.
- `cosmo_host/deploy/nomad/migrate-databend.sh` validates the database identifier, reads the password from file, batches inserts at 500 rows or 900,000 bytes, refuses non-empty target tables without `--force`, and fails if any final row count differs.
- `cosmo_host/deploy/nomad/net/apply.sh` refuses without `CONFIRM_PUBLIC_IP=1`, expected `eno1` address `69.30.247.163/25`, default route via `69.30.247.129`, and no existing `69.30.247.196/` elsewhere; `cosmo_host/deploy/nomad/net/revert.sh` deletes `cosmo-vm0` if present and fails if `eno1`, the route, or the recorded baseline does not match.
- `cosmo_host/deploy/nomad/preflight.sh` prints `PASS`/`FAIL`/`WARN`, exits `1` if any required check fails, and exits `0` otherwise.
- `cosmo_host/deploy/nomad/vm/entrypoint.sh` requires root, mountpoints, ownership `1000:1000`, writable source, readable `/data/dev/env.sh`, complete release copy, and state directory; it drops to `administrator` via `setpriv` before `exec`.

## Connections

- Host services depend on `systemd` (`systemctl`, `systemd-run`), `curl`, `uname`, and HTTP `/health` and `/ready` endpoints.
- Distro tooling depends on `python3`, `mkosi`, `docker`, `cargo`, `sha256sum`, `od`, `/proc/loadavg`, and a distro port binary speaking 4-byte big-endian length-prefixed JSON over stdio.
- Guest and Nomad tooling depends on `docker`, `nomad`, `curl`, `openssl`, `python3`, Wanda files under `/etc/wanda`, Nomad at `[link removed]`, and Kata runtimes `kata-linux` and `kata-asterinas`.
- Migration depends on Databend HTTP `/v1/query` endpoints and a password file.
- VM tooling depends on Docker BuildKit, `/data/opt/cosmo-host/current/cosmo_host`, `ip`, `mountpoint`, `setpriv`, `tailscaled`/`tailscale`, and files under `/home/administrator/.omega-host` and `/data/dev`.

## Review notes

- Check changes to health substrings, failure-count persistence, restart commands, and rollback conditions, since they decide when a live host is restarted or reverted.
- Check defaults for URLs, addresses, ports, paths, image names, and the public addresses `69.30.247.163/25`, `69.30.247.196/25`, and gateway `69.30.247.129`, which are hardcoded in several scripts.
- Check validation in `cosmo_host/deploy/distro/manifest.py` before generated files, symlink targets, deletion roots, executor pinning, and frame-size limits.
- Check credential handling in `cosmo_host/deploy/guests/install.sh` and `cosmo_host/deploy/nomad/migrate-databend.sh`, including file modes, token replacement, certificate renewal, and process-argument exposure.
- Check destructive paths: namespace/job/token deletion, target-table truncation, `rmtree` in `render()`, macvlan deletion, and symlink switching in `cosmo_host/deploy/release.sh`.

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
- `cosmo_host/deploy/nomad/preflight.sh`
- `cosmo_host/deploy/nomad/vm/build.sh`
- `cosmo_host/deploy/nomad/vm/entrypoint.sh`
- `cosmo_host/deploy/release.sh`
