# Phase 208 — Agent engine

Milestone v23. No issue tracking, by owner ruling. Stacked on 204 and 207.

## Delivered
- `CosmoHost.Agent`: sessions driven by the proved turn kernel through a new
  `turn_frame` NIF; journal-before-ack; turn nodes on the continuum; approvals,
  cancel, capacity holds, restart from the journal; a reviver for crashes and
  boot, which never widens a session's tool grant.
- Muse provider over the bridge (bounded, prompt capped at 65,536 bytes) and
  built-in tools with effect classes (stubbed kept tools left out).
- Operator API and `/console/agents`.

Harness ideas taken from oh-my-pi, prime-agent and hermes-agent (MIT); nothing
copied from evot (no licence).

## Verified
`mix test` 417 passed; `cargo clippy -D warnings` clean.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-35 Deferred: `kept_tools` stubs and twin-crate coverage (208 left the stubbed tools out): **fixed** — 435d97ee (#252); `@crates` lists all four crates.
