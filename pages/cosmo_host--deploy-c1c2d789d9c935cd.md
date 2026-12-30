<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"3443d214d154339c0a71f996d728a7112f7247dbf73a138f6ebf92dacd4cf0e3","sourceSha":"17e3dbda96490677a8c43170e48cf315880eb7d1","sources":["cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/nomad/migrate-databend.sh","cosmo_host/deploy/nomad/net/apply.sh","cosmo_host/deploy/nomad/net/revert.sh","cosmo_host/deploy/nomad/preflight.sh","cosmo_host/deploy/nomad/vm/build.sh","cosmo_host/deploy/nomad/vm/entrypoint.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase deploys, builds, checks, and rolls back the Cosmo host and its guest, distro, Nomad, and VM artefacts.

## Interface

- `cosmo_host/deploy/cosmo-host-alert.sh` takes one required `UNIT` argument and is invoked as a failure notifier; `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments and restarts `cosmo-host.service` after repeated probe failures.
- `cosmo_host/deploy/release.sh` takes an optional git ref (default `main`), and `cosmo_host/deploy/nomad/vm/build.sh`, `cosmo_host/deploy/nomad/preflight.sh`, and `cosmo_host/deploy/nomad/net/revert.sh` take no arguments.
- `cosmo_host/deploy/distro/build.sh` takes no arguments; `cosmo_host/deploy/distro/manifest.py` exposes `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BIN --definition FILE --measured FILE`.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`; `cosmo_host/deploy/nomad/migrate-databend.sh` accepts `--dry-run`, `--source-url`, `--target-url`, `--database`, `--password-file`, `--source-user`, `--target-user`, `--force`, and `-h/--help`; `cosmo_host/deploy/nomad/net/apply.sh` takes no positional arguments.
- Behaviour is configured through environment variables named in each script, including `COSMO_ALERT_WEBHOOK_URL`, `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, `RESTART_CMD`, `OUT`, `BUILD_DIR`, `MKOSI`, `LOAD_MAX`, `ALLOW_HIGH_LOAD`, `SOURCE_URL`, `TARGET_URL`, `DATABASE`, `CONFIRM_PUBLIC_IP`, `AUTO_REVERT_SECONDS`, `COSMO_RELEASE_DIR`, `COSMO_KATA_IMAGE`, `COSMO_HOST_ROOT`, `COSMO_HOST_SOURCE`, `COSMO_TAILSCALE_AUTHKEY_FILE`, and `COSMO_TAILSCALE_REQUIRED`.

## Contracts

- `cosmo_host/deploy/cosmo-host-alert.sh` exits `0` without posting when `COSMO_ALERT_WEBHOOK_URL` is empty, otherwise posts JSON with `unit`, `host`, and UTC `time` via `curl -fsS -m 10`; a missing `UNIT` fails under `set -u`.
- `cosmo_host/deploy/cosmo-host-health.sh` clears its failure counter only when `/health` contains `"status":"ok"` and `"native":"loaded"` and `/ready` contains `"agent_supervisor":"ok"` without `"turn_core":"down"`; after `HEALTH_FAILS` (default `3`) consecutive failures it removes the counter and uses `systemctl try-restart`, or `reset-failed` plus `start` when the unit is failed.
- `cosmo_host/deploy/release.sh` resolves the ref to a commit, builds in `/data/opt/cosmo-host/releases/<​sha12>`, switches `current`, restarts the service, requires the same health checks plus absence of `"agent_between_turns":"down"`, `"journal":"down"`, or `"turn_core":"down"` within 90 attempts, and rolls back to the previous `current` on restart or health failure.
- `cosmo_host/deploy/distro/manifest.py` rejects definitions whose interpolated fields fail token, text, absolute-path, user-name, service-name, or `executor_sha256` hex checks, rejects service names containing `..` or `/`, and refuses `render` build directories that are symlinks or outside `/data/administrator/scratch/` or `/tmp/` after deleting an existing directory.
- `cosmo_host/deploy/distro/build.sh` canonicalises `OUT`/`BUILD_DIR`, exits `1` without `mkosi`, refuses load average at or above `LOAD_MAX` (default `40`) unless `ALLOW_HIGH_LOAD=1`, requires a non-empty ELF `cosmo-executor`, enforces `executor_sha256` for pre-existing and image-sourced binaries, prints the digest path taken for the cargo fallback, and exits `1` if `mkosi` produces no tree.
- `cosmo_host/deploy/guests/install.sh` requires root, required tools, Wanda files, active `wanda-nomad`, Kata runtimes, and a non-root owner; `--uninstall` purges jobs, tokens, policy, namespace, image, and `/etc/cosmo-guest`.
- `cosmo_host/deploy/nomad/migrate-databend.sh` validates the database as a simple identifier, reads the password from file, makes no target writes with `--dry-run`, refuses non-empty target tables without `--force`, truncates with `--force`, and fails if exported row count changes during migration or any final count mismatches.
- `cosmo_host/deploy/nomad/net/apply.sh` refuses without `CONFIRM_PUBLIC_IP=1`, the expected `eno1` address `69.30.247.163/25`, default route via `69.30.247.129`, or when `69.30.247.196` is already assigned elsewhere; `cosmo_host/deploy/nomad/net/revert.sh` deletes `cosmo-vm0` idempotently and fails if `eno1` no longer matches those checks or the recorded baseline.
- `cosmo_host/deploy/nomad/preflight.sh` prints `PASS`/`FAIL`/`WARN`, exits `1` on any required failure, and permits warnings.
- `cosmo_host/deploy/nomad/vm/entrypoint.sh` requires root, mountpoints for the source and `/data/dev`, source ownership `1000:1000` writable by `administrator`, a complete release copy, and optionally a Tailscale auth key when `COSMO_TAILSCALE_REQUIRED=1`, then `exec`s the host as `administrator`.

## Connections

- Host lifecycle scripts depend on `systemd`, `curl`, `git`, `mix`, `cargo`, and files under `/data/opt/cosmo-host`, `/data/dev/env.sh`, and `$HOME/.omega-host/env`.
- Distro files depend on `python3`, `mkosi`, `docker`, `cargo`, and a distro port binary speaking 4-byte big-endian length-prefixed JSON over stdio with `MAX_FRAME` `4194304` and `CHUNK_SIZE` `512`.
- Guest and Nomad files depend on `docker`, `nomad`, `openssl`, Kata runtimes, `/etc/wanda`, `/etc/cosmo-guest`, Databend HTTP query endpoints, `ip`, `systemd-run`, `tailscale`, `setpriv`, and hardcoded host addresses and ports.

## Review notes

- Check any change to health or readiness string matching against both endpoints, failure-counter reset behaviour, and the distinction between `try-restart`, `start`, and rollback.
- Check path canonicalisation, allowed build roots, executor sourcing order and pin enforcement, definition validation, manifest ordering by UTF-8 path bytes, and judge pass separation between definition and measured digests.
- Check credential handling, token and certificate file modes and ownership, namespace/job purge ordering, and that uninstall and migration paths do not write on dry-run or without `--force`.
- Check hardcoded IPs, ports, usernames, image names, and mount paths in `cosmo_host/deploy/nomad/preflight.sh`, `cosmo_host/deploy/nomad/net/apply.sh`, `cosmo_host/deploy/nomad/net/revert.sh`, and `cosmo_host/deploy/nomad/vm/entrypoint.sh` whenever the target host layout changes.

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
