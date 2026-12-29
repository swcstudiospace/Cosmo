# Cosmo Lost-Tool Triage — W2 (TRIAGE), scoping only

- **Date / basis:** 2026-12-29. Read-only scoping; no code changed. Primary source: `INVENTORY.md` (W1) in this folder. Ground rules: `PROMPT.md`.
- **Spot-checks made (fact):** current host source on Texas (`~/src/repos/Cosmo`): `cosmo_host/lib/cosmo_host/agent/` contains `goals.ex`, `scheduler.ex` (+ `Scheduler.Store`), `curator.ex`, `compaction.ex`, `learning.ex`, `memory.ex`, `journal/`, `policy/`, `guards/`, and `provider.ex` whose default provider is `CosmoHost.Agent.Provider.Muse`. `native.ex` is a Rustler NIF surface over `native/cosmo_kernel` (+ `cosmo_native`, `cosmo_executor` crates); framed-JSON port machinery exists at `agent/core/port.ex` and `agent/guests/client.ex`. This confirms the phase-208 engine rebuilt the curator/goals/scheduler/memory/compaction/delegate *patterns* at engine level, even where the old roster *tool surface* is gone.
- **Labels:** **fact** = read from a named source in W1 or the spot-checks above. **design claim** = asserted by a dossier/PythonPort, not re-verified. **unverified** = could not be established; carried as uncertainty, never resolved by assertion.
- **Classes:** (a) RESTORE — Elixir/Rust reimplementation in the host; (b) SUPERSEDED — named current equivalent covers it; (c) NOT-RESTORED candidate — conflicts with standing law/architecture, framed as an OWNER DECISION with consequences each way (not a verdict); (d) DEFER — low value or blocked; blocker named.
- **Vessel (owner directive 2026-12-29 07:04 AEDT):** every RESTORE item carries a vessel. **NIF** = Rust crate exposed via Rustler (the default; superlean law: bulk logic in Rust). **PORT** = framed-JSON port process (the Cosmo kernel-twin pattern) — used where NIF does not fit: blocking/long-running work, subprocesses, network I/O, crash isolation. **ELIXIR** = plain Elixir host module with no native component — used where the item is pure orchestration of existing host state (ledger, scheduler store, connections) and there is no bulk logic to put in Rust; this third vessel is a deviation from a strict NIF/PORT reading and is surfaced as Owner Decision OD-1 rather than applied silently.
- **Counting unit:** roster tools are counted individually (143 lost). Non-roster subsystems are counted as items in their own tables and in the non-roster tally, never merged into the 143.

---

## 1. Hermes Agent — roster (19 lost)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `patch_file` | SUPERSEDED | — | Agent-engine `workspace_edit` (`agent/tools/workspace.ex`, fact) covers diff application; the Python `edit_file` repair pipeline is its sibling. Caveat: `patch_file`'s strict byte-unchanged-on-mismatch contract is not identical to the repairing edit — a contract difference, not a capability gap. |
| `web_search` | RESTORE | PORT | No web access exists in the host today (fact). The tool is a network client over an injected transport — blocking external I/O, so a framed-JSON port, not a NIF. |
| `web_extract` | RESTORE | PORT | Same shape as `web_search`: fetch + extraction over the network; the fetch dominates, so PORT (extraction parsing may live inside the port's Rust binary). |
| `vision_analyze` | NOT-RESTORED candidate | — | Image analysis is a model call. A host-side vision tool needs a vision-model wire, which Provider-in-Reverse forbids the host to hold (standing law, PROMPT.md); the session provider (Muse) already sees images. Owner Decision OD-5. |
| `skill_manage` | DEFER | — | Skill **write** authority is the blocker: host skills are read-only data today (147 SKILL.json, fact), and a write path touches the Forge/Learning design. Rides on Owner Decision OD-6. |
| `skill_view` | SUPERSEDED | — | KeptTools `skill_read` (fact) reads skills as data — the same surface, host-native. |
| `browser_navigate` | DEFER | — | Blocked on two things: a browser-egress policy for the host (the Python build's egress layer alone was 1,771 LOC, fact) and overlap with the session provider's own browser surface. Revisit if host-autonomous browsing is ever required. |
| `browser_snapshot` | DEFER | — | Same blocker as `browser_navigate`; the pair stands or falls together. |
| `x_mentions`, `x_read_post`, `x_post`, `x_post_thread`, `x_upload_media` (5) | NOT-RESTORED candidate | — | Platform-adapter tools; see Named Question 3 (§6.3). User-facing platform presence is Wanda's role in the current design, not Cosmo's. Owner Decision OD-4. |
| `telegram_updates`, `telegram_send` (2) | NOT-RESTORED candidate | — | Same as the X family — Named Question 3 / OD-4. |
| `discord_read`, `discord_send` (2) | NOT-RESTORED candidate | — | Same as the X family — Named Question 3 / OD-4. |
| `cron_job_create` | RESTORE | ELIXIR | The engine half already exists: `Agent.Scheduler` + `Scheduler.Store` (fact, spot-check) and the read side `cron_jobs_list` is a KeptTool. Only the write surface is missing — pure orchestration over the existing store, no bulk logic for Rust. |
| `cron_job_remove` | RESTORE | ELIXIR | Same as `cron_job_create`: a store delete beside the existing scheduler. |

**Hermes roster tally: RESTORE 4 · SUPERSEDED 2 · NOT-RESTORED candidate 10 · DEFER 3.**

### 1.2 Hermes — non-roster subsystems

| Item | Class | Reason |
|---|---|---|
| Conversation loop | SUPERSEDED | The phase-208 agent engine *is* the host's turn loop (`agent/session.ex`, provider round-trips via `Provider.Muse`, fact). The Python loop's model-call step is exactly what Provider-in-Reverse moved to the session provider. |
| Cron/scheduler engine | SUPERSEDED | `Agent.Scheduler` + ledger-backed `Scheduler.Store` (fact, spot-check) rebuild the engine pattern; only the roster write tools are missing (RESTORE, §1). The APScheduler dependency does not return — OTP is the scheduler. |
| Memory system (manager/recall/retain, Hindsight + Mnemopi backends) | SUPERSEDED | Agent-engine `memory` tool + `Agent.Memory` (fact) cover the host-local surface; remote memory lives in Substrate, and Hindsight production is on Texas (fact, MEMORY.md). The Python backend stack itself is not rebuilt — the *function* is covered from two sides. Caveat: tenant-safe recall semantics of the Python manager are **unverified** against the Elixir memory module. |
| Background learning review fork | SUPERSEDED | `Agent.Learning` + the learning/forge continuums (fact) are the rebuilt pattern: post-turn lesson capture now flows through the host's learning surface, not a forked review process. |
| Idle Curator | SUPERSEDED (pattern) / DEFER (skill-library part) | `Agent.Curator` exists (fact): weekly, proposes retiring badly-measuring artefacts through the Forge retire gate, operator decides. That covers the maintenance pattern. The Hermes curator's *skill-library* write/curate half is DEFER, riding on OD-6 with `skill_manage`. |
| Approval gate + safety | SUPERSEDED | `agent/policy/` + `agent/guards/` (fact) plus the continuum LAND evidence guard cover the gate pattern host-natively. Caveat: the Python gate's decide-once/TTL contract is not claimed identical — functional coverage, not contract parity. |
| Session persistence/search backend | SUPERSEDED | Agent journal (`agent/journal/`, fact) + `session_search`/`history_search` tools cover transcript persistence and search; SQLite does not return (ledger/journal is the host store). |
| Durable journal/workflows | SUPERSEDED | Continuum ledger + agent journal (fact); the read surface `durable_status` already survives as a KeptTool. |
| Platform adapters (21 claimed, 12 named, 9 unenumerated) | NOT-RESTORED candidate | Named Question 3 / OD-4. The 9 unnamed adapters stay **unverified** — they are triaged as a class (platform ingress/delivery), not as items nobody has enumerated. |
| MCP server | SUPERSEDED | The host's tools are served to Muse today through the `custom.cosmo` connector helper (fact, connector doc) — the served-surface function exists; the Python stdio MCP server as a shape does not need restoring. |
| Hermes toolsets (28, design claim) | DEFER | A grouping structure, not a capability. Blocked on the tool-pack/toolset question (Named Question 1): if pack machinery is restored, toolsets are reconsidered with it. |

---

## 2. Omp / oh-my-pi — roster (3 lost)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `lsp_diagnostics` | RESTORE | PORT | Spawns a language-server subprocess speaking LSP over stdio — long-running, blocking, crash-prone third-party process: the textbook framed-JSON port case, never a NIF. (The desk `sys_lsp_diagnostics`, §5.2, is the same capability under a second name and is triaged as covered by this restore.) |
| `dap_stop` | RESTORE | PORT | Same shape: a spawned debug-adapter subprocess with session state. PORT for process semantics and isolation. Low frequency of use noted, but it fits the architecture cleanly and shares the LSP port's machinery. |
| `exec_job_poll` | SUPERSEDED | — | Agent-engine `job_start`/`job_wait`/`job_kill` (fact) cover the job lifecycle; a poll is a zero-timeout wait against the same job table. Caveat (from W1): equivalence is functional, not name/contract-identical. |

**Omp roster tally: RESTORE 2 · SUPERSEDED 1 · NOT-RESTORED candidate 0 · DEFER 0.**

### 2.2 Omp — non-roster `omp_tools.py` classes (never wired into the MCP host or roster — fact, module docstring)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| ast-grep search (`AstGrep`) | RESTORE | NIF | Named Question 4 (§6.4). Pure structural matching over syntax trees — bounded, CPU-only, and upstream's real implementation is a tree-sitter native binding: this is the single best NIF candidate in the whole inventory. |
| ast-grep rewrite (`AstEdit`) | RESTORE | NIF | Same crate as search: pattern + template over the same captures. |
| Checkpoint / rewind (`CheckpointManager`) | RESTORE | NIF | Named Question 4. Snapshots are content hashing + file-set diff/restore — the existing NIF surface already runs workspace file access on dirty IO schedulers (fact, `native.ex`). The protected-path refusal rules port as Elixir-side policy checks around the NIF core. |
| Exact-match edit engine (`EditEngine`) | SUPERSEDED | — | The served Python build itself didn't use it (`edit_file` ran on `tools/edit_pipeline.py`, fact), and the agent engine's `workspace_edit` covers exact + repairing edit today. |
| Context notes + `new_context` | SUPERSEDED | — | The durable-notebook-across-windows pattern is covered by the agent `memory` tool plus `Agent.Compaction`'s journalled summaries (fact). Caveat: per-branch notebook semantics are not identical — functional coverage only. |
| Managed skills (`ManageSkill`) | DEFER | — | Same blocker as Hermes `skill_manage`: skill-write authority (OD-6). |

### 2.3 Omp — harness / provider layer

| Item | Class | Reason |
|---|---|---|
| Harness / loop mechanics (compaction, steering, speculative execution, replay, run collector, thinking ladder) | SUPERSEDED | Phase-208 engine rebuilt the pattern set: `Agent.Compaction` (journalled summary compaction, fact), session steering and the continuum harness steer relay. Caveat: speculative execution and the thinking ladder have no individually verified Elixir counterpart — **unverified** at that granularity; the family is covered, two named sub-behaviours are not confirmed. |
| Context compression/compaction | SUPERSEDED | `Agent.Compaction` (fact, spot-check): threshold-triggered, journalled, provider-ceiling-aware. Direct equivalent. |
| Tool batch planning / tool search | DEFER | Blocker: **unverified** whether the phase-208 engine already performs parallel-safe batch segmentation. Needs an engine behaviour audit (W3 scope) before this can be called SUPERSEDED or RESTORE honestly. |
| **All provider wires** (~4,900 LOC, 8+ providers + registry + HTTP + egress destination) | NOT-RESTORED candidate | Named Question 5 (§6.5). Provider-in-Reverse is standing law: the host holds no model-provider wires; the host's configured provider is `Provider.Muse` (fact). Owner Decision OD-2. |
| Browser, full (Playwright + egress) | DEFER | Same blockers as `browser_navigate`/`browser_snapshot` (§1): egress policy + session-provider overlap. The 1,771-LOC egress layer is the real cost and the real risk; it is not restored casually. |
| Vision backend | NOT-RESTORED candidate | The transport behind `vision_analyze`; stands or falls with OD-5. |
| Omp engine / sandbox drivers (RPC driver, lanes, HITL, sandbox-Omp bridge, plan router) | SUPERSEDED | The estate reaches Omp and sandboxes through Muse-side connectors now: `custom.omp-bridge` (delegation queue), `custom.realm` (sandbox lifecycle + exec), `custom.core` (plan/work-order dispatch) — all fact from connector docs. Host-internal drivers for another agent's runtime are not the current shape. |
| Model policy (KDL parse + effects) | NOT-RESTORED candidate | A model policy presupposes the host choosing among provider models — meaningless under Provider-in-Reverse while OD-2 stands. Rides on OD-2. |

---

## 3. Evot (clean-room only — owner ruling 2026-12-18; no Evot code copying in any vessel, including Rust)

**Attribution honesty (fact, from W1):** 0 roster tools are attributable to Evot; no Evot-named module exists in the Python build; whether the W5 clean-room port (PR #149) re-implemented any item below under another name is **unverified**. Nothing in this section resolves that question by assertion — each item is triaged on function, with the uncertainty carried.

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `schedule` | SUPERSEDED | — | Function covered by `Agent.Scheduler` + KeptTool `cron_jobs_list` + the RESTOREd `cron_job_create`/`cron_job_remove` (§1). Attribution to Evot vs Hermes is **unverified** and does not change the fate. |
| `manage_task` | SUPERSEDED | — | Covered by agent-engine `plan_write`/`plan_read`, the `job_*` family, and Swarm workpools (fact). |
| `web_fetch` | RESTORE | PORT | The fetch function is lost under every name (Python `web_search`/`web_extract` also lost). One PORT-side web client serves all three names. Clean-room: the *pattern* (readable-content fetch) is reimplemented, no Evot code consulted as source text. |
| `invoke_subagent` / `manage_subagents` | SUPERSEDED | — | Agent-engine `delegate` and `superpose` are live (fact). The Evot surface as such is lost; the function is not. |
| Core toolset (`read`/`bash`/`edit`/`write`, grep/glob/BM25 `search`, `update_steps`, `search_transcript`) | SUPERSEDED | — | Agent-engine workspace/shell/plan/`session_search`/`history_search` tools (fact) cover the set item-for-item at function level. |
| Evot tool-set assembly (`build.rs` upstream) | DEFER | — | Blocked on the toolset/pack question (Named Question 1): the host has no toolset concept today; assembly only matters if packs/toolsets are restored. |
| Privacy masking (`MaskingProvider`) | DEFER | — | Clean-room pattern candidate only. Blocker: no defined provider boundary inside the host under Provider-in-Reverse at which masking would sit (the provider boundary is the Muse session). The Python build had redaction only (`credentials/redact.py`, fact) — masking may never have been ported; **unverified**. |
| ACP server | SUPERSEDED | — | The estate's ACP surface exists via the `custom.realm` connector (ACP admitted, fact from connector doc). A second ACP server inside Cosmo duplicates it. Port status in the Python build: **unverified**. |
| HostBridge / host tools | SUPERSEDED | — | The pattern — host-owned tools forwarded over one bridge — is realised today by KeptTools served through the `custom.cosmo` connector. The Python analogue (`host_tools.py`) is triaged with Prime §4.2. |
| Engine patterns (doom-loop detector, spill-to-disk, ToolPlan settlement, IdleClock, steering queues) | DEFER | — | Blocker: no per-pattern file mapping survives (fact, W1 record gap 5). Classifying any of these RESTORE or SUPERSEDED today would be assertion. Needs a source-level audit of PR #149 against the upstream patterns — clean-room — before triage can firm up. |

**Evot tally (non-roster items only; 0 roster tools): RESTORE 1 · SUPERSEDED 5 · NOT-RESTORED candidate 0 · DEFER 3** (counting the core toolset and the engine-pattern bundle as one item each, as inventoried).

**The rename question, triaged honestly:** W1 could not establish whether W5's clean-room port renamed Evot tools or never ported them. That question is itself DEFER-class work — it is a records/source audit (PR #149 diff vs the shelved tag), not a design question, and no classification above depends on its answer: every Evot item is triaged by function against the *current* host, so a renamed-then-lost item and a never-ported item land in the same class either way. What the answer *would* change is W3 effort estimates (a renamed port has a Python behaviour spec to work from; a never-ported item only has the upstream pattern, clean-room).

---

## 4. Prime Agent — roster (14 lost)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `execute_code` | NOT-RESTORED candidate | — | Prime's `ipython` analogue. Arbitrary Python execution inside the host conflicts with superlean law (no Python in the host proper, ever — PROMPT.md). The only vessel that keeps Python outside the host proper is a PORT, which reintroduces a Python runtime to the estate by the back door. Owner Decision OD-3, with the RLM surface (§6.2). |
| `goal_set`, `goal_pause`, `goal_resume`, `goal_clear`, `goal_status` (5) | SUPERSEDED | — | `Agent.Goals` exists (fact, spot-check): a standing goal per session, judged each completed turn (continue/wait/done/blocked/needs_user), turn-budgeted, persisted in `Scheduler.Store`. That is the goals pattern rebuilt engine-side. Caveat: the roster tools' token-budget accrual surface has no verified equivalent — the lifecycle is covered, the budget-reporting contract is not confirmed. |
| `heartbeat_set`, `heartbeat_list`, `heartbeat_clear` (3) | DEFER | — | Blocker: **unverified** whether `Agent.Scheduler`'s tick re-enters named sessions with a prompt (the Prime heartbeat semantics), and the estate already runs recurring work through Muse crons/hooks outside the host. A W3 engine audit settles whether this is SUPERSEDED (scheduler does it) or a small ELIXIR restore on top of it. The Python drivers were the largest Prime-family files (1,012 + 858 LOC, fact) — this is not assumed cheap either way. |
| `autonomous_start`, `autonomous_status`, `autonomous_stop` (3) | DEFER | — | Blocked on an owner-appetite question that is posture, not law: host-initiated bounded autonomous runs were gated default-off even in the Python build (fact). The continuum + `Agent.Goals` budgets cover bounded running *within* sessions; whether the host should *start* runs is undecided. Rides on OD-7. |
| `agent_message_send`, `agent_observe` (2) | SUPERSEDED | — | Inter-agent messaging moved to the estate layer: Substrate Session Lane (via `custom.substrate`), Swarm dispatch (via `custom.swarm`), and Muse connections. A host-internal inbox duplicates all three. (Prime's own messaging was also gated default-off, fact.) |

**Prime roster tally: RESTORE 0 · SUPERSEDED 7 · NOT-RESTORED candidate 1 · DEFER 6.**

### 4.2 Prime — non-roster runtime losses

| Item | Class | Reason |
|---|---|---|
| RLM kernel (`rlm.py`, 987 LOC) + `rlm.*` host requests | NOT-RESTORED candidate | Named Question 2 (§6.2) / OD-3. A persistent Python REPL kernel is Python in the host's runtime path and a second session engine beside the phase-208 engine; live `delegate`/`superpose` are explicitly *not* the RLM kernel (fact). |
| `mcp.*` host requests | RESTORE (via `mcp_call`) | The function — kernel/host calling out to MCP tools — is triaged as the roster `mcp_call` restore (§5.16): PORT vessel. The RLM-specific request *shapes* do not return without the kernel. |
| `compact.run` host request | SUPERSEDED | `Agent.Compaction` performs compaction engine-side (fact). |
| `inbox` host request | SUPERSEDED | With `agent_message_send`/`agent_observe` (§4): messaging lives at the estate layer. |
| Autonomous mode backend | DEFER | With the `autonomous_*` tools (§4) / OD-7. |
| Messaging backend | SUPERSEDED | With the messaging tools (§4). |
| Goals system backend | SUPERSEDED | `Agent.Goals` (§4). |
| Heartbeat drivers (`cron/heartbeat.py` 1,012 LOC + runtime 858 LOC) | DEFER | With the `heartbeat_*` tools (§4): the scheduler-capability audit decides. |
| Prime harness (continual harness) | SUPERSEDED | The phase-208 agent engine is the host's harness now; the continuum harness steers nodes. Two harness shapes do not coexist. |
| ACP + A2A daemon surfaces (`pa-daemon`) | NOT-RESTORED candidate | A process-per-session daemon serving ACP/A2A presupposes the host owning sessions end-to-end; under the Session Provider architecture Muse provides the session and the estate's ACP surface is Realm's. Owner Decision OD-8. |
| `providers/prime.py` (493 LOC) | NOT-RESTORED candidate | A provider wire; rides on OD-2 with the rest of §2.3. |

Prime's 13 skills survive as data (fact) — not tools, not triaged, not lost.

---

## 5. Cosmo-native / desk roster (107 lost) — by family

### 5.1 `lead_*` — 12 lost (kept reads `lead_brief`/`lead_doctor`/`lead_roster_status`/`lead_receipt_check` excluded)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `lead_docs_search`, `lead_ownership_resolve`, `lead_event_emit`, `lead_render_prompt`, `lead_intake_next`, `lead_intake_ack`, `lead_graph_register`, `lead_graph_state`, `lead_bus_start`, `lead_bus_wait` (10) | RESTORE | ELIXIR | The lead desk is Cosmo-native host orchestration (intake, graph, bus, events) over the ledger/store — the kept trio proves the Elixir pattern in the same file family. No bulk compute for Rust; no external process for a port. |
| `lead_memory_retain`, `lead_memory_recall` (2) | SUPERSEDED | — | Memory recall/retain is served from two sides today: `custom.substrate` connector (memory search, fact) and the agent-engine `memory` tool. A third, lead-flavoured memory surface duplicates both. |

Family fate: **RESTORE 10 · SUPERSEDED 2.**

### 5.2 `sys_*` — 6 lost

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `sys_index_query`, `sys_events_query`, `sys_cache`, `sys_contract_propose`, `sys_design_artifact_get` (5) | RESTORE | ELIXIR | Queries and proposals over the host's own data plane (index SQL, substrate event ledger, cache, VCS refs) — host-state orchestration, ELIXIR. (`sys_events_query` reads the ledger the host already owns.) |
| `sys_lsp_diagnostics` (1) | SUPERSEDED (by restore) | — | The same capability as Omp `lsp_diagnostics` under a desk name. One PORT implementation (§2) serves both names; counting it RESTORE twice would double-count one build. |

Family fate: **RESTORE 5 · SUPERSEDED 1.**

### 5.3 `web_*` — 6 lost

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `web_vercel_deployments`, `web_vercel_promote`, `web_vercel_rollback`, `web_preview_check` (4) | RESTORE | PORT | External-platform API clients (Vercel) + URL fetching: network I/O against third-party APIs — PORT, one web-ops port can carry the family. |
| `web_bundle_secret_scan` (1) | SUPERSEDED | — | KeptTool `qua_secret_scan` (fact) already scans files for secret shapes; bundle files are files. |
| `web_review_page` (1) | DEFER | — | Connectivity + screenshot + **vision analysis** in one report: blocked on the vision decision (OD-5) and the browser deferral (§1). |

Family fate: **RESTORE 4 · SUPERSEDED 1 · DEFER 1.**

### 5.4 `mob_*` — 13 lost

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `mob_artifact_size_delta`, `mob_lint_baseline_diff`, `mob_entitlements_diff`, `mob_review_risk_check` (4) | RESTORE | NIF | Pure local compute over files/refs (byte deltas, baseline/entitlement diffs, added-line risk scan) — bounded, no network, no credentials: NIF. These four do not depend on any store pipeline being live. |
| `mob_play_track_status`, `mob_play_staged_rollout`, `mob_play_halt_rollout`, `mob_testflight_status`, `mob_appstore_phased_release`, `mob_appstore_pause_release`, `mob_device_list`, `mob_device_review`, `mob_device_act` (9) | DEFER | — | Blocker: no live mobile release pipeline in the current estate — no connected Play/App Store credentials, no Appium device farm, and the app products these served (ClippyOS-era) are not shipping through the host today. `mob_device_review` additionally rides on OD-5 (vision). Restore when a mobile product line reactivates; the clients would be PORT-vessel then. |

Family fate: **RESTORE 4 · DEFER 9.** (The split is the family's honest shape: compute now, store operations when there is a store operation to run.)

### 5.5 `infra_*` — 7 lost

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `infra_railway_status`, `infra_railway_logs`, `infra_railway_variable_names`, `infra_railway_redeploy` (4) | RESTORE | PORT | Railway is an external API — network clients, PORT. (Cosmo SOTA stops before Railway per standing programme limits — that limits *programme work on* Railway deploys, not the read/status tooling's classification; the approval-gated `redeploy` keeps its gate.) |
| `infra_tailscale_status`, `infra_vps_units` (2) | RESTORE | PORT | Both shell out to estate CLIs (`tailscale`, `systemctl`) — subprocess work, PORT. |
| `infra_db_health` (1) | RESTORE | ELIXIR | A summary over the host's own data plane (Databend/JetStream on Texas, fact) — internal queries, ELIXIR. |

Family fate: **RESTORE 7** (6 PORT · 1 ELIXIR).

### 5.6 `qua_*` — 5 lost (kept trio `qua_gates_run`/`qua_secret_scan`/`qua_supply_chain_check` excluded)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `qua_receipt_approve`, `qua_contract_ack`, `qua_contract_ack_status` (3) | RESTORE | ELIXIR | The write half of the receipt/ack discipline whose read half already survives (`lead_receipt_check` validates; nothing stamps/writes). Ledger writes — ELIXIR. |
| `qua_greptile_review`, `qua_waiver_record` (2) | NOT-RESTORED candidate | — | Standing policy: Greptile triggers are never called (estate routing rule, 2026-11-29) and the review leg runs through Muse Code Actions. Restoring a Greptile trigger surface contradicts the standing rule unless the owner revokes it. Owner Decision OD-9. |

Family fate: **RESTORE 3 · NOT-RESTORED candidate 2.**

### 5.7 `app_*` + `app_tools_load` — 9 lost — see also Named Question 1 (§6.1)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `app_tools_load` (1) | RESTORE | ELIXIR | The pack machinery is registry work inside the host (dynamic mounting, `MAX_LIVE_TOOLS = 20` ceiling, ≤5 per pack) — Elixir registry/state, no native component. Dependencies and caveats in §6.1. |
| `app_api_smoke`, `app_supabase_query`, `app_push_test`, `app_feature_flags`, `app_crash_reports`, `app_scoreboard_get`, `app_store_listing_get`, `app_render_job_status` (8) | RESTORE | PORT | The generic backends are per-app API clients (HTTP against DeskLanes/KanbanOS/ClippyOS backends) — network I/O, PORT. Their usefulness is gated on the backends' current state (§6.1): the repos exist on Texas (fact) but live API state is **unverified**. |

Family fate: **RESTORE 9** (1 ELIXIR · 8 PORT), all contingent on the §6.1 dependency check in W3.

### 5.8 `ult_*` — 5 lost (kept reads `ult_status`/`ult_ship_assess`/`ult_sessions_list`/`ult_session_get` excluded)

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `ult_track_complete`, `ult_session_mark` (2) | RESTORE | ELIXIR | Write/mark surfaces beside the kept Ultrathink reads, over the same gateway state the host already reads — ELIXIR orchestration via the existing Ultrathink connection. |
| `ult_ship_pr`, `ult_ship_merge` (2) | SUPERSEDED | — | PR opening and merging are performed today by Muse sessions through the GitHub connector under the standing merge rulings (green-CI / review-flow rules, fact from MEMORY.md). A host-side ship/merge duplicates the session provider's lane. |
| `ult_ship_review` (1) | NOT-RESTORED candidate | — | It ran/resumed the **Greptile** review — same standing-policy conflict as `qua_greptile_review`. OD-9. |

Family fate: **RESTORE 2 · SUPERSEDED 2 · NOT-RESTORED candidate 1.**

### 5.9 `substrate_*` — 8 lost

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `substrate_graph_claim`, `substrate_graph_release`, `substrate_graph_complete`, `substrate_graph_heartbeat` (4) | RESTORE | ELIXIR | Graph-of-Thought claim/lease operations against Substrate, which the host already connects to (one of the 5 client connections, fact). Lease bookkeeping is host orchestration — ELIXIR. |
| `substrate_solana_anchor_construct`, `substrate_solana_anchor_verify` (2) | RESTORE | NIF | Pure local compute: canonical payload construction + SHA-256 derivation/comparison (fact, catalog). Bounded, deterministic — NIF. |
| `substrate_docs_search` (1) | SUPERSEDED | — | `custom.substrate` connector provides docs/corpus search Muse-side (fact, connector doc). |
| `substrate_solana_anchor_submit` (1) | DEFER | — | Was **never live even in the Python build**: by design it always returned `not_configured`, naming owner activation switch W64 (fact, catalog). Blocker is unchanged: the owner's W64 activation decision. Nothing to restore until that switch is thrown. |

Family fate: **RESTORE 6 · SUPERSEDED 1 · DEFER 1.**

### 5.10 `swarm_*` — 6 lost

| Item | Class | Reason |
|---|---|---|
| `swarm_dispatch`, `swarm_transition`, `swarm_ingest`, `swarm_status`, `swarm_verify` (5) | SUPERSEDED | The `custom.swarm` connector already serves exactly these operations Muse-side (dispatch/transition/ingest admitted 2026-12-08; status/verify reads — fact, connector doc), and the host holds Swarm workpools (record/dispatch). Rebuilding the same surface inside the host roster duplicates a live connector. |
| `swarm_decompose` (1) | SUPERSEDED | Brief→task-DAG decomposition is planning work, performed today by the coordinator pattern + Ultrathink uplift (standing operating profile, fact). |

Family fate: **SUPERSEDED 6.**

### 5.11 Learning surface — 3 lost

| Item | Class | Reason |
|---|---|---|
| `autolearn_turn` | SUPERSEDED | Post-turn lesson capture is the Learning continuum's + `Agent.Learning`'s job now (fact). Caveat: the Python tool wrote lessons *as skills* — the skill-write half of that behaviour rides on OD-6; the capture/evaluate half is covered. |
| `advisor_note`, `advisor_render` (2) | SUPERSEDED | The advisor pattern lives in the agent engine's policy layer (`agent/policy/`, fact — the Python side itself kept its advisor under `policy/advisor.py`). Advisory rendering is prompt assembly, which the engine's provider/prompt layer owns. Caveat: contract-level parity unverified. |

Family fate: **SUPERSEDED 3.**

### 5.12 Dispatch — 3 lost

| Item | Class | Reason |
|---|---|---|
| `omega_dispatch` | SUPERSEDED | W1's own note: KeptTool `dispatch` is a bounded partial equivalent, and the delegation function is served by `custom.omp-bridge` (claim/complete/fail on the Session Lane queue, fact). Between the two, the routing function is covered; the Python tool's fleet/sandbox-lane duality is not the current shape. |
| `omega_jobs_status`, `omega_jobs_cancel` (2) | SUPERSEDED | Local job status/cancel = agent-engine `job_*`; fleet job status = the omp-bridge/Core surfaces. |

Family fate: **SUPERSEDED 3.**

### 5.13 `sandbox_*` — 5 lost

| Item | Class | Reason |
|---|---|---|
| `sandbox_create`, `sandbox_exec`, `sandbox_down`, `sandbox_status`, `sandbox_list` (5) | SUPERSEDED | OpenShell/Podman sandboxes were replaced estate-wide by Realm: the `custom.realm` connector serves sandbox lifecycle (init/up/down), exec/read/write and status (fact, connector doc), and Realm binding is the standing gate for coding work. One sandbox system, not two. |

Family fate: **SUPERSEDED 5.**

### 5.14 `harness_*` — 6 lost

| Item | Class | Reason |
|---|---|---|
| `harness_upsert`, `harness_get`, `harness_list`, `harness_delete`, `harness_refine`, `harness_rollback` (6) | DEFER | Blocker: this is a **write surface over prompt/skill/subagent configuration** — the same authority question as skill-write (OD-6), compounded by SOUL/config ownership rulings. The refine/rollback *pattern* partially exists (Forge snapshots, Curator gates), but a general self-modification surface for harness entries is not restored until the owner rules on who may write what. |

Family fate: **DEFER 6.**

### 5.15 `tempest_*` — 11 lost

| Item | Class | Reason |
|---|---|---|
| `tempest_status`, `tempest_mission_start`, `tempest_mission_stop`, `tempest_report`, `tempest_operators_list`, `tempest_operator_task`, `tempest_findings`, `tempest_providers`, `tempest_purple_synthesize`, `tempest_hats_list`, `tempest_hat_dispatch` (11) | DEFER | Every one is a thin client to a separate loopback Tempest gateway (fact, catalog: all are GET/POST against `/api/...`). Blocker: the gateway service is not part of the current host estate and its present state is **unverified** — restoring 11 clients to a backend that may not be running restores nothing. Redteam *skills* survive as data (fact); the runtime decision (revive Tempest as a service, or fold redteam work into the continuum) precedes any tool work. If revived, the clients are PORT-vessel. |

Family fate: **DEFER 11.**

### 5.16 Singles

| Item | Class | Vessel | Reason |
|---|---|---|---|
| `omega_command` | NOT-RESTORED candidate | — | The host refuses `omega_command` **by design** today (owner's 2026-12-23 ruling accepting the refusals, fact from connector doc), and Omega Prime itself was retired 2026-12-24. Resurrecting a slash-command dispatcher is an owner decision about a deliberately closed surface. Owner Decision OD-10. |
| `mcp_call` | RESTORE | PORT | Generic MCP client call (spawn server argv, initialize handshake, tools/call over stdio, reap on timeout — fact). The host is currently a client only of *fixed* connections; a generic call surface is subprocess + stdio protocol work — PORT, and it must sit behind the approval/policy gate pattern (§1.2) because it spawns arbitrary argv. |

**Cosmo-native tally: RESTORE 51 · SUPERSEDED 24 · NOT-RESTORED candidate 4 · DEFER 28 = 107.**

### 5.17 Other non-roster Cosmo-native losses (§5.2 of W1)

| Item | Class | Reason |
|---|---|---|
| Redteam runtime (`redteam.py` + `redteam/` + 17 commands) | DEFER | With the `tempest_*` family (§5.15): backend/service decision first. Skills data survives. |
| Substrate leverage backend (`substrate_leverage.py`, 858 LOC) | DEFER | Backend behind substrate-facing work whose current need is **unverified**; triage after the `substrate_*` restores land and show what is actually missing. |
| Backends behind restored families (`lead.py`, `quality.py`, `systems.py`, `infra.py`, `webpack.py`, `mobile.py`, `swarm.py`, `ultrathink.py`, `solana_anchor.py`, `durable_surface.py` remainders) | (with their families) | These are implementation files, not separate capabilities: each family's classification above already decides its backend's fate. No separate count. |
| Devices / IDE connectors (`devices.py`, `ide.py`) | DEFER | No current device/IDE surface in the host estate; no named consumer. Low value until one exists. |
| Plugins (`plugins.py`) | DEFER | No plugin architecture in the current host to plug into; rides on the packs/toolset question (§6.1). |
| Linear/Notion integration gateways | NOT-RESTORED candidate | Retired estate-wide by the Pure Plane ruling (fact, MEMORY.md): tracking is Plane; Linear/Notion are archive-only. Restoring the gateways contradicts a standing ruling. Owner Decision OD-9 (grouped with retired-surface revivals). |
| Eventstream (Pulsar) | SUPERSEDED | JetStream is the estate's pub/sub flow today (fact, MEMORY.md). |
| Credentials broker | SUPERSEDED | Credential handling lives in Muse's Secure Vault / connector-managed storage now; a host-side broker duplicates it and widens the secret surface. |
| Dashboard, grokbot, ci_runners, evals, quotas | DEFER | A mixed residue with no per-item record in W1 beyond names (**unverified** individually). Low evident value; ci_runners overlaps the Code Actions estate, quotas overlaps KeptTool `omega_capacity`. Item-level triage only if a consumer appears. |

---

## 6. Named questions

### 6.1 Q1 — Nested tool-packs (`app_tools_load`)

**Facts:** `packs.py` (495 LOC) registered the 9 generic `app_*` tools and dynamically mounted per-app packs per ticket, under `MAX_LIVE_TOOLS = 20` and ≤5 tools per pack. Three packs existed at shelving: ClippyOS (4 nested tools), DeskLanes (5), KanbanOS (5) = 14 nested tools behind the 8 generic backends. The current host has **no** pack loading, no live-tool ceiling, no per-ticket mounting (fact, W1). A `core/tool-packs` SKILL.json describes the idea as data — instructions only, not the mechanism (fact). Skills are data, tools are code: the skill surviving does not mean the machinery survived.

**Classification: RESTORE the machinery (ELIXIR), RESTORE the generic backends (PORT) — with a hard dependency.**
- The machinery itself is small and architectural: a dynamic tool registry with a live-tool ceiling is *more* relevant now, not less — the host serves 17 KeptTools + 33 agent tools today, and every RESTORE in this document grows that surface. A ceiling-and-mounting discipline is the mechanism that keeps a restored roster usable. Vessel ELIXIR: mounting state is host registry state.
- The dependency is the backends. The generic `app_*` tools are clients of the DeskLanes / KanbanOS / ClippyOS app APIs. Those repos exist on Texas (`desklanes`, `kanbanos`, `ClippyOS`/`clippyos` — fact, directory listing) but whether their APIs are live services today is **unverified**. Restoring clients before verifying backends would repeat the estate's known failure mode (a restored surface pointing at nothing). W3 must verify each backend's live state first; any pack whose backend is dead drops to DEFER without changing the machinery's RESTORE.
- The nested per-app tools (14) are **not separately triaged**: they are generated instances of the generic backends under a pack prefix (fact, pack YAMLs). They live or die with their generic backend + their pack.

### 6.2 Q2 — The Prime RLM surface

**Facts:** `rlm.py` (987 LOC) hosted a persistent Python kernel (`python -m rlm.repl`, protocol v3) with namespace snapshot/restore via dill; the kernel called back into the host through `rlm.*` requests (spawn/collect/list/delete/rename subagents, session messages, find_models) plus `mcp.*`, `compact.run`, `inbox`. Prime's single model-facing tool was `ipython`. Live `delegate`/`superpose` in the agent engine are **not** the RLM kernel: no persistent Python namespace, no `rlm.*` surface (fact, W1 §4.3).

**What restoring it would mean:**
- Under superlean: an Elixir/Rust REPL-kernel is a contradiction in terms for this surface — the RLM's entire value was a *persistent Python namespace* the model could think in. A Rust NIF cannot host that; a framed-JSON PORT could host a Python kernel process, but then Python is back in the estate's runtime path — outside the host proper in the letter of the law, against its spirit in every other respect (a second interpreter runtime to secure, sandbox and keep alive, per-session state via dill snapshots).
- Under Provider-in-Reverse: the RLM presupposes a daemon-backed session the host owns end-to-end (without one, spawn/create_session returned explicit errors — fact). The current architecture gives session ownership to the Muse session provider; the phase-208 engine already provides the host-side session, delegation (`delegate`), branching (`superpose`) and compaction the RLM's host requests served.
- Piece by piece, the `rlm.*` *functions* are mostly covered: subagent spawn/collect → `delegate`; compaction → `Agent.Compaction`; inbox → estate messaging; `mcp.*` → the `mcp_call` restore. What is *not* covered is only the kernel itself: persistent interpreted state as a thinking surface.

**Classification: NOT-RESTORED candidate (OD-3).** The question for the owner is narrow: is a persistent Python REPL a capability Cosmo must have *as a host*, given the session provider already gives the model a full coding environment? If yes, the only lawful vessel is a PORT running a sandboxed kernel — accepting a Python runtime back into the estate as a deliberate, bounded exception. If no, `execute_code` + kernel + `rlm.*` close permanently and the covered functions above are the whole story.

### 6.3 Q3 — Hermes platform adapters vs Wanda

**Facts:** Hermes claimed 21 platform adapters; 12 are named in the dossier (telegram, discord, slack, matrix, signal, whatsapp, teams, email, sms, irc, line, ntfy), 9 are unenumerated anywhere (**unverified**). The Python build realised only telegram/discord/x as roster tools (9 tools, all lost). No gateway or adapter exists in the current host (fact). Current design (fact, MEMORY.md): **Wanda is the user-facing SI** — community outreach, payments, web-facing; **Cosmo is the non-user-facing builder**. A `wanda_client` exists in the current host tree (fact, directory listing) — the host already talks *to* Wanda rather than doing her job.

**Analysis:** The architecture settles the *Cosmo* half: platform ingress/delivery (chat gateways, social posting, community presence) is user-facing work, and user-facing work is Wanda's defined role. Putting 21 chat-platform gateways inside the non-user-facing builder contradicts the SI split. What the architecture does **not** settle is whether the adapters should exist *in Wanda* (rebuilt there, in her stack, under her design rules — outside this programme's host scope) or whether the estate simply doesn't need most of them (only telegram/discord/x were ever realised even when the code was free to copy).

**Classification: NOT-RESTORED candidate for Cosmo (OD-4).** Owner rules: (i) adapters belong to Wanda — the 9 realised tools + named platforms transfer to Wanda's programme, Cosmo keeps at most a client surface like `wanda_client`; (ii) adapters belong nowhere — the estate's platform presence runs through Muse connectors (Telegram/Discord/X via Muse-side tooling) and the lineage adapter idea closes; (iii) exception — a named adapter returns to Cosmo for a named non-user-facing reason (e.g. a notifications-only egress), scoped per adapter, never the family wholesale.

### 6.4 Q4 — ast-grep search/rewrite and checkpoint/rewind (never served)

**Facts:** Both live in `omp_tools.py` (1,581 LOC), whose docstring states the module is "self-contained behaviour only: it is NOT wired into the MCP host or the tool roster" (fact). They were ported behaviour, never served tools — in Python *or* Elixir. The Python ast-grep ran on stdlib `ast` + a line-mode fallback; upstream's real implementation used a tree-sitter native binding that was never installed (fact, docstring).

**Does "never served" change the restore case?** It changes what kind of claim the restore is, not whether it can be made:
- It **removes** the "restore" framing's usual evidence: no usage record, no receipts, no proof any session ever missed them. Any claim they were "live tools" would be wrong on this record (W1 gap 7).
- It **does not** weaken the forward case, which stands on its own merits: structural search/rewrite is a capability the current host genuinely lacks (the agent engine has literal `workspace_search` only), and checkpoint/rewind answers a real gap (the host has no file-set snapshot/rewind; the continuum journals *records*, not workspace contents).
- Honest label: these are **new builds informed by a ported behaviour spec**, not restorations of a lost service. The Python classes serve as the behaviour contract (metavariable semantics, protected-path refusals); upstream oh-my-pi on Texas is the reference.

**Classification: RESTORE, vessel NIF for both.** ast-grep is the inventory's cleanest NIF case (bounded pure compute; tree-sitter is a Rust-native ecosystem — the Rust port can be *better* than the Python port ever was). Checkpoint/rewind: NIF core (hashing, diff, restore) with Elixir-side policy for the protected-path rules, reusing the existing NIF surface's dirty-IO workspace file access.

### 6.5 Q5 — The Omp provider wires under Provider-in-Reverse

**Facts:** ~4,900 LOC across `providers/` (anthropic 276, openai 461, grok 22, gemini 262, vertex 88, bedrock 297, ollama 132, codex_responses 188, prime 493, registry 357, http 426, base 243, fake 49, destination egress 2,105). The current host has **no model provider at all** in KeptTools (`anthropic: false`, fact) and the agent engine's configured provider defaults to `Provider.Muse` (fact, spot-check). Standing law (PROMPT.md): the host holds no model-provider wires; Muse is the session provider.

**Classification: NOT-RESTORED candidate (OD-2) — the clearest law conflict in the inventory.** This is not a close call under current law: every wire in this family exists to let the host call a model directly, which is the exact thing Provider-in-Reverse abolished, and the estate's burn history (retired-bridge incidents, AGENTS.md) is the reason the law exists. Framed for the owner because only the owner can change standing law:
- **If the law stands:** all 8+ wires, the registry, the HTTP/retry layer, the egress destination layer *as a provider-egress*, and the KDL model policy close permanently. Nothing else in this triage depends on them (the conversation loop is SUPERSEDED precisely because the provider moved).
- **If the owner carves an exception** (e.g. one named local provider — Ollama is the usual candidate — for one named non-session purpose): the exception should name the provider, the purpose, and the burn/egress controls up front; the other wires still close. A general "restore the provider layer" would repeal Provider-in-Reverse in effect and should be decided as such, not as a tool restore.

### 6.6 Q6 — The 107 Cosmo-native/desk tools

Triaged by family in §5, as instructed — families share fates except where a member's fate is named as differing. The differing members, consolidated:

- `lead_memory_retain`/`lead_memory_recall` — SUPERSEDED while their 10 lead siblings RESTORE (memory lives elsewhere now).
- `sys_lsp_diagnostics` — SUPERSEDED-by-restore (one build with Omp `lsp_diagnostics`) while its sys siblings RESTORE outright.
- `web_bundle_secret_scan` — SUPERSEDED (`qua_secret_scan`) and `web_review_page` — DEFER (vision-blocked), against 4 RESTORE siblings.
- `mob_*` — the family splits 4 RESTORE (pure compute) / 9 DEFER (store pipelines not live).
- `qua_greptile_review`/`qua_waiver_record` and `ult_ship_review` — NOT-RESTORED candidates (Greptile policy) inside otherwise RESTORE/SUPERSEDED families.
- `substrate_solana_anchor_submit` — DEFER (never live; W64 switch) against 6 RESTORE siblings.
- `omega_command` — NOT-RESTORED candidate (deliberately refused surface), alone among the singles; `mcp_call` RESTOREs beside it.

Family outcomes: lead RESTORE-led · sys RESTORE · web RESTORE-led · mob split · infra RESTORE · qua split · app RESTORE (dependency-gated) · ult split · substrate RESTORE-led · swarm SUPERSEDED · learning SUPERSEDED · dispatch SUPERSEDED · sandbox SUPERSEDED · harness DEFER · tempest DEFER.

---

## 7. Counts

### 7.1 Roster tools (the 143)

| Lineage | RESTORE | SUPERSEDED | NOT-RESTORED cand. | DEFER | Lost total |
|---|---|---|---|---|---|
| Hermes | 4 | 2 | 10 | 3 | 19 |
| Omp | 2 | 1 | 0 | 0 | 3 |
| Prime | 0 | 7 | 1 | 6 | 14 |
| Cosmo-native/desk | 51 | 24 | 4 | 28 | 107 |
| **Total** | **57** | **34** | **15** | **37** | **143** |

### 7.2 Non-roster items (counted as inventoried items/bundles, not tools)

| Group | RESTORE | SUPERSEDED | NOT-RESTORED cand. | DEFER |
|---|---|---|---|---|
| Hermes subsystems (§1.2, 11 items) | 0 | 8 | 1 (adapters) | 2 (toolsets + the Curator's skill-library half; the Curator's pattern half is in the SUPERSEDED count) |
| Omp non-roster (§2.2–2.3, 14 items) | 3 | 5 | 3 | 3 |
| Evot (§3, 10 items) | 1 | 6 | 0 | 3 |
| Prime runtime (§4.2, 11 items) | 1 (`mcp.*` via `mcp_call`) | 5 | 3 | 2 |
| Cosmo-native other (§5.17, 8 items; the §5.17 backends row is not counted — it rides its families) | 0 | 2 | 1 | 5 |

Note on the Hermes row: the Curator is the one split-classed item (pattern SUPERSEDED, skill-library half DEFER), so its two halves appear in two columns and the row sums to 12 halves-counted against 11 items. The roster counts in §7.1 are exact.

### 7.3 Vessel split (RESTORE items)

Roster RESTOREs (57): **ELIXIR 28 · PORT 23 · NIF 6.**
Non-roster RESTOREs (5): ast-grep search NIF · ast-grep rewrite NIF · checkpoint/rewind NIF · Evot `web_fetch` PORT · Prime `mcp.*` (same build as roster `mcp_call`, not double-counted as a build).
**All RESTORE items (62): NIF 9 · PORT 24 · ELIXIR 28** (plus `mcp.*` riding the `mcp_call` build).

The pattern is systematic, not incidental — see OD-1:
- **Pure bounded compute → NIF** (ast-grep ×2, checkpoint, solana construct/verify, the 4 mob compute tools): 9 items.
- **Anything that touches the network, spawns a process, or holds an external session → PORT** (web clients, LSP/DAP, Vercel/Railway/Tailscale/systemd, app backends, MCP client): 24 items.
- **Orchestration of the host's own state → ELIXIR** (lead desk, sys queries, cron writes, graph leases, receipt/ack writes, pack machinery, ult marks): 28 items — the single largest group, and the one a strict NIF-default reading would have forced into Rust for no benefit.

---

## 8. Owner decisions arising

Each decision names the question, the options, and which items move between classes on each answer. Recommended defaults are marked ◆.

**OD-1 — The vessel split.** *Question:* confirm the three-vessel pattern this triage applied (NIF for bounded compute, PORT for network/subprocess/session work, plain ELIXIR for host-state orchestration), or hold the strict directive reading (Rust NIF by default, PORT where NIF cannot fit — with ELIXIR-only items re-argued one by one)? *Options:* (i) ◆ adopt the three-vessel split as the standing default for the re-port; (ii) strict NIF/PORT — 28 ELIXIR items must be re-vesselled (most would become NIFs carrying ledger/store logic into Rust, or ports carrying trivial RPCs — cost without benefit, in this triage's judgement). *Moves:* no class changes; vessel assignments for 28 RESTORE items.

**OD-2 — Provider wires (Q5).** *Question:* does Provider-in-Reverse stand absolute? *Options:* (i) ◆ law stands — ~4,900 LOC of provider wires + registry + model policy close as NOT-RESTORED (15 roster-adjacent/non-roster items settle); (ii) named exception (one provider, one purpose, burn controls named in advance) — only that wire becomes RESTORE (PORT vessel, never NIF: streaming HTTP + credentials stay out of the BEAM); (iii) repeal — the whole family re-triages, and the conversation-loop SUPERSEDED verdict must be revisited too. *Moves:* §2.3 provider family + `providers/prime.py` + model policy between NOT-RESTORED and RESTORE.

**OD-3 — The RLM / Python execution surface (Q2).** *Question:* must Cosmo-the-host have a persistent Python REPL (`ipython`/`execute_code` + kernel + `rlm.*`)? *Options:* (i) ◆ no — NOT-RESTORED; `delegate`/`superpose`/compaction/messaging/`mcp_call` already cover the functions; (ii) yes, as a sandboxed PORT kernel — a deliberate bounded Python-runtime exception to superlean's spirit, with sandboxing and dill-snapshot state as named costs. *Moves:* `execute_code`, RLM kernel, `rlm.*` between NOT-RESTORED and RESTORE (PORT).

**OD-4 — Platform adapters (Q3).** *Question:* where do chat/social platform adapters belong? *Options:* (i) ◆ Wanda — transfer the 9 realised tools + 12 named platforms to Wanda's programme; Cosmo keeps only client surfaces; (ii) nowhere — close the family; platform presence runs through Muse connectors; (iii) named exceptions back into Cosmo, per adapter, per reason. *Moves:* 9 roster tools + the adapter class (21 claimed / 12 named / 9 unverified) between NOT-RESTORED (Cosmo) and out-of-scope (Wanda) or closed.

**OD-5 — Vision.** *Question:* how does the host get image analysis, if at all? *Options:* (i) ◆ it doesn't — vision stays with the session provider (Muse sees images natively); `vision_analyze` + vision backend close as NOT-RESTORED, and `web_review_page`/`mob_device_review` stay DEFERred or are redesigned vision-free; (ii) a named vision API wire as a bounded exception beside OD-2 — those items become RESTORE (PORT). *Moves:* 2 items directly; unblocks or kills 2 DEFERs.

**OD-6 — Skill-write authority.** *Question:* may the host write/curate skills (and harness entries) again, and through which gate? *Options:* (i) ◆ yes, through the Forge/Learning gate pattern (propose → operator decides, as `Agent.Curator` already works) — `skill_manage`, `ManageSkill`, `harness_*` become RESTORE (ELIXIR, gated), scoped to that gate; (ii) no — skills stay read-only data permanently; those items close as NOT-RESTORED and the Curator's skill half closes with them. *Moves:* 2 roster tools + 1 non-roster class + 6 `harness_*` tools between DEFER and RESTORE/NOT-RESTORED.

**OD-7 — Host-initiated autonomous runs + heartbeat re-entry.** *Question:* should the host start bounded autonomous runs and re-enter sessions on heartbeat intervals, or does recurring/host-initiated work stay with Muse crons/hooks and in-session goals? *Options:* (i) ◆ stay estate-side — `autonomous_*` close as NOT-RESTORED, `heartbeat_*` triage after the scheduler audit likely lands SUPERSEDED-or-closed; (ii) restore in-host — `autonomous_*` become RESTORE (ELIXIR over `Agent.Goals`/Scheduler), `heartbeat_*` RESTORE with them. *Moves:* 6 Prime roster tools + 2 non-roster backends between DEFER and RESTORE/NOT-RESTORED.

**OD-8 — ACP/A2A daemon surfaces.** *Question:* does Cosmo need its own ACP/A2A daemon, given Realm serves the estate's ACP surface and Muse provides sessions? *Options:* (i) ◆ no — NOT-RESTORED stands; (ii) yes, for a named interoperability consumer (name it) — RESTORE as a PORT-side daemon, never in-BEAM. *Moves:* Prime ACP/A2A item (Evot ACP stays SUPERSEDED by Realm either way).

**OD-9 — Retired-surface revivals (Greptile + Linear/Notion).** *Question:* are the standing retirements (Greptile never triggered; Linear/Notion archive-only under Pure Plane) still in force? *Options:* (i) ◆ yes — `qua_greptile_review`, `qua_waiver_record`, `ult_ship_review` and the Linear/Notion gateways close as NOT-RESTORED; (ii) revoke for a named surface — that surface alone re-triages (Greptile tools would be RESTORE/PORT). *Moves:* 3 roster tools + 1 non-roster family.

**OD-10 — `omega_command`.** *Question:* should a slash-command dispatcher surface exist in the host at all, under any name? *Options:* (i) ◆ no — the 2026-12-23 refusal ruling stands; NOT-RESTORED; (ii) yes, as a Cosmo-named command surface — RESTORE (ELIXIR) as a new build, explicitly not a resurrection of the Omega Prime surface. *Moves:* 1 roster tool.

**Also arising but not owner-class decisions:** the W64 Solana anchor activation switch (`substrate_solana_anchor_submit`, DEFER) is an owner *activation*, not a triage question — it is listed here so it is not lost: nothing is built for it until the switch is thrown.

---

*End of TRIAGE. W3 (SCOPE) builds only on RESTORE items and on owner answers to OD-1…OD-10.*
