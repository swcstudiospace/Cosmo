<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"a6551cdf0eecec6b04587949e0d799f6b455dc52d8864d5987125349a04bd3dd","sourceSha":"a0813389ea11e980ab5ae2062b95bbb45b9dd73a","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides shell scripts to release `cosmo-host`, probe its health and restart it after repeated failures, and provision its Nomad guest infrastructure.

## Interface

- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments. Environment variables `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`) configure it. No caller is shown in the given sources.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`. Without `--user`, `NAME` defaults to `SUDO_USER`. On success it prints the `COSMO_GUESTS_ENV=/etc/cosmo-guest/guests.env` setting for the host. Internal helpers are `die`, `step`, `api`, `asked`, `delete_tokens`, and `purge_jobs`.
- `cosmo_host/deploy/release.sh` accepts an optional ref (default `main`). Environment variables `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL` configure it. Internal helpers are `healthy` and `rollback`.

## Contracts

- `cosmo_host/deploy/cosmo-host-health.sh` runs under `set -u` only. A probe succeeds only when `curl -fsS -m 10` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`; success deletes the `failures` counter file and exits 0. Each failure increments that file; below the limit it writes the count and exits 0, at the limit it deletes the file and runs the restart command as its final command.
- `cosmo_host/deploy/guests/install.sh` runs under `set -euo pipefail`, requires root, and aborts via `die` when required tools (`docker`, `nomad`, `curl`, `python3`, `openssl`), Wanda files under `/etc/wanda`, active `wanda-nomad`, a non-root existing owner, or Docker runtimes `kata-linux` and `kata-asterinas` are missing. It regenerates the client certificate only when the key is absent, the certificate fails a 90-day `openssl x509 -checkend` check, or `openssl verify` against the CA fails, and replaces the Nomad token when absent or rejected by `/v1/acl/token/self`. It writes `guests.env` with mode `0400` owned by the host account. Verification dispatches one guest per kernel (`linux`, `asterinas`), requires a running allocation within 300 polls, requires `ip -o link` output to be exactly `lo `, requires `touch /usr/local/bin/probe` to fail, runs `cosmo-executor --sole --wipe --root /alloc/data`, and requires all allocations to reach `complete`, `failed`, or `lost` within 150 polls. `--uninstall` purges jobs in reverse sorted order, deletes matching tokens and the policy, retries namespace deletion up to 300 times, removes `cosmo-guest` images, and deletes `/etc/cosmo-guest`.
- `cosmo_host/deploy/release.sh` runs under `set -euo pipefail`. It resolves the ref to a SHA via `gh api`, clones into `releases/<​first 12 SHA characters>` if `.git` is absent, checks out the SHA detached, builds the Elixir app and four Rust binaries, installs them under `priv/native/`, then points `current` at the release and restarts `cosmo-host`. `healthy` requires the same two health-body substrings within 90 attempts of `curl -m 5` plus 2-second sleeps. On restart failure or failed health, `rollback` repoints `current` to the previous release when one exists and differs, restarts, and re-checks health; the script exits 1.

## Connections

- `cosmo_host/deploy/cosmo-host-health.sh` depends on `curl`, `grep`, and the configured restart command.
- `cosmo_host/deploy/guests/install.sh` depends on files and the running Nomad created outside the given sources under `/etc/wanda`, and on `deploy/guests/Dockerfile`, `deploy/guests/host-policy.hcl`, `deploy/guests/cosmo-guest.nomad.hcl`, and `native/cosmo_executor`, whose contents are not shown.
- `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `mix`, `cargo`, `/data/dev/env.sh`, `systemctl`, and manifests at `native/cosmo_kernel/Cargo.toml` and `native/cosmo_agentos_port/Cargo.toml`, whose contents are not shown. The kernel build omits `--locked`; the AgentOS build uses it.

## Review notes

- Check changes to the duplicated health predicate and defaults in `cosmo_host/deploy/cosmo-host-health.sh` and `healthy` in `cosmo_host/deploy/release.sh` together, including counter persistence across invocations.
- Check changes to token and certificate handling in `cosmo_host/deploy/guests/install.sh`: `NOMAD_TOKEN` is exported for Nomad CLI calls, `asked` passes it via `curl -H @​<​(printf ...)`, and `guests.env` is written under `umask 077` then set to `0400`.
- Check uninstall ordering, namespace-deletion retry limits, and the image tag derived from the Docker build ID in `cosmo_host/deploy/guests/install.sh`.
- Check `current` symlink handling and the previous-release guard in `cosmo_host/deploy/release.sh` whenever restart, health, or rollback timing changes.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
