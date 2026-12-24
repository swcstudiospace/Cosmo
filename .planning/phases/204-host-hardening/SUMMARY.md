# Phase 204 — Host hardening

Milestone v23 (Cosmo Super Intelligence). No issue tracking, by owner ruling.
Source of defects: host audit, 2026-12-24.

## Delivered
- Operator auth: every API route except `/health` needs the operator bearer
  token (`mix cosmo.operator_token`); the console needs HTTP Basic with the same
  token; principals come from the token, never from parameters.
- Dev/prod web config: loopback origins only, no committed dev secret, prod binds
  loopback unless `PHX_BIND` is set.
- Transitions are serialised inside the node process; the ledger insert commits
  before state advances; stale snapshots are rebuilt from ledger rows.
- Reconciler: ledger/flow outages report `unavailable`, never divergence or a
  crash; runs off the GenServer.
- Forge verification runs under bubblewrap (no network, no host secrets, fail
  closed) against a disposable copy; symlinked trees are refused everywhere the
  host reads or copies candidate files.
- Ledger SQL through one literal function; dispatch waits survive restarts; a
  continuum crash loop can no longer take down the endpoint.

## Operator note
Before relaunch run `mix cosmo.operator_token` on the host, or operator routes
answer 404 by design.

## Verified
`mix test`: 380 passed (baseline 339). No new compiler warnings in changed files.

## Deferred to the follow-up PR (depends on #222 merging)
Dispatch bound check-then-act race; `kept_tools` stubs and twin crate coverage.
