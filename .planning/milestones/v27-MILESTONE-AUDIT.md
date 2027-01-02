# v27 milestone audit — Agent basics (2026-12-30)

Goal: every agent session died and could only be restarted through Plane, and runs on GitHub could not
be unblocked. v27 closes 50 verified agent-basics gaps, led by session durability and unblocking.
Requirements: `v27-REQUIREMENTS.md`. Tracker: Plane project COSMO (programme COSMO-208).
Worktrees, branches and scratch clones: `v27-RECONCILIATION.md`.

**Status: merged and deployed 2027-01-01; post-release fixes deployed 2027-01-02.** GitHub Actions
jobs still do not start ("account is locked due to a billing issue"), so no check ran: the owner had
the PRs merged on local test results (2026-12-30, HTIL `htil-bd3262a06fb5`). Deployed live in
release `219a507796b0` (main `219a5077`, Nomad alloc `2001f23c`, image `f5984dab`, `/ready` 8/8).
Redeployed 2027-01-02 in release `a15e04d146cd` (main `a15e04d1`, job v35, alloc `4d3b613a`, image
`913a38275799`, `/ready` 8/8) carrying main `a15e04d1` including #506 (session-provider
no-quarantine; provider host release `a15e04d146cd` active) and #502/#503 console source. Console
Space Path B publish for #502/#503 remains pending on the Muse VM.

## Delivery

| Wave | Phases | PR | Merge commit |
|---|---|---|---|
| 0: green main, reconciliation | — | #440 | `ab779760` |
| A: survive | 231–235 | #441 | `94e97646` |
| B: unblock | 236–240 | #442 | `d41800f3` |
| C: robust | 241–243 | #443 | `cd20e8f2` |
| D: graceful, close-out | 244, 245 | #444 | `ea74984b` |

The docs PRs #436, #437 and #439 merged after them. At `c322df2c` everything outside `.planning/`
equals the tested head `b02939a2`.

## Requirements

"Met" means on `main`: code plus the named tests. Test paths are under `cosmo_host/test/`.

| ID | PR | Status | Evidence, or what a later check fixed (in #444) |
|---|---|---|---|
| AGB-01 | #441 | met | `agent/recovery_test`, `agent/engine_test`, `agent/goals_test` |
| AGB-02 | #441 | met | `agent/muse_provider_test` |
| AGB-03 | #441 | met | `agent/engine_test` |
| AGB-04 | #442 | met | `agent/recovery_test` |
| AGB-05 | #441 | met | `agent/recovery_test` |
| AGB-06 | #442 | met | `cosmo_host_web/agent_control_test` |
| AGB-07 | #442 | met | `agent/session_lifecycle_test`; test added |
| AGB-08 | #441 | met | `agent/supervisor_isolation_test`, `cosmo_host/deploy_test`; release gate fixed |
| AGB-09 | #441 | met | `cosmo_host/deploy_test` |
| AGB-10 | #441 | met | `cosmo_host/deploy_test` |
| AGB-11 | #442 | met | `agent/jobs_test`, `agent/recovery_test`; test added |
| AGB-12 | #442 | met | `agent/session_lifecycle_test`, `cosmo_host_web/agent_control_test`; one-link open now resumes |
| AGB-13 | #442 | met | `tracker/projector_test`; reports now name the `/cosmo` comment (#443) |
| AGB-14 | #443 | met | `cosmo_host_web/controllers/hook_controller_test`; Plane comment test added |
| AGB-15 | #441 | met | `agent/muse_provider_test`, `agent/session_test`; goal judge fixed |
| AGB-16 | #441 | met | `agent/session_test`, `agent/grokbot_provider_test` |
| AGB-17 | #441 | met | `agent/jobs_test`; test added |
| AGB-18 | #441 | met | `cosmo_host/lsp_broker_test` |
| AGB-19 | #443 | met | `agent/recovery_test`, `agent/muse_provider_test`, `agent/grokbot_provider_test`; child sessions fixed |
| AGB-20 | #442 | met | `cosmo_host_web/agent_control_test`; failed turns now listed |
| AGB-21 | #442 | met | `agent/session_lifecycle_test` |
| AGB-22 | #442 | met | `agent/session_lifecycle_test`, `cosmo_host_web/agent_control_test`; test added |
| AGB-23 | #442 | met | `agent/journal_file_test`, `agent/journal_tee_test` |
| AGB-24 | #442 | met | `agent/session_lifecycle_test`; test added |
| AGB-25 | #442 | met | `agent/session_lifecycle_test`; halt now stops planning |
| AGB-26 | #442 | met | `agent/session_lifecycle_test`, `agent/scheduler_test` |
| AGB-27 | #444 | met | `agent/engine_test`, `agent/session_test`, `agent/agent_api_test` |
| AGB-28 | #441 | met | `agent/recovery_test` |
| AGB-29 | #444 | met | `agent/engine_test`, `agent/session_test` |
| AGB-30 | #442 | met | `agent/session_lifecycle_test`, `agent/scheduler_test`; test added |
| AGB-31 | #442 | met | `cosmo_host_web/controllers/ops_controller_test`, `cosmo_host/deploy_test` |
| AGB-32 | #442 | met | `agent/alerts_test`; test added |
| AGB-33 | #442 | met | `cosmo_host_web/controllers/ops_controller_test`; stale gauge fixed |
| AGB-34 | #444 | met | `agent/drain_test` |
| AGB-35 | #441 | met | `agent/engine_test`; jitter above the bridge floor fixed |
| AGB-36 | #441 | met | `agent/muse_provider_test`, `agent/session_test` |
| AGB-37 | #443 | met | `agent/muse_provider_test`, `agent/session_test` |
| AGB-38 | #444 | met | `agent/provider_slots_test`, `agent/engine_test`; no circuit breaker by design |
| AGB-39 | #443 | met | `agent/compaction_test`; many small messages fixed |
| AGB-40 | #443 | met | `agent/compaction_test` |
| AGB-41 | #443 | met | `agent/compaction_test` |
| AGB-42 | #443 | met | `agent/goals_test` |
| AGB-43 | #442 | met | `connections/exec_test`, `mcp_call_test`, `cosmo_host/lsp_broker_test` |
| AGB-44 | #441 | met | `agent/policy_test` |
| AGB-45 | #441 | met | `agent/workspace_test`, `boot_check_test` |
| AGB-46 | #444 | met | `agent/redact_test`, `agent/redact_wiring_test`, `agent/journal_tee_test`, `agent/session_test` |
| AGB-47 | #443 | met | `agent/scheduler_test` |
| AGB-48 | #443 | met | `board_bridge_test` |
| AGB-49 | #441 | met | `board_write_test`, `board_ledger_plane_test` |
| AGB-50 | #443 | met | `dispatch_origination_test`, `harness_controller_test` |

## Review

- Each wave had an adversarial review before it was committed.
- Waves A–C were then checked criterion by criterion by reading code and tests. It found seven partly
  met requirements, one design deviation (AGB-12), one release-gate gap (AGB-08) and missing criterion
  tests; all are fixed in #444.
- Wave D review: seven findings, two of them P1; all fixed with tests.

## Gates (local; CI did not run)

- `mix test` on the wave D tree: 2038 passed, 3 excluded. The tracker-report change (#443) and the
  last tests came after it; their files passed (13/13, 69/69).
- `mix format --check-formatted`, `deps.unlock --check-unused`, `credo`, `deps.audit`,
  `verify.carried`, `dialyzer`, `sobelow`: all pass.
- `cargo test` in `native/cosmo_native`: 11 passed. No Rust source changed.

## Open

- CI: fix the GitHub billing lock. Until then no check runs on `main` or on new PRs.
- Deploy (HTIL `htil-fdf97e31b422`): **deployed 2027-01-01 to the Nomad/Kata VM** — release
  `219a507796b0`, alloc `2001f23c`, `/ready` 8/8. The host-systemd items below were not used on this
  host and remain unverified there: `loginctl enable-linger`, reinstall the units (`KillMode=mixed`,
  alert units), set `COSMO_AGENT_WORKSPACE`, `COSMO_LSP_ROOTS`, the webhook secrets and actor lists,
  the tracker tokens and `COSMO_ALERT_WEBHOOK_URL`; forward only `/hooks/*` (`docs/deployment.md`).
- Not verified live: the Plane webhook's payload and actor fields come from Plane's documentation, not
  a captured delivery. GitHub, Plane, Muse and Grok Bot are faked in tests.
- Known limits: a reply with prose, calls and trailing commentary is read as a final answer; a plain
  comment to a given-up session is refused until `/cosmo resume`.
- Scratch clones reconciled 2027-01-02 per owner instruction: 46 Cosmo clones audited, 45 removed, active `tool-report-w1p/cosmo` kept; unique refs preserved under `refs/scratch-reconciled/...`; workspace pass removed 176 clones and 58 clean worktrees (`v27-RECONCILIATION.md`).
