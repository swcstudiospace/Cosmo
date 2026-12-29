# runners-upgrade W2 — Cosmo host self-return (SUMMARY)

Status: LANDED (verification + acceptance) · 2026-12-28 · Executor: Muse W2 seat

## Verified state (Texas, baremetal-jxyc)

- Unit: /etc/systemd/system/cosmo-host.service — byte-identical to the repo copy
  cosmo_host/deploy/cosmo-host.service on main (diff clean).
- Directives: Type=simple, User=administrator,
  WorkingDirectory=/data/opt/cosmo-host/current/cosmo_host,
  ExecStart=/bin/bash -c 'source /data/dev/env.sh && exec mix phx.server',
  Restart=always, RestartSec=5, RequiresMountsFor=/data,
  [Install] WantedBy=multi-user.target. systemctl is-enabled: enabled.
- /data/dev/env.sh sets COSMO_CONNECTOR_ALLOW to exactly the 14 read tools
  (qua_gates_run, qua_secret_scan, qua_supply_chain_check, lead_brief, lead_doctor,
  lead_roster_status, lead_receipt_check, ult_status, ult_ship_assess,
  ult_sessions_list, ult_session_get, omega_capacity, durable_status, cron_jobs_list).
- Health watchdog: cosmo-host-health.timer enabled, probes /health every 60s,
  restarts the host after three failed probes.
- Running release: /data/opt/cosmo-host/releases/e019796b2f9f (= main HEAD at
  verification; PR #290 merged on top of the previously running release).

## Acceptance test — kill and return (2026-12-28, live)

- Old MainPID 1486694 SIGKILLed at 2026-12-28T00:15:13Z.
- systemd restarted the service at 00:15:18Z (RestartSec=5); new MainPID 239847.
- HTTP 200 on 127.0.0.1:4000 confirmed at 00:15:21Z — 8 seconds after the kill,
  unaided. NRestarts incremented to 2.

## Leverage pass (via custom.cosmo helper, after the restart)

- durable_status: answered by the NEW process — continuum-ledger (Databend),
  graphs 118, receipts 2639 (incrementing), snapshots 355, transitions 1004;
  reconciler "no report yet this boot" (fresh boot, expected).
- lead_roster_status: five supervised connections live (core, ultrathink,
  substrate, swarm, realm); packs [] (standing P-2 gap, not a failure).
- qua_gates_run: ok:true — mix_test 943 passed / 0 failures; cargo kernel
  5 passed; cargo trading 8 passed; all exits 0.

## Boot persistence

Boot persistence unit-verified (enabled + WantedBy multi-user.target),
NOT reboot-tested — no Texas reboot was authorised for this wave.

## Tracking

- Plane: COSMO project issue 800e82c0-b7c4-41a2-a705-59ab726fa9a8.
- No code PR was needed: the unit on main was already correct; this record is
  the only repo change.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-30 Boot persistence never reboot-tested: **open** — host last booted 2026-12-24 17:38 UTC, before the unit was installed. Owner-gated reboot; recommended default: check at the next planned reboot (230.2 records it), do not force one.
