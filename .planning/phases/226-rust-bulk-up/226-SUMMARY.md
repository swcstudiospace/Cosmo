# Phase 226 — Rust bulk-up and console T2/T3

PR #340, merged 2026-12-29T00:15:13Z (`4b6dd21e`) under the owner's ruling (all CI green, no 5/5
required). Not deployed. **Not complete:** live mirror parity (BULK-02) and the
release run (BULK-03) are owner-gated.

## Built

- 226.1: `226-CENSUS.md`, 149 host modules, no Rust move. `Workspace.search` is still above 2 s under
  load (about 3.1 s, from about 4.9 s, after cutting its line handling); a move would change accepted
  patterns and error text (BULK-01).
- 226.2 (T2): full `Board.Logic`, chain-sealed writes with reseal, mirror import that refuses stale
  exports, write routes behind `board_write` and the mirror behind `board_mirror` (both refused by
  default), `mix board.latency`. The Space stays canonical.
- 226.3 (T3): LiveView list, status board, search and detail with liveness, call groups and mirror
  stamp; side-by-side table against the historical console logic on a fixture. `queryEntries` is not
  ported (O9).
- 226.4: pre-release checks on a scratch host and the post-release checklist in
  `226-VERIFICATION.md`. 226.4.1 and 226.4.2 are done on merged `4b6dd21e`; 226.4.3 has not run.

## Review

One blocker on the read side (display caps hid the newest entries) and warnings (`mix board.latency`
could overwrite real entries under `:host`; a non-JSON body answered 500): fixed. The sobelow and
dialyzer failures found during 226.4 are fixed in the gate run below.

Muse review on the PR, three rounds: fixed F-1 (hardening), F-7, F-8, F-9, F-10, F-13 and F-15; the rest
are dispositioned on the PR.

## Gates

host-ci run 52415273945 on `main` at `4b6dd21e` (all v26 code) succeeded: compile with warnings as errors,
format, credo, dependency audit, dialyzer, sobelow and clippy; `mix test` 1314 passed, 2 excluded; `cargo test`
cosmo_native 5, cosmo_kernel 17, cosmo_executor 71 (twice, once without `openat2`), cosmo_redact 15.
