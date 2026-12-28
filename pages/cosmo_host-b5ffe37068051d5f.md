<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"51f779c4c8cac2895d676f145618c219b5b9bca6709ac6342e93c6bfe4852ec4","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase deploys `cosmo-host` releases and restarts the service after repeated health-probe failures.

## Interface

`cosmo_host/deploy/cosmo-host-health.sh` is a standalone Bash probe with no arguments. It reads `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`). No caller is shown in the given source.

`cosmo_host/deploy/release.sh` is a standalone Bash script taking one optional argument, a Git ref (default `main`). It reads `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL` (same default as above). No caller is shown in the given source.

## Contracts

In `cosmo_host/deploy/cosmo-host-health.sh`, a probe succeeds only when `curl -fsS -m 10` on the health URL succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`. Success deletes the `$STATE_DIRECTORY/failures` counter file and exits `0`. Failure increments the stored count (absent file counts as `0`); below the limit it writes the count and exits `0`, at the limit it deletes the count file and runs the restart command. It runs under `set -u` only.

In `cosmo_host/deploy/release.sh`, execution runs under `set -euo pipefail`. It resolves the ref to a full SHA, uses the first 12 characters as the release directory name under `$COSMO_HOST_ROOT/releases/`, clones only when `$dir/.git` is absent, and detaches at that SHA. It builds in a subshell, repoints `$COSMO_HOST_ROOT/current` with `ln -sfn`, and restarts via `sudo systemctl restart cosmo-host`. `healthy()` polls up to 90 times with `sleep 2`, requiring the same curl and body checks; success exits `0`. Failure prints to stderr, and when a distinct previous target exists it repoints `current` back, restarts, and re-polls. The script exits `1` after any initial health failure, including after a rollback attempt.

## Connections

Both scripts depend on `curl`, `grep`, and a `cosmo-host.service` reachable through `systemctl`, plus the `/health` endpoint's response format. `cosmo_host/deploy/cosmo-host-health.sh` also depends on a writable state directory for the failure counter. `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `sudo`, `mix`, `seq`, and sourcing `/data/dev/env.sh` (with `set +u` temporarily disabled around it) before running `mix deps.get` and `mix compile` inside the cloned `cosmo_host` directory.

## Review notes

Check any change to the two grep strings or the curl flags in both files together, since the deploy gate and the restart probe must agree on what healthy means. Check the counter logic in `cosmo_host/deploy/cosmo-host-health.sh`: file location, increment, reset on success, and reset before restart. Check the unquoted `${RESTART_CMD:-...}` expansion and the exit codes on each branch. In `cosmo_host/deploy/release.sh`, check the 12-character directory naming, the clone-only-if-absent condition combined with `git checkout --detach`, symlink updates via `ln -sfn`, capture of `previous` before repointing, the 90-attempt poll, and that failure paths still reach `exit 1`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/release.sh`
