# Wave 2: the Cosmo host returns by itself (Linear SPE-53425)

Cosmo upgrade programme, 2026-12-27. Observed: the BEAM had been up 20 minutes because a relaunch was needed by
hand; nothing restarted it, and it served the source checkout, so branch work reached production.

## Design

- Release copy `/data/opt/cosmo-host/releases/<sha>`, `current` symlink; `deploy/release.sh` builds, switches,
  restarts, and rolls back when `/health` does not come back.
- `deploy/cosmo-host.service`: `Restart=always`, boot, journal, env from `/data/dev/env.sh`
  (`COSMO_CONNECTOR_ALLOW`), `COSMO_APP_ROOT` for the `qua_*` gate and scan tools.
- `cosmo-host-health.timer`: restart after three failed probes (a live BEAM serving errors).

## Acceptance

Kill the BEAM: it returns unaided and answers `durable_status` through the connector. Boot persistence is stated as
reboot-tested or unit-verified only, never implied.

## Summary (2026-12-27)

- Installed and cut over on Texas with release `4beb88d7d697`. The manual BEAM was stopped.
- `kill -9` at 06:20:26Z: healthy again at 06:20:35Z (PID 2735296 -> 2758744, `NRestarts=1`); `durable_status` 200
  before and after (receipts 2412 -> 2413).
- Watchdog timer enabled; its probe succeeds. Restart logic tested against a dead port with a stubbed restart.
- Boot: `systemctl enable`d, not reboot-tested.
- Interim: the installed unit sets the app root with `ELIXIR_ERL_OPTIONS`; after this lands, the next release plus a
  unit reinstall switches it to `COSMO_APP_ROOT`.
