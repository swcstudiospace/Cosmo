# Wave 1 Record — ELIXIR Desk Core (Cosmo tool re-port BUILD)

**Outcome: 18 / 18 tools landed, registered/served, and behaviourally checked. PR merged to main.**

- Repo: `swcstudiospace/Cosmo` (Texas `/home/administrator/src/repos/Cosmo`)
- Branch: `feat/reported-w1-desk-core` (from `origin/main`, no worktrees)
- PR: [#332](https://github.com/swcstudiospace/Cosmo/pull/332)
- Merge commit: `07fc846586b4f4ace6b1e516a94eaac6bb6fc025` (merged 2026-12-28T22:33:45Z)
- Realm pre-flight: PASS on file (receipt `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-28-provision.json`, 2026-12-29 07:32 AEDT) — not re-run, per brief.

## The 18 tools

Every tool is implemented in **`cosmo_host/lib/cosmo_host/desk_core.ex`** (new module `CosmoHost.DeskCore`) and registered in the served roster in **`cosmo_host/lib/cosmo_host/kept_tools.ex`** (roster 17 → 35; desk tools dispatched through a guarded `dispatch/2` clause to `CosmoHost.DeskCore`).

| Tool | Family | Approval-required |
|---|---|---|
| lead_docs_search | lead | no (sensitive read) |
| lead_ownership_resolve | lead | no |
| lead_event_emit | lead | **yes** |
| lead_render_prompt | lead | no (sensitive read) |
| lead_intake_next | lead | **yes** |
| lead_intake_ack | lead | **yes** |
| lead_graph_register | lead | **yes** |
| lead_graph_state | lead | **yes** |
| lead_bus_start | lead | **yes** |
| lead_bus_wait | lead | no |
| sys_index_query | sys | no (sensitive read) |
| sys_events_query | sys | no (sensitive read) |
| sys_cache | sys | **yes** |
| sys_contract_propose | sys | **yes** |
| sys_design_artifact_get | sys | no (sensitive read) |
| qua_receipt_approve | qua | **yes** |
| qua_contract_ack | qua | **yes** |
| qua_contract_ack_status | qua | no |

Tests: `cosmo_host/test/desk_core_test.exs`; roster/shape updates in `cosmo_host/test/kept_tools_test.exs`, `cosmo_host/test/bounded_surface_test.exs`, `cosmo_host/test/structured_output_test.exs`.

Desk state is file-backed JSON under the desk root (`Application.get_env(:cosmo_host, :desk_root)` or `<app_root>/desk_state`): `intake.json`, `graphs.json`, `bus.json`, `cache.json`, `acks.json`, `proposals.json`, `events.ndjson`. Mutations run under `:global.trans` with reload-mutate-atomic-replace. Desk bot id: `omega-host`.

## CI (PR #332, final head `56642e77`)

- **Build and test with Bazel: pass** (38 s)
- **host: pass** (5 m 28 s) — format, compile `--warnings-as-errors`, full mix test, dialyzer, sobelow all green on the final head.
- **Ultrathink Muse Review: ran on every head; score recorded, never gating** (programme rule). Scores by head: 2/5 (round 1, 16 findings) → 2/5 → **3/5** on the last reviewed head (`700f9a46`), driver score 0/5. The review check itself stays red because its driver-score gate is on; per Ove's standing rulings (2026-12-29 06:29 + 06:31 AEDT) the score is a signal, not a gate — done = all-green CI with the review leg run and findings honestly dispositioned. The living verdict's ledger totals (49 addressed / 70 outstanding at last read) are inflated by the known review-ledger carry-over defect (findings re-listed verbatim under new numbers each round, never re-verified — the ULTRATHINK-57/#629 structural defect recorded in MEMORY.md): the same `:global.trans` claim appears as F-1/F-17/F-34/F-47 and the same approval claim as F-2/F-18/F-29/F-35/F-42/F-48/F-59.

### Review dispositions

- **Fixed with tests (rounds 1–3):** change_id path traversal (plain-id gate); git ref option injection (strict ref shape); UTF-8-unsafe byte slicing (grapheme/line snippets); cache credential scan over JSON-encoded structured values; receipt path pinned under repo root, later strengthened to canonical symlink-resolved confinement; ack status follows each consumer's latest record; corrupt non-final event lines raise (never silently dropped) and the event tools surface that as a structured error; `lead_render_prompt` + `sys_design_artifact_get` moved to sensitive reads; LIMIT pushdown when SQL has none, hardened against trailing `;` and trailing line comments; corrupt desk stores raise instead of silently resetting to default (the Python intake store's rule); read-only SQL guard refuses write verbs anywhere (data-modifying CTE path closed); `sys_contract_propose` validates change_id / migration_note type and secret-scans summary, migration_note, consumers; bus goal and cache key secret-scanned; `qua_contract_ack` accepts a `consumer` argument; fallback ledger receipt id derives from a hash of the full receipt path; dialyzer `pattern_match_cov` fallbacks restructured, and the remaining line-1 `pattern_match` warning ignored via the repo's own `.dialyzer_ignore.exs` convention (same class as the pre-existing `event_currents/checkpoint.ex` entry); `mix format` compliance.
- **Evidenced stale:** the `:global.trans` serialisation claim (F-1 and its duplicates). `:global.trans` keys the lock on the resource id; `self()` is the requester id — the same pattern `Dispatch.originate` uses in production. A new test drives 20 concurrent intake submissions through `Task.async_stream`: no orders lost, counts `%{"open" => 20}`.
- **By design (documented, not code-changed):** the approval self-assert family and the forgeable-quorum family restate the Python originals' own operator-mediated contract (approval/ack recording by the operator). The served surface is operator-token-gated and the approval-required tools sit outside scoped principals' default read grants. See Deviations.

## Host test results (Texas)

- `desk_core_test.exs`: **23 tests, 0 failures** (final; grew 14 → 19 → 23 across review rounds). Logs: `/tmp/w1-test5.log` … `/tmp/w1-test7.log` on Texas (earlier rounds), final desk run in the CI host job.
- `kept_tools_test.exs` + `bounded_surface_test.exs` + `kept_tools_followups_test.exs`: **25 tests, 0 failures** (`/tmp/w1-test3.log` on Texas).
- `structured_output_test.exs` (args extended to all 35 tools): **69 tests, 0 failures** (`/tmp/w1-test4.log` on Texas).
- Post-merge full host suite via `qua_gates_run` (below): **mix_test exit 0 — "1267 passed, 2 excluded"**.

## Behavioural checks (proof standard)

1. **Intake claim/ack** — unit tests plus a live Texas dev run (`MIX_ENV=dev mix run`, log `/tmp/w1-live.log` on Texas): seeded order `in-9d4a9ac269a0` claimed by `lead_intake_next` → status `in_progress`, `by: "omega-host"`; `lead_intake_ack` merged status/graph_id; unknown id → `not_found`; bad status refused.
2. **Illegal graph transition refused** — tests cover complete-on-open → `illegal_transition`, claim-on-claimed, claim-on-completed, missing lease → `lease_id is required`, wrong lease → `lease_mismatch`; release/complete with the correct lease succeed.
3. **Receipt loop closed LIVE** — `qua_receipt_approve` on the Texas dev host returned `ledger: "seeded"`, `receipt_ref: "ledger://receipts/w1-live-13698"`, and the kept `lead_receipt_check` on that ref returned **`valid: true`** against the real Databend ledger (row: tool `qua_receipt_approve`, outcome `approved`, detail names `approved_by=omega-host`). In unit tests the ledger is disabled, so tests assert `ledger: "ledger_disabled"` plus the stamped file fields — never faked.
4. **Approval refusals** — proven for all 10 approval-required tools in one test, including "nothing changed" assertions (no events written, no cache entry, no ack recorded). Refusal shape: `approval_required: <tool> requires approval — re-run with "approved" => true once the operator has approved; nothing was done`.

## Leverage pass (connector helper, production host) — verdicts verbatim

Run twice: pre-merge against the branch state and post-merge against the production host. Verbatim results:

**qua_secret_scan** (both runs identical):

```json
{"findings": [], "ok": true, "scanned_roots": ["lib", "native/cosmo_native/src", "native/cosmo_kernel/src", "native/trading_core/src", "native/cosmo_executor/src", "scripts"], "tool": "qua_secret_scan"}
```

**qua_supply_chain_check** (both runs identical):

```json
{"cargo_lock": true, "mix_lock": true, "tool": "qua_supply_chain_check", "unpinned": [], "verdict": "ok"}
```

**qua_gates_run — pre-merge run:** `ok: false`. All 4 cargo legs exit 0. `mix_test` exit 2, **1153/1155 passed, 2 failures**, both evidenced outside this wave's diff: (1) `test/agent/session_verify_test.exs:92` — another lane's uncommitted working-tree change; (2) `test/structured_output_test.exs:1182` — passed standalone on this branch (69/69) and in PR CI on a clean checkout; the gates run executes in the shared Texas working tree (this branch + other lanes' uncommitted changes + concurrent test runs). The brief's predicted pre-existing cosmo_executor Rust failure did **not** recur in this run (executor leg exit 0).

**qua_gates_run — post-merge run (2026-12-29 09:3x AEDT, log `/tmp/w1-gates-postmerge.log` on this machine):** `ok: false`, caused solely by the pre-existing executor leg:

- `cargo_test`: exit 0, 0 failures
- `cargo_test_kernel`: exit 0, 0 failures
- `cargo_test_trading`: exit 0, 0 failures
- `mix_test`: **exit 0 — "1267 passed, 2 excluded"** (full host suite on the production checkout, including the 23 desk tests; both pre-merge mix failures gone)
- `cargo_test_executor`: **exit 101, 10 failures, "61 passed; 10 failed"** — all in `native/cosmo_executor` Rust tests (`src/tests/mod.rs`, `src/tests/protocol.rs`, `src/tests/units.rs`): `a_search_passes_only_so_many_entries`, `a_child_whose_name_holds_spaces_and_brackets_is_killed`, `a_job_is_its_owners_alone`, `a_request_past_those_that_are_held_is_refused_as_busy`, `a_wait_ends_when_an_answer_is_full`, `an_id_is_free_once_its_answer_is_seen`, `killing_a_wait_leaves_the_job_and_a_host_that_goes_takes_it`, `requests_past_those_that_run_wait_their_turn`, `a_very_deep_nest_is_wiped`, `a_walk_that_races_a_link_stays_in_the_tree`. This is exactly the pre-existing production-checkout failure the brief named; this wave's diff touches no Rust and no executor code.

## Deviations from the brief / Python contract (each with reason)

1. **Approval set is 10 tools, not the brief's 8.** The Python catalog additionally marks `lead_event_emit` and `qua_contract_ack` approval-required; the catalog is the behaviour contract, so both are gated. Exposed as `KeptTools.approval_required_tools/0`.
2. **`sys_index_query` runs over the continuum Ledger (Databend), not Python's Timescale index.** The host's read seam is the ledger; SQL is read-only-validated (first-keyword + single-statement + write-verb refusal) before it reaches `Ledger.query`.
3. **`lead_bus_start`/`lead_bus_wait` use a desk-local job registry** (`backend: "desk-registry"`). `Dispatch.originate` requires ledger + roster seat + idempotency semantics that don't fit the bus contract, and Python's bus was itself an unconfigured injected seam. `lead_bus_wait` is capped at 30 s (Python default 180 s) per host deadline discipline; the cap is stated in the result.
4. **`lead_docs_search` searches the configured docs root / repo `docs/` / `priv/skills`.** Python's search index was unconfigured in the original.
5. **Credential-shaped content is refused, not redacted** (event payloads, cache values, notes, bus goal, cache key, proposal text). The host has no redactor on this surface; Python redacted. Refusal is the conservative equivalent and is stated in each error.
6. **`qua_receipt_approve` validation uses the host receipt shape** (non-empty bot/tool/outcome — the fields the kept `lead_receipt_check` requires) instead of Python's executions-log validation, and it seeds a ledger receipt when the ledger is enabled so the kept read validates the approval.
7. **`qua_contract_ack` gained an optional `consumer` argument** (review F-54): without it, a proposal naming any consumer other than the desk bot could never reach complete. Default remains the desk bot, matching Python.

## Lane discipline & environment notes

- Only this lane's files were ever staged, by explicit path: `cosmo_host/lib/cosmo_host/desk_core.ex`, `cosmo_host/lib/cosmo_host/kept_tools.ex`, `cosmo_host/.dialyzer_ignore.exs`, and the four test files above. Other lanes' uncommitted work in the shared tree (agent provider/session-verify files, `.planning/*`, workflow edits, untracked `.gsd/`, `.swarm/`, `.wt/`, `omega_host/`) was never touched.
- Late in the session the shared Texas `_build` tree corrupted under extreme load (load average ~179; dep beams for bandit/plug/hpax failing across lanes), making local full-suite runs unreliable; CI on clean checkouts was used as the arbiter for the final heads, and the post-merge gates run's `mix_test` leg (1267 passed, exit 0) confirms the merged state on the production host.
