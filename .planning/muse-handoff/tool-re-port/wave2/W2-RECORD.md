# Wave 2 Record — ELIXIR Session/State Writes (Cosmo tool re-port BUILD)

**Outcome: 9 / 9 tools landed, registered/served, and behaviourally checked. PR merged to main.**

- Repo: `swcstudiospace/Cosmo` (Texas `/home/administrator/src/repos/Cosmo`)
- Branch: `feat/reported-w2-state-writes` (from `origin/main` at Wave 1's merge, no worktrees)
- PR: [#337](https://github.com/swcstudiospace/Cosmo/pull/337)
- Merge commit: `4b1fe7ac75264b12ccc6fc0493294037b1d732b4`
- Realm pre-flight: PASS on file (receipt `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-28-provision.json`) — not re-run, per brief.
- Lane discipline: only this lane's files were ever staged, by explicit path. The other lanes' uncommitted work in the shared tree was never touched; in particular `cosmo_host/lib/cosmo_host/agent/scheduler.ex` carries another lane's uncommitted telemetry change (10 insertions) — this wave calls the Scheduler, it does not modify it. `cosmo_host/deploy/release.sh` untouched.

## The 9 tools

Every tool is implemented in **`cosmo_host/lib/cosmo_host/state_writes.ex`** (new module `CosmoHost.StateWrites`) and registered in the served roster in **`cosmo_host/lib/cosmo_host/kept_tools.ex`** (roster 35 → 44; state writes dispatched through a guarded `dispatch/2` clause to `CosmoHost.StateWrites`, same pattern as Wave 1). Two connection modules were extended: `connections/substrate.ex` (authenticated `call_tool/2`) and `connections/ultrathink.ex` (gateway `cli/1`).

| Tool | Family | Approval-required | Backed by |
|---|---|---|---|
| cron_job_create | cron | **yes** | `Agent.Scheduler.add/4` over the existing `Scheduler.Store` |
| cron_job_remove | cron | **yes** | `Scheduler.remove/1`, scoped to `cron:`-tagged schedules (F-2) |
| ult_track_complete | ult | **yes** | gateway CLI `ultrathink-mcp track complete` via `Connections.Ultrathink.cli/1` |
| ult_session_mark | ult | **yes** | gateway CLI `ultrathink-mcp session mark` via `Connections.Ultrathink.cli/1` |
| substrate_graph_claim | substrate | **yes** | `Connections.Substrate.call_tool("graph_claim", …)` (authenticated) |
| substrate_graph_release | substrate | **yes** | `call_tool("graph_release", …)` |
| substrate_graph_complete | substrate | **yes** | `call_tool("graph_complete", …)` |
| substrate_graph_heartbeat | substrate | no | `call_tool("graph_heartbeat", …)` |
| infra_db_health | infra | no (sensitive read) | `Continuum.Ledger` query + counts (Databend), `Continuum.Flow.connected?/0` + stream count (JetStream) |

Tests: `cosmo_host/test/state_writes_test.exs` (14 tests); roster/shape updates in `cosmo_host/test/kept_tools_test.exs`, `cosmo_host/test/bounded_surface_test.exs`, `cosmo_host/test/structured_output_test.exs`, `cosmo_host/test/desk_core_test.exs`.

### How the two connections behave in their write direction (verified, not assumed)

- **Substrate:** the host's connection was a proven anonymous *read* surface (`planning_status` only). The write direction works: `call_tool/2` presents the surface token exactly as the `custom.substrate` connector helper does — read from `/etc/substrate/substrate.env` inside the shell pipeline (`sudo -n grep`), first element of the comma rotation pair, piped into curl's stdin as the `Authorization: Bearer` header (`-H @-`); the token never enters the BEAM process and is never a process argument. Token variable is `:substrate_token_var` config, default `SUBSTRATE_TOKEN_MUSE` — the surface this estate's Muse sessions claim under (the served tools are invoked by Muse sessions; each claim also carries the caller's own `session_id`, which the server records as the holder). The URL is pinned to the canonical loopback endpoint before any token is presented (the Ultrathink connection's exact-match discipline). Live lease semantics verified end-to-end — see behavioural check (ii).
- **Ultrathink:** the write verbs **do not exist on the MCP surface** — the connector serves only the 9 planning-loop tools and its doc records tracking controls as not part of it. The Python originals exec'd the gateway's own CLI (`bin/ultrathink-mcp track complete` / `session mark`), so `Connections.Ultrathink.cli/1` does the same against the served release (`/opt/ultrathink/current/bin/ultrathink-mcp`, `:ultrathink_cli` config). The gateway state dir is owned by the gateway user (mode 700), so the CLI runs as that user via `sudo -n -u ultrathink` (never root — review F-1) with `HOME=/var/lib/ultrathink/home` (the service's own home, so the CLI resolves the service's config); argv rides as positional parameters of a fixed `exec "$@"` script, stderr merged (the CLI reports its gate outcomes there).

## CI (PR #337)

- **Build and test with Bazel: pass** on every head.
- **host: pass on the final head `820e2653`** (5 m 21 s) — format, compile `--warnings-as-errors`, full mix test, dialyzer, sobelow green. First head `7c957a63`: host failed on exactly one test outside this wave's diff — `test/agent/jobs_test.exs:226` ("a job killed right after it starts never stays running", a timing assertion returning `:running` inside its 5 s wait; 1175/1176 passed). A `--failed` re-run and both later heads passed the full job, so the failure is recorded as a CI-runner timing flake, evidenced by the log, not by assertion.
- **Ultrathink Muse Review: ran on every head; score recorded, never gating** (programme rule). Scores: round 1 on `7c957a63` **2/5** (driver 1/5; 7 findings) → round on `06e2fd39` **3/5** (driver 0/5) → final head `820e2653` **3/5** (driver 0/5). The living verdict's outstanding totals (19, then 29) are inflated by the known review-ledger carry-over defect (findings re-listed verbatim under new numbers each round, never re-verified — the ULTRATHINK-57/#629 structural defect recorded in MEMORY.md): round 2 still lists F-1/F-2/F-3 as outstanding in their original wording ("runs via `sudo -n env HOME=…` with no `-u`") after both were fixed and re-proven.

### Review dispositions

- **Fixed with tests:** F-1 (major — CLI ran as root via sudo → now `sudo -n -u ultrathink`, files stay gateway-owned; re-proven live, see check (iii)); F-2 (major — `cron_job_remove` could delete any schedule in the shared store → removal scoped to `cron:`-tagged schedules, internal schedules refused with a pointer to the operator schedule surface; new test removes-refusal over a goals-tagged schedule); F-3 (minor — `due_at` reported for recurring jobs that never honour it → the combination is refused with a structured error; new test); F-4 (minor — desk_core_test's approval assertion had been weakened to a subset → the full 17-tool set is pinned exactly again); F-7 partial (minor — ult `state` path shape-pinned: `.json`, no leading dash, no control characters; new tests); F-8 (minor — `:ultrathink_user` config shape-pinned to a plain account-name regex before it reaches sudo).
- **By design (documented, not code-changed):** F-5/F-6 and the remainder of F-7 restate the approval self-assert / shared-surface family — the Python originals' own operator-mediated contract (approval/ack recording by the operator), on an operator-token-gated served surface whose approval-required tools sit outside scoped principals' default read grants; the substrate surface token authenticates the *surface* by the server's own design, and `session_id` holder identity is the server's schema. F-9 (substrate URL pin discarding a configured non-canonical URL) is the Ultrathink connection's established exact-match discipline: a surface token is only ever sent to the canonical loopback endpoint. F-10 (nit, shell line-selection) is the Ultrathink helper's verbatim pattern and is evidenced working by the live round trip. F-11: `isError` deliberately wins over `structuredContent` in `parse_call/2`. F-12 (major as labelled): `substrate_graph_heartbeat` is not approval-required because the catalogue marks it not required — the catalogue is the behaviour contract. F-13: `due_at`/interval numeric handling follows the Python shapes (floats accepted, ms rounded by the scheduler spec).

## Host test results (Texas)

- `state_writes_test.exs`: **14 tests, 0 failures** (final; includes the cron round trip over the real scheduler, the internal-schedule removal refusal, the due_at+interval refusal, the fixture-CLI ult verbs, substrate validation + `parse_call` fixtures, and the db-health shape).
- Combined affected suites, final run: `state_writes + desk_core + kept_tools + bounded_surface`: **55 tests, 0 failures**; `state_writes + connections`: **52 tests, 0 failures**.
- Full structured-output suite on Texas: 68/69 — the one failure was `structured_output_test.exs:1210` ("XML budget charges escaped bytes…") hitting the 60 s ExUnit timeout under load average ~213; **the same test passes standalone (39 s)** and the suite passed in PR CI on a clean checkout. Recorded as environmental, per the brief's CI-as-arbiter rule.

## Behavioural checks (proof standard) — live, Texas dev host (`MIX_ENV=dev mix run`)

Logs: `/tmp/w2-check.log`, `/tmp/w2-check2.log`, `/tmp/w2-check3c.log` on Texas.

1. **Cron round trip — PASS.** `cron_job_create` (approved, kind `session_heartbeat`, interval 3600) returned `{"created": "sch-45d99dc816724984", "kind": "session_heartbeat", "state": "active", "next_at": "2026-12-28T23:56:44.981Z", …}`; `cron_jobs_list` then contained `agent-schedule sch-45d99dc816724984` (`true`); `cron_job_remove` returned `{"removed": "sch-45d99dc816724984", "kind": "session_heartbeat"}`; the list afterwards did not contain it (`false`). Also covered in the unit suite against the real scheduler.
2. **Substrate graph lease round trip — PASS, against the real Substrate connection** (scratch graph `w2-probe2-7192`, registered via the connection as fixture setup). Claim returned a lease: `"lease_id": "lse_8346e40a095f4b629b55c9e66a55ab7e"`, holder `{session_id: "w2-probe-session", surface: "muse"}`, state `held`. Heartbeat extended it (`"ok": true`, expiry moved to the server-default 900 s TTL). Release returned `"action": "released", "released": true` with lease state `free`; a heartbeat after release answered `"ok": false, "reason": "unheld"`. Complete on the second node returned `"completed": true` and dropped the claim; `graph_get` afterwards shows node n2 `"state": "completed"` with all lease fields nil, n1 unclaimed. The write direction of the connection is therefore proven, not just the read direction.
3. **Ultrathink marks — mark lands; the kept reads do not surface the mark fields (finding).** On a scratch copy of a real session record (created as the gateway user, removed afterwards): `ult_session_mark` (approved, `kicked-off`) succeeded and the record's `"kickedOff"` flipped `false → true` on disk, with the file's ownership unchanged (`ultrathink`) after the F-1 fix. `ult_track_complete` on the same record returned the gateway CLI's own gate answer verbatim: `ultrathink-mcp: tracking not configured: set linear.team and/or notion.dataSourceUrl in /var/lib/ultrathink/home/.config/ultrathink/config.json (or run: ultrathink-mcp notion init --parent <page>)` — exit 0, surfaced unaltered (the Linear/Notion trackers are retired under Pure Plane, so "not configured" is the estate's true state). **Visibility caveat, verbatim from the live reads:** `ult_status` for a session returns only `{"pending", "pendingCount", "service_reachable", "sessionId", "status"}` and `ult_sessions_list` only status counts — neither kept read surfaces `kickedOff`/`synced`, so the brief's "marks visible through the kept reads" check cannot pass against the reads' current payloads. The mark is written to the same session record the gateway serves; surfacing the fields would require a change to the gateway server's status payload or to the kept reads' shape, both outside this wave's lane. Recorded as a finding, not a pass. (A first attempt at this check also produced a useful negative: a scratch copy created root-owned mode-600 was refused by the CLI running as the gateway user — the F-1 fix working as intended.)
4. **infra_db_health — PASS, consistent with a direct check.** The tool returned `{"summary": {"databend": "ok", "jetstream": "ok"}, "checks": {"databend": {"ok": true, "counts": {"continuum_graphs": 122, "continuum_receipts": 3223, "continuum_snapshots": 359, "continuum_transitions": 1147}}, "jetstream": {"ok": true, "connected": true, "stream": "CONTINUUM_MACHINES", "continuum_events": 0}}}`. The kept `durable_status` read immediately after reported the same counts (receipts 3224 — one receipt written between the two calls, by the calls' own telemetry), and the Databend counts are the ledger's own `SELECT count()` results over the same tables `durable_status` reads.

## Leverage pass (connector helper, production host) — verdicts verbatim

Run against the production host / shared Texas working tree (this branch checked out plus other lanes' uncommitted work — the gates legs execute in that tree, as Wave 1's record also notes). First `qua_gates_run` attempt failed in transport (`estate SSH transport failed`, no verdict); the retry below is the verdict of record.

**qua_secret_scan:**

```json
{"findings": [], "ok": true, "scanned_roots": ["lib", "native/cosmo_native/src", "native/cosmo_kernel/src", "native/trading_core/src", "native/cosmo_executor/src", "scripts"], "tool": "qua_secret_scan"}
```

**qua_supply_chain_check:**

```json
{"cargo_lock": true, "mix_lock": true, "tool": "qua_supply_chain_check", "unpinned": [], "verdict": "ok"}
```

**qua_gates_run:** `ok: false`, legs:

- `cargo_test`: exit 0, 0 failures
- `cargo_test_kernel`: exit 0, 0 failures
- `cargo_test_trading`: exit 0, 0 failures
- `mix_test`: exit 2, **1301/1302 passed, 2 excluded** — the single failure is `test/structured_output_test.exs:1210` (the F-5/F-6 XML-budget test), the same load-timeout failure recorded above; it passes standalone (39 s) and in PR CI. Not in this wave's diff.
- `cargo_test_executor`: **exit 101, 5 failures** in `native/cosmo_executor` Rust tests (`a_command_runs_in_the_tree_with_an_environment_of_its_own`, `a_wait_ends_when_an_answer_is_full`, `held_frames_are_bounded_in_bytes`, `a_very_deep_nest_is_wiped`, `a_walk_opens_what_openat2_opens`) — the pre-existing production-checkout failure family the brief named (Wave 1's record: 10 failures on the same leg; the count varies run to run and another lane has uncommitted executor changes in this tree). This wave's diff touches no Rust and no executor code.

## Deviations from the brief / Python contract (each with reason)

1. **`desk_lead_pass` cron kind is refused, not mapped.** The Python kinds were `prompt` / `desk_lead_pass` / `session_heartbeat`; the desk-pass driver was Python desk code with no counterpart in `Agent.Scheduler`. The kind is named in the supported list and refused with a structured error saying it has no driver in this host's scheduler — never silently re-interpreted as another kind.
2. **`prompt` cron jobs name a session.** Python prompt jobs were fired by a model-driven tick with no session; this host's scheduler only delivers prompts into a named, existing session (`Scheduler.add/4` refuses an unknown one). `cron_job_create` therefore requires `session` for both surviving kinds, and the error says why.
3. **The ult writes ride the gateway CLI, not the MCP connection.** The brief pointed at "the host's existing Ultrathink connection (the module behind ult_status/…)"; that module's MCP surface provably has no track/mark tool (connector doc: only the 9 planning-loop tools). The writes were added to that same module as `cli/1`, exec'ing the gateway's own CLI exactly as the Python tools did — the connection grew the transport the writes actually exist on.
4. **Substrate claims ride the `muse` surface token.** No host-specific surface token exists in `/etc/substrate/substrate.env` (surfaces enumerated in the wave's working notes); the estate's Muse sessions claim under `SUBSTRATE_TOKEN_MUSE`, the served tools are invoked by Muse sessions, and the server records the caller's `session_id` as holder alongside the surface. The token variable is config (`:substrate_token_var`) so a future host surface token is a config change, not a code change.
5. **`cron_job_remove` is scoped to cron-created schedules** (review F-2, above) — narrower than the Python tool, whose store held only cron jobs; this host's store is shared with the engine.
6. **`due_at` + `interval_seconds` together are refused** (review F-3, above) — the Python store honoured `due_at` as a recurring job's first fire; `{:every, ms}` has no such spec.

## Environment / incident notes

- Texas load was extreme throughout (load average ~179–213; the full structured-output suite took 302 s locally vs seconds-scale in CI). CI on clean checkouts was used as the arbiter for final heads, per the brief.
- Mid-session, this machine's `/tmp` was cleaned and a file transfer truncated `state_writes.ex` and `connections/ultrathink.ex` on Texas to zero bytes. Both were restored byte-for-byte from this branch's commit (`git checkout HEAD -- …`) before the review fixes were applied; no committed work was lost, and the incident is recorded here rather than silently absorbed.
