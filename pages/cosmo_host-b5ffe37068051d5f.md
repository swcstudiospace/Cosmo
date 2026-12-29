<!-- openwiki:v1 {"module":"cosmo_host","sourcesHash":"739f72bc69ff83d0b0070cc8fecd95e40854a2f6fad60661f9b2f490232f9648","sourceSha":"6f1bd2707f04a6300d4ab670a986961aae9d59ff","sources":["cosmo_host/deploy/cosmo-host-health.sh","cosmo_host/deploy/guests/install.sh","cosmo_host/deploy/release.sh"]} -->
# cosmo_host

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part provides deployment, release, and health-based restart automation for the Cosmo host and its Nomad guest infrastructure.

## Interface

- `cosmo_host/deploy/cosmo-host-health.sh` takes no arguments. It reads `HEALTH_URL` (default `[link removed]`), `HEALTH_FAILS` (default `3`), `STATE_DIRECTORY` (default `/var/lib/cosmo-host-health`), and `RESTART_CMD` (default `systemctl try-restart cosmo-host.service`). No caller is shown in the given sources.
- `cosmo_host/deploy/guests/install.sh` is invoked as `install.sh [--user NAME]` or `install.sh --uninstall`, with `NAME` defaulting to `SUDO_USER`. It writes `COSMO_NOMAD_ADDR`, `COSMO_NOMAD_TOKEN`, `COSMO_NOMAD_CACERT`, `COSMO_NOMAD_CLIENT_CERT`, and `COSMO_NOMAD_CLIENT_KEY` to `/etc/cosmo-guest/guests.env` and prints an instruction to set `COSMO_GUESTS_ENV` to that path for the host.
- `cosmo_host/deploy/release.sh` takes an optional ref argument (default `main`) and reads `COSMO_HOST_ROOT` (default `/data/opt/cosmo-host`), `COSMO_HOST_REPO` (default `swcstudiospace/Cosmo`), and `HEALTH_URL`.

## Contracts

- In `cosmo_host/deploy/cosmo-host-health.sh`, a probe succeeds only when `curl -fsS -m 10` succeeds and the body contains both `"status":"ok"` and `"native":"loaded"`; success deletes the `failures` count file and exits 0. Each failure increments the persisted count: below the limit it writes the count and exits 0, at the limit it deletes the count and runs the restart command.
- In `cosmo_host/deploy/release.sh`, `healthy` repeats the same two substring checks up to 90 times with a 2-second sleep and a 5-second curl timeout. The `current` symlink is switched before `systemctl restart cosmo-host`; on restart failure or failed health check it attempts rollback to the previously resolved `current` target when that target exists and differs from the new directory, then exits 1.
- In `cosmo_host/deploy/guests/install.sh`, execution requires root, an existing non-root owner, the tools `docker`, `nomad`, `curl`, `python3`, and `openssl`, several non-empty files under `/etc/wanda`, an active `wanda-nomad` service, and Docker runtimes containing `kata-linux` and `kata-asterinas`; any failed check exits via `die`. A client certificate is regenerated when the key is missing, when `openssl x509 -checkend` fails for 90 days, or when verification against the CA fails. `guests.env` and `client-key.pem` are given mode `0400`, `client.pem` mode `0644`. An existing token is discarded when the Nomad token-self lookup fails, after which all tokens named `cosmo-guest` are deleted before a new one is created.
- The install verification dispatches one job per kernel (`linux`, `asterinas`), waits for a `running` allocation, and fails unless the guest's sorted interface list is exactly `"lo "`, a write to `/usr/local/bin/probe` fails, and all allocations reach `complete`, `failed`, or `lost`. The `--uninstall` path purges jobs in reverse sorted order, deletes matching tokens and the policy, retries namespace deletion, removes `cosmo-guest` images, and removes `/etc/cosmo-guest`.

## Connections

- `cosmo_host/deploy/cosmo-host-health.sh` depends on `curl`, `grep`, a persistent state directory, and `systemctl`.
- `cosmo_host/deploy/release.sh` depends on `gh`, `git`, `mix`, `cargo`, `/data/dev/env.sh`, `native/cosmo_kernel/Cargo.toml`, `systemctl`, and `curl`. It builds `cosmo_turn_port`, `cosmo_verify_port`, and `cosmo_distro_port` into `priv/native/`.
- `cosmo_host/deploy/guests/install.sh` depends on Docker, a Nomad server at `[link removed]`, files under `/etc/wanda/tls`, `native/cosmo_executor`, and files in its own directory (`Dockerfile`, `host-policy.hcl`, `cosmo-guest.nomad.hcl`) whose contents were not given.

## Review notes

- Check any change to the `/health` response format against the exact substring checks duplicated in `cosmo_host/deploy/cosmo-host-health.sh` and `cosmo_host/deploy/release.sh`.
- Check changes to failure counting in `cosmo_host/deploy/cosmo-host-health.sh` against persistence of the `failures` file across invocations, and changes to `RESTART_CMD` handling against the `try-restart` default.
- Check changes to `cosmo_host/deploy/release.sh` for ordering of symlink switch, restart, health check, and rollback, and for the case where there is no previous release.
- Check changes to `cosmo_host/deploy/guests/install.sh` for file permissions and ownership on `guests.env` and TLS files, token and certificate replacement conditions, and the uninstall ordering of jobs, tokens, policy, and namespace.

<!-- openwiki:generated -->

## Files

- `cosmo_host/deploy/cosmo-host-health.sh`
- `cosmo_host/deploy/guests/install.sh`
- `cosmo_host/deploy/release.sh`
