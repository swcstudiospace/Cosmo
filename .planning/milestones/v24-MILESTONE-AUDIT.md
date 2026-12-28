# v24 milestone audit — Wanda base (2026-12-28)

Goal: port Wanda's stronger base into Cosmo: a verified policy core, durable
crash-only sessions, edit safety, context compaction, a Rust guest executor and
per-session microVM guests. Requirements: `v24-REQUIREMENTS.md`. Tracker: Plane
COSMO-37 and its phase issues.

## Shipped (all on `main`)

| Phase | PR | Commit | Gate |
|---|---|---|---|
| 212 verified core resync | #296 | `fb7658f0` | owner override, review 3/5 |
| 213 durable journal | #294 | `d2ba7663` | review 5/5 |
| 214 guest executor | #295 | `2e6478a9` | owner override, review 3/5 (driver 0/5) |
| 215 approvals, 216 recovery | #319 | `3488f59b` | owner override, review 2/5 (driver 3/5) |
| 219 guests | #320 | `3ae1fa0c` | owner override, review 3/5 (driver 0/5) |
| 217 edit safety, 218 compaction | #321 | `92359bcc` | owner override, review 3/5 (driver 3.5/5) |
| acceptance gaps | #323 | `79c3be5a` | review 5/5 |

Gate records, stated exactly:

- **Override** (owner card, 2026-12-28): merge with admin override once CI is
  green, at least two fix rounds are done and the latest round adds no real
  defect. The score and every disposition are recorded on each PR.
- On #320 the two findings marked blocker (F-43, F-53) were wrong.
- #295's review ledger stopped saving after round 6 (the verdict comment neared
  GitHub's 262,144-character limit); the 40 round-7 findings were checked one by
  one.
- A second session's commits on #320 (`8f031f7c`: a link-read race and a
  keeper crash path) and #321 (`6970a5e4`: its history cap broke WND-12) were
  not kept. Its follow-up PR #322 was closed.

## Requirements and evidence

| Requirement | Evidence |
|---|---|
| WND-01 policy in the core | `test/agent/policy_test.exs`; kernel conformance |
| WND-02 conformance | 39/39 transcripts on the Rattle ports and the Rust twin |
| WND-03 CRC-framed log | `cosmo_native` cargo tests; `test/agent/journal_file_test.exs` |
| WND-04 writer lease | `test/agent/journal_lease_test.exs` |
| WND-05 guest executor | `cosmo_executor` cargo tests, with and without openat2 |
| WND-06 fail-closed rules | `test/agent/approvals_test.exs`, "the rules file" (including a source that never answers) |
| WND-07 approvals API and LiveView | `test/agent/approvals_test.exs`; `test/cosmo_host_web/approvals_test.exs` |
| WND-08 boot recovery | `test/agent/recovery_test.exs` |
| WND-09 warden, default journal | `recovery_test.exs` crash-loop test; `journal_tee_test.exs` default-journal test |
| WND-10 shown lines | `test/agent/shown_test.exs` |
| WND-11 port-isolated core | `test/agent/core_test.exs` |
| WND-12 history search | `test/agent/history_test.exs` |
| WND-13 compaction | `test/agent/compaction_test.exs` |
| WND-14 guests | `test/agent/guests_test.exs`; `guests_live_test.exs` 2/2 on Linux 6.18.15 and Asterinas 5.13.0 |

## Gates at close

- On merged `main` `92359bcc`: compile with warnings as errors, format, unused
  dependencies, credo, dialyzer, sobelow, the turn-core port build, `mix test`,
  and `cargo test` plus clippy for `cosmo_native`, `cosmo_kernel` and
  `cosmo_executor` passed.
- Full suite on a tree identical to `92359bcc`: 1082 passed, 2 excluded (live
  guest tests).
- `rustfmt` and the executor run without openat2 passed in CI and before merge.

## Release

- `92359bccff2f` built by `deploy/release.sh`, previous release `acba245c5909`.
  The restart step failed (`sudo` blocked by "no new privileges" in the job)
  after `current` had already moved; the service was restarted by hand and came
  up healthy with the native code loaded and the turn-core port built.
- `release.sh` now points `current` back when a restart fails.

## Live checks

- **216.4 (kill -9):** session `agt-1668be9f4609853b`, host killed with SIGKILL
  mid-turn at 17:08:41 UTC and healthy again at 17:08:49. With no session API
  call after the restart, the host's provider request for that turn arrived at
  17:08:50 and then backed off, so boot recovery resumed it. The transcript held
  the input once and no tool call; cancel ended the turn as `interrupted`. The
  provider was a logging stub on the bridge port (see Open).
- **219.4 (guests):** `guests_live_test.exs` 2/2 on Linux 6.18.15 and
  Asterinas 5.13.0.

## Open

- **No model bridge on the live host:** nothing serves `127.0.0.1:18743`
  (`session-provider/deploy/harness-kanbanos-bridge.service` is not installed),
  so agent turns there retry for 30 minutes and end `provider_failed`. v24 did
  not change the provider, its address or the retry window.
- **Flaky tests:** `output_past_its_limit_is_dropped_and_said_so` (executor)
  failed once at load average 84, 12/12 reruns passed; `JobsTest` "a job killed
  right after it starts never stays running" predates v24.
- **Accepted limit:** after a rollback, a ledger slower than 2 s makes a session
  load from disk only, and ledger entries at or below the disk journal's last
  sequence number are not caught up.

## Behaviour changes

- An edit in the same reply as its read is refused.
- Lines read before a compaction summary no longer count as shown.
- A dead core is replaced; the fourth loss in one turn ends it as `kernel_lost`.
- A checkout without the port binary uses the NIF and warns each turn.
- Guests are opt-in (`COSMO_GUESTS_ENV=/etc/cosmo-guest/guests.env`); the bwrap
  jail stays the default.

## Phase 228 dispositions

| Open entry | Disposition |
|---|---|
| No model bridge on the live host | Open, owner-gated (sudo) and needs `bridge.py` from the Muse VM, which the repo does not ship. Install steps: `phases/228-audit-open-items/228-01-PLAN.md`. |
| Flaky tests | Fixed by phase 228 (v26 change). Executor: output already in the pipes is passed on when the copier is stopped. Jobs: the wait is 60 s against a 300 s sleep, so a leaked process still fails it. |
| Accepted limit: ledger slower than 2 s after a rollback | Closed as accepted; out of v26 scope. |
