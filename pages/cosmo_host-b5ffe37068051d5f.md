<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"3ca8af70f417f6de538dc63beabb7638500b2787fdc2c7d87f090866ac31938a","sourceSha":"19ba90f100f3057ac5fb87d46396763a7e97ccc9","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase contains deployment and operational scripts for running `cosmo-host`, provisioning its Nomad guests, and restarting or rolling it back when health probes fail.

## Interface

- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments and has no caller in the given sources. Environment: `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`).
- `cosmo_host/deploy/release.sh` takes one optional argument, a git ref (default `main`). Environment: `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), `HEALTH_URL`.
- `cosmo_host/deploy/guests/install.sh` is invoked as `install.sh [--user NAME]` or `install.sh --uninstall`, with `NAME` defaulting to `SUDO_USER`. On success it writes `/etc/cosmo-guest/guests.env` containing `COSMO_NOMAD_ADDR`, `COSMO_NOMAD_TOKEN`, `COSMO_NOMAD_CACERT`, `COSMO_NOMAD_CLIENT_CERT`, and `COSMO_NOMAD_CLIENT_KEY`, and prints that the host must be run with `COSMO_GUESTS_ENV` pointing at that file and restarted.

## Contracts

- Health predicate, duplicated in `cosmo_host/deploy/cosmo-host-health.sh` and the `healthy()` function in `cosmo_host/deploy/release.sh`: `curl -fsS` must succeed and the body must contain the substrings `"status":"ok"` and `"native":"loaded"`. There is no JSON parsing.
- `cosmo_host/deploy/cosmo-host-health.sh` runs under `set -u` only. On success it deletes `${STATE_DIRECTORY}/failures` and exits 0. On failure it increments that file (unreadable file counts as 0); below the limit it writes the count back and exits 0, at the limit it deletes the file and runs `RESTART_CMD` as the final command.
- `cosmo_host/deploy/release.sh` runs under `set -euo pipefail`. A failed clone, checkout, build, or install aborts before the `current` symlink under `COSMO_HOST_ROOT` is moved. After `sudo systemctl restart cosmo-host`, `healthy()` polls 90 times at 2-second intervals with a 5-second curl timeout. A failed restart or a failed health check triggers `rollback()`, which re-points `current` at the previously captured target and restarts again; if there is no previous target, or it equals the new one, `rollback()` does nothing and returns 0.
- `cosmo_host/deploy/guests/install.sh` runs under `set -euo pipefail` and aborts via `die` (message to stderr, exit 1) when prerequisites fail: non-root `EUID`, missing `docker`/`nomad`/`curl`/`python3`/`openssl`, missing or empty files under `/etc/wanda`, inactive `wanda-nomad`, a missing or root owner, or Docker runtimes lacking `kata-linux` or `kata-asterinas`.
- In `cosmo_host/deploy/guests/install.sh`, the guest image tag is `cosmo-guest:` plus the `docker build -q` output with the `sha256:` prefix stripped. The client certificate under `/etc/cosmo-guest/tls` is recreated (825 days) when the key is missing/empty, when `openssl x509 -checkend` fails for 90 days, or when `openssl verify` against the Wanda CA fails; the key is owned by the host account with mode `0400`, the certificate `0644`. An existing token read from `guests.env` is discarded if `GET /v1/acl/token/self` rejects it, in which case all tokens named `cosmo-guest` are deleted and a new one is created. `guests.env` is written under `umask 077`, owned by the host account, mode `0400`.
- Setup verification in `cosmo_host/deploy/guests/install.sh` dispatches one guest per kernel (`linux`, `asterinas`), waits up to 300 polls of 0.2 s for a `running` allocation, and dies unless `uname -srm` answers, the interface list is exactly `lo `, and `touch /usr/local/bin/probe` fails inside the guest. It runs `cosmo-executor --sole --wipe --root /alloc/data`, then `--sole --end` with failure tolerated (`|| true`), and dies unless all allocations reach `complete`, `failed`, or `lost` within 150 polls of 0.2 s.
- With `--uninstall`, `cosmo_host/deploy/guests/install.sh` purges jobs in reverse-sorted ID order, deletes tokens and the policy, retries namespace deletion up to 300 times at 0.2 s and dies if the namespace remains, removes `cosmo-guest` Docker images, and deletes `/etc/cosmo-guest`.

## Connections

- `cosmo_host/deploy/cosmo-host-health.sh` depends on `curl`, `grep`, and the command in `RESTART_CMD`.
- `cosmo_host/deploy/release.sh` depends on `gh` (commit lookup and clone), `git`, `mix`, `cargo`, `/data/dev/env.sh` sourced inside the build subshell, the `cosmo_turn_port` binary from `native/cosmo_kernel/Cargo.toml` installed to `priv/native/cosmo_turn_port`, and `sudo systemctl restart cosmo-host`.
- `cosmo_host/deploy/guests/install.sh` depends on pre-existing Wanda state: `/etc/wanda/tls/nomad-agent-ca.pem`, its CA key, global CLI certificate/key, `/etc/wanda/nomad-management.token`, and the `wanda-nomad` systemd unit. It talks to Nomad at `[link removed]`, passing the token through a process-substitution header file rather than an argument, and consumes `cosmo_host/deploy/guests/Dockerfile`, `cosmo_host/deploy/guests/host-policy.hcl`, `cosmo_host/deploy/guests/cosmo-guest.nomad.hcl`, and the executor sources under `native/cosmo_executor`; the contents of those referenced files are not in the given sources.

## Review notes

- Change the health predicate in both `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` together, and check the substring match against the real `/health` body shape.
- Check that `STATE_DIRECTORY` in `cosmo_host/deploy/cosmo-host-health.sh` is persistent and writable by the invoking account; a lost or shared counter changes when restarts happen, and non-numeric file contents flow into shell arithmetic.
- In `cosmo_host/deploy/release.sh`, verify rollback paths for: no prior `current`, prior equal to new, restart failing while the old process still serves, and `healthy()` succeeding against a stale process.
- In `cosmo_host/deploy/guests/install.sh`, re-check file modes and ownership for `guests.env` and `client-key.pem` after any edit, the certificate-renewal conditions, and that uninstall ordering still drains allocations before namespace deletion.
- Any change to the install script's build step runs `docker build` as root from the checkout; confirm the Dockerfile and executor path resolution (`$here/../../native/cosmo_executor`) still point inside the intended tree.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
