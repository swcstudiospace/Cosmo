<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"15fed11abda0cb346cb0acf5d4965f52c5b4dc2bd64c73ee45d68aa929829512","sourceSha":"3ae1fa0ccd2d24d314d10f3df7900edb2ecda76e","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides shell scripts for deploying, health-checking, and provisioning guest infrastructure for the `cosmo-host` service.

## Interface

- `cosmo_host/deploy/cosmo-host-health.sh` is an executable script with no arguments shown. It reads `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`). No caller is shown in the given source.
- `cosmo_host/deploy/release.sh` takes an optional ref argument (default `main`) and reads `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL` (default `[link removed]`). No caller is shown.
- `cosmo_host/deploy/guests/install.sh` accepts `--user NAME` or `--uninstall`, reads the invoking account from `SUDO_USER` when `--user` is absent, and writes `/etc/cosmo-guest/guests.env` containing `COSMO_NOMAD_ADDR`, `COSMO_NOMAD_TOKEN`, `COSMO_NOMAD_CACERT`, `COSMO_NOMAD_CLIENT_CERT`, and `COSMO_NOMAD_CLIENT_KEY`. Its final output instructs setting `COSMO_GUESTS_ENV` to that file for the host.

## Contracts

- In `cosmo_host/deploy/cosmo-host-health.sh`, a probe succeeds only when `curl -fsS -m 10` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"` as substrings; success deletes the failure-count file and exits 0. Each failure increments the persisted count; below the limit it writes the count and exits 0, at the limit it deletes the count file and runs `$RESTART_CMD` unquoted.
- In `cosmo_host/deploy/release.sh`, running under `set -euo pipefail`, the target commit is resolved through `gh api`, materialised under `$root/releases/<​first 12 chars of sha>`, checked out detached, and built in `<​dir>/cosmo_host` with `mix deps.get` and `mix compile` after sourcing `/data/dev/env.sh`. `$root/current` is switched to that directory and `cosmo-host` is restarted before health is checked. Health requires the same two substrings over up to 90 attempts; on failure it exits 1, first repointing `$root/current` to the previous target and restarting only when a previous target exists and differs from the new one.
- In `cosmo_host/deploy/guests/install.sh`, running under `set -euo pipefail`, installation requires root, a non-root existing owner, the tools `docker nomad curl python3 openssl`, five non-empty files under `/etc/wanda`, an active `wanda-nomad` service, and Docker runtimes including `kata-linux` and `kata-asterinas`; each unmet condition exits 1 via `die`. It tags the built image as `cosmo-guest:<​digest without sha256: prefix>`, applies the Nomad namespace, policy, and job, recreates the client certificate when it is missing, expires within 90 days, or fails `openssl verify`, and replaces the stored token when it is absent or rejected by `/v1/acl/token/self`. It then dispatches one guest for each of `linux` and `asterinas` and requires a running allocation, `lo` as the only network interface, a failed write to `/usr/local/bin/probe`, and eventual terminal allocation status, exiting 1 otherwise. Uninstall stops and purges jobs in reverse-sorted order, deletes tokens named `cosmo-guest` and the policy, retries namespace deletion up to 300 times, removes `cosmo-guest` images, and deletes `/etc/cosmo-guest`.

## Connections

- `cosmo_host/deploy/cosmo-host-health.sh` depends on `curl`, `grep`, and the command in `RESTART_CMD`; it persists state in `$STATE_DIRECTORY/failures`, which the script does not create.
- `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `mix`, `curl`, `sudo systemctl`, and `/data/dev/env.sh`.
- `cosmo_host/deploy/guests/install.sh` depends on Docker, Nomad at `[link removed]`, and pre-existing Wanda files under `/etc/wanda`, including its CA, management token, and client credentials. It references `cosmo_host/deploy/guests/Dockerfile`, `cosmo_host/deploy/guests/host-policy.hcl`, `cosmo_host/deploy/guests/cosmo-guest.nomad.hcl`, and the `native/cosmo_executor` directory; their contents are not in the given source.

## Review notes

- Check any change to the health substrings, probe timeout, failure limit, or state-file location in both `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh`, since each hardcodes its own copy.
- Check permission and ownership changes in `cosmo_host/deploy/guests/install.sh`: the client key and `guests.env` are set to mode `0400` and owned by the host account, while the CA and client certificate are `0644`.
- Check changes to retry counts and sleeps in `cosmo_host/deploy/release.sh` and `cosmo_host/deploy/guests/install.sh`, which bound how long a release rollback or guest verification can take.
- Check that changes to `cosmo_host/deploy/guests/install.sh` keep install and uninstall operating on the same names: namespace, job, policy, token, and image are all `cosmo-guest`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
