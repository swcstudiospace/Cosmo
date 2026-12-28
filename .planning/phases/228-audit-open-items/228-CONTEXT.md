# Phase 228: v23/v24 audit open items — context

## Specification

Requirements AUD-01..04 and steps 228.1-228.5: `.planning/milestones/v26-REQUIREMENTS.md`. Sources: the
`## Open` sections of `milestones/v23-MILESTONE-AUDIT.md` and `milestones/v24-MILESTONE-AUDIT.md`.

## Goal

Every Open entry of the v23 and v24 audits is done, ruled on, or recorded as closed.

## Depends on

Nothing. 226 depends on it (board parity).

## Files

- cosmo_host/native/cosmo_executor/src/{exec.rs,sys.rs,tests/units.rs,tests/mod.rs}
- cosmo_host/test/agent/jobs_test.exs
- .planning/milestones/v23-MILESTONE-AUDIT.md, v24-MILESTONE-AUDIT.md

## Findings

- Executor flake: the output copier was stopped 2 s after a command's end and discarded what was
  still in the pipes, without marking it truncated. A copier held up on a loaded host lost it. A
  product defect, not only a test one.
- Jobs flake: the 5 s wait was shorter than a kill can take on a loaded host. No leaked process was
  seen: 51,712 kills of the same bwrap jail and 2,464 kills through `Jobs` all ended; the latter
  took up to 7.1 s at load average about 170.
- The repo does not ship the bridge launcher `bridge.py`: `python3 -m muse_session_provider.server`
  exits 78 without `KBRIDGE_LAUNCHER`. No copy was found in the Cosmo history, kanbanos or kanban.

## Guards

- Never touch trading code.
- Owner-gated acts (service install, live data export, rulings) are recorded, not performed.
- Gates are never weakened.
