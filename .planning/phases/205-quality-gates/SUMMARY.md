# Phase 205 — Quality gates (part 1)

Milestone v23. No issue tracking, by owner ruling.

## Delivered
- Zero compile warnings. One was a real bug: a `\n` in a comment of the
  Ultrathink probe script became a newline, so the rest of the comment ran as a
  command on every probe (the `would be stripped empty` noise).
- Dead code removed from the event-currents checkpoint verifier (unreachable
  clauses, unused restore helpers and successor guard); no behaviour change.
- host-ci compiles with `--warnings-as-errors`, runs clippy on both crates and
  no longer runs twice per pull request; the kernel job runs only for kernel
  changes.
- Dependency alerts: omp-sandbox `tokio`; non-breaking fixes in the agentOS
  spike lockfile. Still open: transitive `minimatch`/`uuid` alerts that need a
  breaking `@rivet-dev/agentos` upgrade.

## Verified
`mix compile --force --warnings-as-errors` clean; `mix test` 339 passed;
`cargo clippy -D warnings` on both crates; `cargo check` in omp-sandbox.

## Part 2 — security and operations
- Browser pages send a same-origin Content-Security-Policy.
- Sobelow runs in CI (medium and above); the one recorded skip is a file path
  flagged as a secret.
- host-ci actions pinned to commit SHAs.
- `Flow` returns an error for unencodable payloads instead of crashing.
- Boot warns about missing credential files.
- `cosmo_host/deploy/cosmo-host.service` and runbook steps for the operator
  token and systemd; `.bazelignore` covers build output.

Not done: `Req` migration (all three `:httpc` callers reach loopback services
with timeouts; the dependency was judged not worth the transport risk).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-36 Open minimatch/uuid dependency alerts: **fixed** — no open Dependabot alert for them (the only two open are in `witness_program`, trading code, out of scope); `omp-sandbox/package.json` overrides uuid.
- CQ227-37 `Req` migration not done: **refused** — all `:httpc` callers reach loopback services with timeouts; the dependency is not worth the transport risk (record's own reason).
