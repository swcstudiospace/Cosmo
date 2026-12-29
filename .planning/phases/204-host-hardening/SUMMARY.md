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

## Review round 2 (37 findings)
Fixed: node reads restore first and never write over an unreadable record;
corrupt or gapped ledger data is refused without crash loops; dispatch waits
close safely, never double-tick and end with the ledger disabled; LIKE
prefixes are literal; the operator token must be a private regular file;
console cookies carry an HMAC; the jail forbids nested user namespaces; trials
run only the named module; promotion checks every artefact kind.
Left as designed: a failed flow count leaves the verdict to the other legs; a
continuum tree that gave up (`:shutdown`) restarts; staging-dir writers are
trusted.
`mix test` 388 passed.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-34 Deferred: dispatch check-then-act race: **fixed** — 2beb9254 (#249), originations under `:global.trans`.
- CQ227-35 Deferred: `kept_tools` stubs and twin-crate coverage (208 left the stubbed tools out): **fixed** — 435d97ee (#252); `@crates` lists all four crates.
