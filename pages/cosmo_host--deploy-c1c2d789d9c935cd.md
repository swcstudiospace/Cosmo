<!-- openwiki:v1 {"module":"cosmo_host/deploy","sourcesHash":"619826d6f9a081d9175491709dae2979bf44a187f387eb3699cca511c5d024c6","sourceSha":"facdfeda81546aa300f800cfcca3defddae93a09","sources":["cosmo_host/deploy/cosmo-host-alert.sh","cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/distro/build.sh","cosmo_host/deploy/distro/manifest.py","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/nomad/migrate-databend.sh","cosmo_host/deploy/nomad/net/apply.sh","cosmo_host/deploy/nomad/net/revert.sh","cosmo_host/deploy/nomad/preflight.sh","cosmo_host/deploy/nomad/vm/build.sh","cosmo_host/deploy/nomad/vm/entrypoint.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host/deploy

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module contains the scripts that build, release, monitor, and provision the Cosmo host, its guests, and its Nomad/Kata deployment environment.

## Interface

- `cosmo_host/deploy/cosmo-host-alert.sh` takes one required `UNIT` argument and posts JSON containing the unit, `uname -n` hostname, and UTC time to `$COSMO_ALERT_WEBHOOK_URL`; `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments and probes `${HEALTH_URL:-[link removed]`.
- `cosmo_host/deploy/release.sh` takes an optional git ref (default `main`), and `cosmo_host/deploy/guests/install.sh` takes `--user NAME` or `--uninstall`.
- `cosmo_host/deploy/distro/build.sh` takes no arguments; `cosmo_host/deploy/distro/manifest.py` exposes `render <​definition> <​build_dir>`, `measure <​root> <​out> [--name NAME]`, and `judge --port BIN --definition PATH --measured PATH`, plus the functions `validate_definition`, `render`, `measure`, `judge`, `chunked`, `chunk_digest`, `frame`, `read_exact`, `load_manifest`, and class `Port`.
- `cosmo_host/deploy/nomad/migrate-databend.sh` accepts `--dry-run`, `--source-url`, `--target-url`, `--database`, `--password-file`, `--source-user`, `--target-user`, `--force`, and `-h|--help`; `cosmo_host/deploy/nomad/preflight.sh`, `cosmo_host/deploy/nomad/net/apply.sh`, `cosmo_host/deploy/nomad/net/revert.sh`, `cosmo_host/deploy/nomad/vm/build.sh`, and `cosmo_host/deploy/nomad/vm/entrypoint.sh` take no positional arguments, with `apply.sh` rejecting any.

## Contracts

- `cosmo_host/deploy/cosmo-host-alert.sh`: an unset or empty webhook prints a message and exits 0; otherwise the exit status is that of `curl -fsS -m 10`.
- `cosmo_host/deploy/cosmo-host-health.sh`: success requires `"status":"ok"` and `"native":"loaded"` in `/health` and `"agent_supervisor":"ok"` without `"turn_core":"down"` in `/ready`, which deletes the failure-count file and exits 0; each failure increments `${STATE_DIRECTORY:-/var/lib/cosmo-host-health}/failures`, exiting 0 below `${HEALTH_FAILS:-3}` and, at the limit, deleting the counter and running `systemctl reset-failed` plus `start` for a failed unit, or `${RESTART_CMD:-systemctl try-restart cosmo-host.service}` otherwise.
- `cosmo_host/deploy/release.sh`: it resolves a commit, clones and checks it out under `/data/opt/cosmo-host/releases/<​sha12>`, builds with `MIX_ENV=prod`, creates `SECRET_KEY_BASE` in the env file if absent, repoints `current`, restarts `cosmo-host`, and requires the health/`/ready` check to pass within 90 attempts at 2-second intervals, otherwise it repoints `current` to the previous release, restarts, and rechecks.
- `cosmo_host/deploy/distro/manifest.py`: `validate_definition` enforces token, user-name, service-name, absolute-path, quoted-text, and optional 64-hex pin shapes, rejecting `..` and `/` in service names; `render` rejects symlinked or out-of-root build directories (only `/data/administrator/scratch/` and `/tmp/` prefixes), deletes an existing build directory, and regenerates `mkosi.conf`, sysusers entries, and service symlinks; `measure` skips symlinks and non-regular files and sorts entries bytewise by path; `judge` rejects frames over 4194304 bytes, requires `verified` verdicts with 64-hex digests in both passes and the seal, and returns failure on the first mismatch.
- `cosmo_host/deploy/distro/build.sh`: it refuses to build when the 1-minute load average is at least `${LOAD_MAX:-40}` unless `ALLOW_HIGH_LOAD=1`, requires an executable mkosi, and requires the pre-existing or `cosmo-guest`-image-sourced executor to be non-empty, ELF, and matching `executor_sha256` when pinned, while the cargo fallback only records its digest.
- `cosmo_host/deploy/guests/install.sh`: it exits unless run as root with `docker`, `nomad`, `curl`, `python3`, and `openssl` present, Wanda files present, `wanda-nomad` active, a non-root existing owner, and both Kata runtimes registered; uninstall purges jobs, tokens, policy, namespace, image, and `/etc/cosmo-guest`, and install verifies each dispatched guest starts, has only `lo`, has an unwritable root path check, runs the executor wipe and end commands, and reaches a terminal allocation state.
- `cosmo_host/deploy/nomad/migrate-databend.sh`: the database name must match `^[A-Za-z_][A-Za-z0-9_]*$`, `--dry-run` writes nothing, a non-empty target table aborts without `--force` (which truncates it), a source row-count change during export aborts, and any final count mismatch exits non-zero after printing `MISMATCH` lines.
- `cosmo_host/deploy/nomad/net/apply.sh`: it refuses without `CONFIRM_PUBLIC_IP=1`, without `69.30.247.163/25` on `eno1`, without the default route via `69.30.247.129 dev eno1`, or if `69.30.247.196/` appears on another interface; `cosmo_host/deploy/nomad/net/revert.sh` deletes `cosmo-vm0` idempotently and fails if it persists, if `eno1` or the route differ from expectation, or if the recorded baseline differs.
- `cosmo_host/deploy/nomad/preflight.sh`: it prints `PASS`/`FAIL`/`WARN` lines and exits 1 if any required check fails; warnings do not affect the exit code. `cosmo_host/deploy/nomad/vm/build.sh` fails on non-`x86_64`, missing `mix.exs` or `_build/prod`, or missing `docker`; `cosmo_host/deploy/nomad/vm/entrypoint.sh` fails unless started as root with the expected mountpoints, ownership `1000:1000`, writable source check, readable `/data/dev/env.sh`, and a complete release copy, and makes a missing Tailscale authkey fatal only when `COSMO_TAILSCALE_REQUIRED=1`.

## Connections

These files depend on `systemd` (`systemctl`, `systemd-run`), `curl`, `docker`, `nomad`, `cargo`, `mkosi`, `python3`, `openssl`, and `tailscale`/`tailscaled` binaries; on HTTP endpoints for health, readiness, Nomad, and Databend `/v1/query`; on files under `/etc/wanda`, `/etc/cosmo-guest`, `/data`, `/opt/kata/bin`, `/run`, and `/home/administrator/.omega-host`; and on environment variables including `COSMO_ALERT_WEBHOOK_URL`, `HEALTH_URL`, `HEALTH_FAILS`, `STATE_DIRECTORY`, `RESTART_CMD`, `OUT`, `BUILD_DIR`, `MKOSI`, `COSMO_RELEASE_DIR`, `COSMO_KATA_IMAGE`, and the `COSMO_VM_*`/`COSMO_TAILSCALE_*` variables in `cosmo_host/deploy/nomad/vm/entrypoint.sh`.

## Review notes

Check hardcoded addresses, ports, paths, usernames, and digests (for example `69.30.247.196`, `127.0.0.1:4000`, `4646`, `5646`–`5648`, `100.93.222.46`) whenever topology changes; check any new interpolated definition or SQL field against the validators in `cosmo_host/deploy/distro/manifest.py` and `cosmo_host/deploy/nomad/migrate-databend.sh`; check destructive operations (`shutil.rmtree` in render, namespace/job/token deletion, `docker rmi -f`, `TRUNCATE TABLE`, `rm -rf`) for target and ordering; check secret handling where tokens and passwords are read from files, passed through headers, pipes, or heredoc environment; and check that health, readiness, rollback, and guest-verification predicates still cover every dependency a change adds.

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
