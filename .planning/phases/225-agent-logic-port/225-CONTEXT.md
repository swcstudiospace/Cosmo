# Phase 225: Agent-logic port — context

## Specification

`.planning/milestones/v26-REQUIREMENTS.md`, phase 225 (ALP-01, ALP-02, ALP-03).
Tracker COSMO-15. Inventory: `225-INVENTORY.md`.

## Goal

Every row of the porting inventory is landed, ported as a Rust crate wired by NIF
into the continuum, or refused with a reason.

## Depends on

Nothing. 226 follows this phase.

## Findings

- v23 207-209, v24 212-219 and #266-#270 landed almost all of the census.
- One row is open and worth Rust: R29, secret redaction of tool output.
- Tool output reaches the journal and the model by two paths:
  `agent/session.ex` `finish_call/4` and `agent/jobs.ex` `notify/1` (a runtime input).
  It is cut before either (`jobs.ex` `slice/3`, `workspace.ex` `read/4` and
  `match_lines/3`), so those sources scrub first. The mask keeps byte length.

## Plans

| Plan | Wave | Content |
| --- | --- | --- |
| 225-01 | 1 | 225.2 redaction crate, host wiring, CI |
| 225-02 | 2 | 225.3 continuum check record |

225.1 is done: `225-INVENTORY.md`.

## Files that must not be edited

- `cosmo_host/lib/cosmo_host/{desk_core,kept_tools,native,agent/frame}.ex` and the
  tests named in the shared-folder rules (other branches own them). The new NIF
  therefore has its own crate and Elixir module instead of extending `CosmoHost.Native`.
- `docs/` pages rewritten by PR #334, `.gitignore`, `.bazelrc`. The existing
  ignore rules already cover a new crate (`/native/*/target/`, `/priv/native/*.so`).

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- Gates are never weakened. No code from evot.

## Owner-gated (none blocks the work)

| Item | Recommended default |
| --- | --- |
| Original W1 19-row table from the Muse VM | proceed with the rebuilt inventory; reconcile rows if the table is supplied |
| Reversing a refusal (R09, R26, R28, R34 are the likely candidates) | keep refused |
| Secrets already in existing journals | leave them; the log is append-only and is not rewritten |
| Deploying the change | phase 230 release; nothing is deployed here |
