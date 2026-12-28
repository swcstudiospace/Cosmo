<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"889cc03a30f4b1feae54f63c5d2db822451d626b99dd635632d161551610b4e4","sourceSha":"345961b1ec4c44c833b9463390ff035c2779c0fe","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase contains deployment scripts that install Cosmo's guest infrastructure, publish a release to the live host, and restart the host after repeated health-probe failures.

## Interface

- `cosmo_host/deploy/guests/install.sh` is invoked as `install.sh [--user NAME]` or `install.sh --uninstall`. The owner defaults to `$SUDO_USER`; `--user` requires an argument. It exits non-zero with usage on unknown arguments and when preconditions fail.
- `cosmo_host/deploy/release.sh` takes an optional Git ref, defaulting to `main`. It reads `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL` (default `[link removed]`).
- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments. It reads `HEALTH_URL`, `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`).

## Contracts

- In `cosmo_host/deploy/cosmo-host-health.sh`, a probe succeeds only when `curl -fsS -m 10` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`. Success deletes `$STATE_DIRECTORY/failures` and exits 0. Each failure increments that file; below the limit it exits 0 without restarting, and at the limit it deletes the file and runs `$RESTART_CMD` unquoted.
- In `cosmo_host/deploy/release.sh`, the same two substrings define health. `healthy()` makes up to 90 attempts with a 5-second curl timeout and 2-second sleeps. If restart or the health check fails, it relinks `current` to the previously resolved target when one exists and differs from the new release, restarts again, and rechecks health; it exits 1 when the new release does not become healthy.
- In `cosmo_host/deploy/guests/install.sh`, the install path requires root, tools `docker nomad curl python3 openssl`, non-empty files under `/etc/wanda`, an active `wanda-nomad` service, a non-root existing owner, and Docker runtimes containing `kata-linux` and `kata-asterinas`. It aborts before changes when these checks fail. Verification dispatches one guest per kernel (`linux`, `asterinas`), waits for a `running` allocation, requires the interface list to be exactly `lo `, requires `touch /usr/local/bin/probe` inside the guest to fail, runs `cosmo-executor --sole --wipe --root /alloc/data` and `--sole --end`, and requires all allocations to reach `complete`, `failed`, or `lost`.
- The uninstall path in `cosmo_host/deploy/guests/install.sh` purges jobs in reverse-sorted ID order, deletes tokens named `cosmo-guest`, deletes the policy and namespace, removes Docker images tagged `cosmo-guest`, and deletes `/etc/cosmo-guest`.

## Connections

- `cosmo_host/deploy/guests/install.sh` depends on paths under `/etc/wanda` (CA, management token, client certificates) and the Nomad API at `[link removed]`. It applies `host-policy.hcl` and `cosmo-guest.nomad.hcl` beside the script, builds a Docker image from `native/cosmo_executor` using the sibling `Dockerfile`, writes credentials to `/etc/cosmo-guest/guests.env`, and tags the image `cosmo-guest:<​image ID without sha256:>`.
- `cosmo_host/deploy/release.sh` resolves the ref through `gh api`, clones with `gh repo clone` if `$dir/.git` is absent, checks out the SHA detached, then in `cosmo_host` sources `/data/dev/env.sh`, runs `mix deps.get` and `mix compile`, builds `cosmo_turn_port` and `cosmo_verify_port` with Cargo, and installs them into `priv/native/`. It points `$root/current` at the release directory and controls the host through `sudo systemctl restart cosmo-host`.
- `cosmo_host/deploy/cosmo-host-health.sh` depends only on `curl`, `grep`, and the configured restart command.

## Review notes

- Check any change to the health substrings, timeout, attempt counts, or sleep intervals in both `cosmo_host/deploy/cosmo-host-health.sh` and `healthy()` in `cosmo_host/deploy/release.sh` together, since both gate restarts and rollback.
- In `cosmo_host/deploy/release.sh`, verify rollback still captures `previous` before relinking `current`, and that a failed restart does not count the still-running old process as success.
- In `cosmo_host/deploy/guests/install.sh`, check file modes and ownership after changes: `guests.env` and `client-key.pem` are `0400`, `client.pem` and `ca.pem` are `0644`, and the certificate is regenerated when missing, expiring within 90 days, or failing `openssl verify`. Review changes to token reuse, which re-reads `COSMO_NOMAD_TOKEN` from the existing env file and replaces it only when the self-token request fails.
- In `cosmo_host/deploy/guests/install.sh`, confirm the verification loop still fails when a guest never starts, exposes interfaces beyond `lo`, has a writable probe path, or never ends.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
