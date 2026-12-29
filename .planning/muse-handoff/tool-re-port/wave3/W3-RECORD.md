# Wave 3 Record — Bounded Compute: the 9 NIF-vessel tools (Cosmo tool re-port BUILD)

**Outcome: 9 / 9 tools landed, registered/served (roster 44 → 53), and behaviourally checked. PR merged to main.**

- Repo: `swcstudiospace/Cosmo` (Texas `/home/administrator/src/repos/Cosmo`)
- Branch: `feat/reported-w3-nif-compute` (no worktrees, no fresh clones; work in the project folder on the existing branch, continuing the yield-held executor's checkpoint `15a16c36`)
- PR: [#349](https://github.com/swcstudiospace/Cosmo/pull/349)
- Merge commit: `1c31760dc66678018042fa7639601c9a829e9b8c`
- Realm pre-flight: fresh PASS for this resumption — `realm-provision.py --workspace /home/administrator/src/repos/Cosmo --force-probe` → PROVEN (sandbox already active; **no `realm up` run by this seat** — the designated-session hold was another actor's, used not released); `realm-binding-check.py --probe` → verdict **pass**, muse-ssh probe-attributed. Receipts: `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-29-provision.json`, `.../Cosmo-binding-receipt-2026-12-29-w3-continuation.json`.
- Lane discipline: only this lane's files were staged, by explicit path. Texas /data law held (scratch + behavioural scripts under `/data/administrator/scratch/w3-checks/`). No deployment: landing = merge to main (production host release unchanged).

## The 9 tools

Elixir layer in **`cosmo_host/lib/cosmo_host/bounded_compute.ex`** (`CosmoHost.BoundedCompute`) + **`cosmo_host/lib/cosmo_host/checkpoint_policy.ex`** (`CosmoHost.CheckpointPolicy`), 13 NIF stubs in `native.ex`, cores in `cosmo_host/native/cosmo_native/src/compute.rs` (checkpoint executor's work, landed at the checkpoint commit). Roster registration in `kept_tools.ex` (`@bounded_compute`, guarded dispatch clause inside the `dispatch/2` group). Roster verified live after merge: `CosmoHost.KeptTools.tools()` → **53**.

| Served name | Wrapper | Approval-required | Notes |
|---|---|---|---|
| `ast_grep` | `ast_search/1` | no | tree-sitter structural search; languages python/elixir/javascript/rust |
| `ast_edit` | `ast_edit/1` | no | pure transform — returns rewritten source, never writes |
| `checkpoint` | `checkpoint/1` | **yes** | one tool, `action` ∈ capture/status/list/rewind |
| `substrate_solana_anchor_construct` | `anchor_construct/1` | no | canonical payload + SHA-256 |
| `substrate_solana_anchor_verify` | `anchor_verify/1` | no | constant-time digest compare |
| `mob_artifact_size_delta` | `mob_artifact_delta/1` | no | |
| `mob_lint_baseline_diff` | `mob_lint_diff/1` | no | result adds `removed_ids` |
| `mob_entitlements_diff` | `mob_entitlements_diff/1` | no | |
| `mob_review_risk_check` | `mob_risk_check/1` | no | |

Design decisions: checkpoint/rewind is ONE tool (`checkpoint`) rather than two; the Python checkpoint `goal` arg is not carried (the NIF manifest has no goal field); policy content rule capped at 4 MiB reads (documented narrowing, in the moduledoc since the first commit); git reads via `CosmoHost.Connections.Exec.cmd("git", argv, 30, cd: repo_root())` with `--no-textconv --no-ext-diff`, refs charset-validated (no `..`, no leading `-`).

## Tests

- `cosmo_host/test/bounded_compute_test.exs`: **45 tests, all passing** (grew 40 → 42 → 45 across the review fix-up rounds).
- Roster suites (`kept_tools`, `bounded_surface`, `desk_core`, `state_writes` + bounded): **100/100** on the final head.
- Rust: `cargo test --lib` **11/11**; `cargo clippy --all-targets -- -D warnings` clean; `mix format --check-formatted` clean; `mix compile --warnings-as-errors` clean.
- Full `mix test` on Texas: 1199/1201 with 2 documented Texas-load flakes (XML-budget timeout — passes standalone; Continuum FlowTest — 6/6 standalone). CI is the arbiter for final heads (below).

## Behavioural checks (SCOPE §2 Wave 3) — 23/23 passed

Live through the served surface (`MIX_ENV=dev mix run`), script + logs at `/data/administrator/scratch/w3-checks/behavioural_check.exs`, `behavioural4.log` (pre-fix-up head), `behavioural6.log` (final head): the four SCOPE checks plus the review-driven additions (F-1 rewind-added-files, F-9 unicode anchor canonical hash, F-26 deleted-file status).

## CI (PR #349)

- **host: SUCCESS** on the final head `1404fe5d` — format, compile `--warnings-as-errors`, full mix test, dialyzer, sobelow, clippy `-D warnings`. Two failed attempts on the way, both evidenced flakes outside this lane: head `9ddfbb4f`'s first run cascaded 323 app-boot failures (PubSub registry missing; zero BoundedCompute failures; rerun green); head `1404fe5d`'s first run failed exactly one test — `test/agent/jobs_test.exs` "a job killed right after it starts never stays running" (1370/1371, the same timing flake recorded on W2's first head; rerun green).
- **Build and test with Bazel: SUCCESS** on every head.
- Mergeable: MERGEABLE at merge time.

## Review continuum (standing rule 2026-12-29 06:29/06:31)

Reviewer (living comment `8174474062`): round 1 **3/5** (F-1..F-14) → rounds 2–3 (F-15..F-34) → rounds 4–5 (F-35..F-53) → final pass (F-54..F-62), **final recorded score 3/5, driver 0/5** (posted on the PR, comment `8176546993`). The score was recorded as achieved and never gated; merge proceeded on all-green CI. Four fix-up commits by this seat as originating session: `b6edda7e` (round 1), `770a76c1` (rounds 2–3), `9ddfbb4f` (rounds 4–5), `1404fe5d` (final pass). Disposition comments: `8174940600` (round 1), `8175312198` (rounds 2–3), `8175615501` (rounds 4–5), `8176121838` (final pass).

Substance of the fix-ups: restore integrity (blob hash+size verification, symlink refusal, three-pass verify→preflight→write, misshapen-target refusal), rewind added-file handling, canonical anchor escaping for non-ASCII (Python `ensure_ascii` parity, pinned hashes), single-statement pattern discipline, match-work budget (F-33) and depth bound 512 (F-58), exact core truncation flag with probe (F-40), 32 MiB match-text materialization cap (F-59), capture integrity (stat-before-read, verified blob reuse, deleted-root tolerance), special-file/non-UTF-8 refusal in snapshot expansion (F-41), host-enforcement module basenames in the policy (F-31/F-32), confined repo reads (F-6), git textconv/ext-diff disabled (F-34).

The ledger's open count (41 at the final pass) is dominated by the known **review-ledger carry-over defect** (MEMORY.md; ULTRATHINK-57/#629 territory): each pass re-lists pre-fix defects verbatim under new ids (F-15=F-1, F-16=F-14, F-54=F-49=F-30, F-60=F-35, …) and the final pass still describes F-10's restore as it was before `b6edda7e`. Every defect that was real when raised was fixed or dispositioned with reasons on the PR.

## Leverage pass (custom.cosmo helper, receipts verbatim)

- `qua_secret_scan` → **ok: true**, findings `[]`.
- `qua_supply_chain_check` → verdict **ok**, unpinned `[]`, cargo_lock/mix_lock true.
- `qua_gates_run` → **ok: false** — legs: `cargo_test` (cosmo_native) exit 0 (11 passed), `cargo_test_kernel` exit 0, `cargo_test_trading` exit 0, **`cargo_test_executor` exit 101, 9 failures** (pre-existing executor-crate family, untouched by W3, failing before it), **`mix_test` exit 124** (timeout; 1 failure = the XML-budget test under load, with this lane's full suite running concurrently). These legs run against the production/shared checkout; the verdicts are reported as returned, not claimed as W3 passes or defects.

## Tree state left

Branch `feat/reported-w3-nif-compute` checked out, clean except the pre-existing untracked runtime dirs `.gsd/` and `.swarm/` (not part of this lane). PR #349 merged; branch not deleted (parent's call).

## Deviations

- `qua_gates_run` could not be made green from this lane: its failing legs are pre-existing estate conditions on the shared checkout (see above). Reported, not routed around.
- Full-suite local `mix test` carries the 2 Texas-load flakes named above; final-head truth is the CI run.
