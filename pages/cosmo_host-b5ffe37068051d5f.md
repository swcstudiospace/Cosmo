<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"53563fa80cd39ba1b0e38609d49b8ea7724f86f141b95edd50a854d1edde9da2","sourceSha":"92359bccff2f0d82fe9a684c7deaa7083ea38bf0","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase contains deployment scripts that release the Cosmo host, periodically restart it when it stops answering health checks, and provision its Nomad-managed guest environment.

## Interface

- `cosmo_host/deploy/release.sh` accepts an optional Git ref, defaulting to `main`. It is configured through `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL` (default `[link removed]`). No caller is shown in the provided source.
- `cosmo_host/deploy/cosmo-host-health.sh` takes no command-line arguments. Its interface is `HEALTH_URL`, `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`). No caller is shown in the provided source.
- `cosmo_host/deploy/guests/install.sh` is invoked with either `--user NAME` or `--uninstall`. When `--user` is omitted, it defaults to `SUDO_USER`. It writes configuration intended to be consumed by setting `COSMO_GUESTS_ENV=/etc/cosmo-guest/guests.env` for the Cosmo host.

## Contracts

- A health probe succeeds in both `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` only when `curl -fsS` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`.
- `cosmo_host/deploy/cosmo-host-health.sh` persists a failure count in `$STATE_DIRECTORY/failures`. A successful probe removes that file. A failed probe below the limit stores the incremented count and exits `0`; reaching the limit removes the count and runs `try-restart`.
- `cosmo_host/deploy/release.sh` resolves the requested ref to a commit SHA, checks out that SHA under `$COSMO_HOST_ROOT/releases/<​first-12-of-sha>`, builds it there, points `$COSMO_HOST_ROOT/current` at it, and restarts `cosmo-host`. It polls health up to 90 times, two seconds apart. On failure, it restores the previous `current` target if one exists and differs, restarts again, and exits `1`.
- `cosmo_host/deploy/guests/install.sh` requires root, a non-root existing owner account, the commands `docker`, `nomad`, `curl`, `python3`, and `openssl`, pre-existing files under `/etc/wanda`, an active `wanda-nomad` service, and Docker runtimes including `kata-linux` and `kata-asterinas`. It aborts with `die` messages when these checks fail, and runs under `set -euo pipefail`.
- Install creates or reuses a client certificate unless it is missing, expires within 90 days, or fails verification against the Nomad CA. It replaces a Nomad token that is absent or no longer accepted, writes `guests.env` with mode `0400` owned by the host account, and sets the client key to mode `0400` owned by that account. It then dispatches one guest for each of `linux` and `asterinas`, requiring each to reach `running`, report only the `lo` network interface, fail a write to `/usr/local/bin/probe`, and reach a terminal allocation state.
- Uninstall stops and purges jobs in the `cosmo-guest` namespace in reverse-sorted ID order, deletes tokens named `cosmo-guest`, deletes the policy and namespace when present, removes the `cosmo-guest` Docker image, and deletes `/etc/cosmo-guest`. Namespace deletion is retried up to 300 times and aborts if the namespace still exists.

## Connections

- `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `mix`, `cargo`, `curl`, `systemctl`, `/data/dev/env.sh`, and the `cosmo-host` systemd service. It builds the checkout's `cosmo_host` directory and `native/cosmo_kernel/Cargo.toml` binary target `cosmo_turn_port`.
- `cosmo_host/deploy/cosmo-host-health.sh` depends on `curl`, `grep`, the failure-count file, and the configurable restart command.
- `cosmo_host/deploy/guests/install.sh` depends on files under `/etc/wanda`, a Nomad server at `[link removed]`, Docker, the image build rooted at `native/cosmo_executor`, and the sibling files `cosmo_host/deploy/guests/Dockerfile`, `cosmo_host/deploy/guests/host-policy.hcl`, and `cosmo_host/deploy/guests/cosmo-guest.nomad.hcl`, whose contents are not shown here.

## Review notes

- Check changes to the two health-body substrings or timeout and retry counts in both places, since `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh` duplicate the health predicate.
- Check any change to the failure-count file handling, `HEALTH_FAILS`, or the use of `try-restart`, since these determine whether repeated probe failures restart the service and whether an already-stopped service stays stopped.
- Check credential and permission changes around the Nomad token header, `guests.env`, certificate renewal, and ownership of `client-key.pem`.
- Check the verification loop for each kernel, especially interface, writability, and termination assertions, before weakening any of them.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
