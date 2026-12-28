# runners-upgrade W2 — Cosmo host self-return (PLAN)

Programme: runners-upgrade-2026-12-28 · Wave W2 · Owner: Ove · Date: 2026-12-28

## Problem

cosmo_host historically ran from a manual launch on Texas; it did not return after the
2026-12-25 reboot and served a CompileError page for ~31 hours unnoticed.

## Task

Put cosmo_host under systemd supervision: unit enabled at boot (WantedBy
multi-user.target), restart on failure, detached launch, environment from
/data/dev/env.sh including COSMO_CONNECTOR_ALLOW. Acceptance: kill the BEAM and
watch systemd return it unaided; prove the connector answers afterwards; run the
leverage pass (qua_gates_run, durable_status, lead_roster_status).

## Finding on inspection (2026-12-28)

The supervision work had already landed as cosmo-upgrade W2 (PR #288, commit
eb4bd67f): cosmo-host.service + cosmo-host-health.timer installed and enabled.
This wave therefore VERIFIED that landed state against the brief's requirements
and ran the acceptance test live, rather than re-doing the install.
