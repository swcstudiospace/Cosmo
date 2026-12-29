
Glob works. Let me read the architecture doc and list subpackages.The Python build had a full in-process agent. The Elixir host today has no agent loop, no providers, no tools beyond a 17-tool set, no memory, no scheduler and no MCP server. I could not run `_yield` (it was removed mid-task), so this is the full report as a message. Coverage limits are listed at the end.

Evidence format:
- `PY:` means a path in tag `python-build-final-2026-12-23`, read through `git://show/...` with grep (`_read` is denied on those paths).
- `EX:` means a path under `/home/administrator/src/repos/Cosmo/.wt/orch-base/cosmo_host/`.
- Line numbers come only from grep output I actually saw. Everything else is file level.

## Summary

1. **The owner's belief is right.**
   - The Python build was one Python process with one agent loop. It combined Hermes (conversation loop), oh-my-pi (harness, tools, compaction) and Prime Agent (goals, autonomous mode, heartbeat, messaging, RLM). Evot was a clean-room pattern reimplementation. See `PY:omega_prime/ARCHITECTURE.md:3` and `PY:docs/adr/0001-prime-merge-architecture.md` (behaviour port, not FFI).
   - The package had 407–411 mypy-checked files and about 3300 tests (`PY:.planning/BATCH-08-REPORT.md:3`: "3306 passed").
   - The three-agent port (matrix of 155 rows) landed on 2026-12-20 as waves W3–W7 (`PY:.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md:14-20`).
2. **The Elixir host is a coordination and ledger layer.**
   - It has no model provider. `EX:lib/cosmo_host/session_provider.ex:5` says it "holds no model provider". Agent turns go out through the KanbanOS bridge to Muse.
   - The `dispatch` tool does not run a loop either. It writes a work order to Databend and publishes to JetStream (`EX:lib/cosmo_host/dispatch.ex:3-23`).
   - The Rust NIF is a toy: `echo`, `hash`, `fib_naive`/`slow_fib`, `panic_probe` (`EX:native/cosmo_native/src/lib.rs:18-56`; `EX:lib/cosmo_host/native.ex`).
3. **Real Elixir equivalents are limited to these.**
   - Continuum phase machine, ledger and flow (`EX:lib/cosmo_host/continuum.ex`, `continuum/{machine,node,driver,ledger,flow,reconciler}.ex`).
   - Harness steer operations and the human-in-the-loop relay (`EX:lib/cosmo_host/harness.ex:3-35`, `harness/relay.ex`).
   - Swarm workpools (`EX:lib/cosmo_host/workpool.ex:1-35`).
   - Learning, forge and event-currents continuums.
   - Skills as data (`EX:lib/cosmo_host/skills.ex:3-22`).
   - A kept-tools surface of 17 tools (`EX:lib/cosmo_host/kept_tools.ex:25-34`).
   - Five client connections: Core, Ultrathink, Substrate, Swarm, Realm (`EX:lib/cosmo_host/connections.ex:3-14`).
   - The CognitiveOS kernel (`EX:lib/cosmo_host/cognitiveos.ex:1-30`).
4. **The shelving decision was deliberate.** `EX:ARCHIVE.md:3-26` and `EX:docs/retired-infrastructure.md:9-17` record that `omega_prime/` was shelved whole. Recall is `git checkout python-build-final-2026-12-23`, which is the Python source for a Rust port.

## Capability inventory: Python vs Elixir today

All Python paths are under `PY:omega_prime/`. "Equivalent" means something in `EX:` implements the same behaviour. "Lost" means nothing does.

| Capability | Python (module and evidence) | Elixir equivalent | Status |
|---|---|---|---|
| Conversation loop | `agent/conversation_loop.py:1-48`: one turn is interrupt, budget, one model call, tool round or text, finalize. The system prompt is installed once. Adapted from Hermes. Companions: `turn_tool_round`, `turn_final_response`, `turn_finalizer`, `session_lease`, `interrupt`, `budget`. | None. `session_provider.ex` makes one `hello` call via the bridge. | **LOST** |
| Harness (steer, pause, speculation, replay, run collector) | `agent/harness.py`, `agent/loop_mechanics.py:1-27`. Ported from oh-my-pi: compaction, live steering, speculative execution, replay policy, run collector, thinking ladder. | `harness.ex` is a different thing: continuum steer operations over graph nodes (propose/activate/gate/hold/land). It does not steer a model turn. | **LOST** (name collision, not equivalent) |
| Context compression and compaction | `agent/context_engine.py`, `context_compression.py`, `compression.py`, `compaction_planner.py` | None | **LOST** |
| Providers | `providers/`: anthropic, openai (Responses plus chat fallback), grok, gemini, vertex, bedrock, ollama, codex_responses, `registry.py` (generation-aware restore), `http.py` (retries, host allowlist), `fake.py`, `prime.py`. Docstrings seen for all of these. | None. `kept_tools.ex:281` just sets `anthropic: false`. | **LOST** |
| Tools (core) | `tools/` has 56 files. Coding tools: file_ops, edit_pipeline, exec_jobs, execute, terminal, search, web, browser, lsp, dap, vision. `agent/omp_tools.py`: ast-grep search and rewrite, checkpoint/rewind, context notes, todo, managed skills. | Only the 17 kept tools: gate trio, desk read set, Ultrathink reads, `skill_read`, `forge_run`, `dispatch` (`kept_tools.ex:7-34`). | **LOST** (most of it). `kept_tools.ex:4-5` says only the census-proved KEEP set was rebuilt; the ARCHIVE list A1–A8 was not. |
| Tool batch planning (parallel-safe, barriers) | `agent/tool_execution.py:1-20`, `tool_search.py` | None | **LOST** |
| Subagents | `agent/delegate.py` (isolated child), `tools/delegate.py`, `agent/rlm.py` (spawn, collect, depth and child limits, recovery), `swarm_fanout.py`, `tools/swarm.py` | Partial: `workpool.ex` and `connections/swarm_ops.ex` dispatch work to Swarm, but the executor is external. There is no in-process child agent and no RLM. | **LOST** (child agents, RLM). **Partial** (Swarm fan-out record-keeping). |
| Skills | `skills_runtime/{guards,manager}.py` (create/edit/patch under a root), `agent/skills_manager.py`, `agent/curator.py`, `engine/skills_attach.py`, `tools/packs.py`. `skills/*/SKILL.md`. | `skills.ex` and `priv/skills/**/SKILL.json` with a sha256 manifest (`mix skills.build`). The 28 core skills, redteam pack of 47, prime-agent pack of 13, prompts and roster are carried as data. Read-only via `skill_read`. | **Equivalent for read.** **LOST:** write, curate and manage skills at runtime. |
| Memory | `memory/` (provider/manager, recall with tenant-safe merge, retain, hindsight, mnemopi, omp, MEMORY.md/USER.md store), `agent/memory_skill.py`, `agent/working_memory.py`, `agent/hermes_ops.py` (MemoryTool facade) | None in `EX:`. `learning/boundaries.ex:38-70` delegates `memory_write` to substrate-mcp and says lessons/skills MCP tools are read-only pull. | **LOST** (local memory and recall). Substrate holds remote memory. |
| Scheduler | `cron/{scheduler,apscheduler_backend,desk_driver,heartbeat,heartbeat_runtime}.py`, `agent/cron_authoring.py`, `tools/cron_admin.py`, `routines/{nightly,sweep,desk_lead,ultrathink_turn}.py` | None. `kept_tools.ex` has only a read tool `cron_jobs_list`. | **LOST** (scheduling, claims, heartbeat re-entry, routines) |
| Policy and safety | `policy/{policy,advisor}.py` (seat policy over tools, paths and hosts), `agent/security.py:1-30` (argv screen), `agent/hermes_ops.py:11-16` (ApprovalGate), `tools/approvals.py`, `agent/session_rules.py`, `credentials/{broker,redact}.py`, `quotas/`, `receipts.py`, `audit/log.py`, `providers/destination.py` (egress), `tools/browser_egress.py` | Partial: LAND two-layer evidence guard and ledgered refusals (`harness.ex:20-26`), operator-only steer (`harness.ex:15`), `Learning.ContentPolicy` and `LandGuard`, `gates-and-receipts.md`. No per-tool seat policy, argv screen or approval TTL gate. | **Partial**, mostly **LOST** at tool level |
| Sessions | `session/{persist,search}.py` (SQLite transcript, literal search), `agent/session_patterns.py` (search and resume, forged-row sanitising, owner binding), `durable/{journal,workflows}.py` (crash-resume turn journal, checkpointed workflows) | None for transcripts. `Continuum.Ledger` is the durable record for graph transitions. | **LOST** |
| MCP host | `mcp_server.py` (registry served as an MCP stdio server), `tools/mcp_session.py`, `agent/client_surface.py`, `engine/mcp_bridge.py`, `tools/rpc.py` | Client only: Substrate and Ultrathink MCP reads (`connections/substrate.ex`, `ultrathink.ex`). No MCP server. | **LOST** (server) |
| Connectors | `tools/{discord,telegram,x,devices,mobile,ide,solana_anchor}.py`, `integrations/{gateways,desk_clients,binding,contract}.py`, `substrate/*`, `tools/substrate_tools.py`, `sandbox_control/`, `greptile/`, `eventstream/` | Connections to Core/Ultrathink/Substrate/Swarm/Realm only; `connector_controller.ex` and `connector_auth.ex` in web. | **LOST:** discord, telegram, x, devices, solana. **Partial:** substrate, swarm. |
| Engine tier (omp RPC driver) | `engine/{omp_driver,protocol,lanes,jobs,hitl,sandbox,sandbox_omp,plan_router,attach}.py`, `sandbox/runner.py`, `sandbox/policy_gen.py` | `docs/omp-sandbox-engine.md` and `docs/omp-cli-agent-herdr.md` exist in the worktree. The code is not in `cosmo_host/`. | **LOST** (drivers). Docs only. |
| Prime ports | `agent/{goals,autonomous,messaging,rlm}.py`, `prime/*` typed connectors, `cron/heartbeat*.py` | None | **LOST** |
| Red team | `redteam/`, `commands/redteam_*.py` (17 commands), `tools/redteam.py` | Skills data only (`priv/skills/redteam/**`). No runtime. | **LOST** (runtime). Skills carried. |
| Learning, forge, event currents, CognitiveOS | `learning/`, `tools/{growth,learning_surface}.py`, `agent/refine.py` | Substantially rebuilt: `learning/*` (episodes, efficacy, outcome, lessons, moments, words), `forge/*`, `event_currents/*`, `cognitiveos/*`. | **Equivalent or new** |
| Console and dashboard | `dashboard/` (many `test_dashboard_*` files) | `cosmo_host_web/live/*` (console, continuum, harness, telemetry, connections). | **Equivalent** (different stack) |
| Other infra | `ci_runners/`, `grokbot/`, `hosting/`, `telemetry/otlp_export.py`, `sdlc_events/` | `EX:docs/retired-infrastructure.md:18-35` records the runner pool as retired and the host's event flow as NATS JetStream. `CosmoHost.Telemetry` exists. | Retired or out of scope |

## Python tests precise enough to be Rust behaviour specs

These suites assert narrow, deterministic, single-behaviour contracts. I know them only by test names and docstrings; I did not read test bodies.

- **`tests/test_w6_tool_execution.py`** (6 tests, lines 16–87). Batch segmentation, barriers, order preservation, per-call error isolation. Spec for the `tool_execution` Rust module.
- **`tests/test_w6_loop_mechanics.py`** (about 40 tests). Compaction ranges and plans, snapshot extension, steering priority and expiry, speculative commit/discard, canonical JSON, replay policy, run collector, thinking ladder. Includes injection-scrub cases (lines 499–519). The strongest spec for the harness core.
- **`tests/test_loop.py`** (8 tests, lines 110–312). Byte-stable system prompt, steer as its own user row, only compress may rewrite history, interrupt, max-iterations, budget refill, lease release.
- **`tests/test_harness.py`** (13 tests, lines 41–329). Event emission, before-model hook, pause/resume, steer, speculation.
- **`tests/test_w6_context_engine.py`** (7 tests, lines 34–143). Token estimate, compress threshold, prune-before-summarise, protected head and tail, injection guard.
- **`tests/test_providers.py`** and **`tests/test_w6_providers.py`**. Per-wire adapters, usage normalisation, Responses fallback, streaming accumulation, HTTP status exposure. Wire fixtures are good for Rust parity.
- **`tests/test_rlm.py`** (50+ tests). Spawn, collect, limits, recovery, deleted-child resurrection races. Very precise.
- **`tests/test_goals_prime.py`** (13), **`tests/test_autonomous.py`** (10). Budgeted goals and gate-retry semantics.
- **`tests/test_w6_ops.py`** (about 40). ApprovalGate decide-once and TTL, process registry, session rules including regex-overlap rejection, cron approval binding.
- **`tests/test_w6_omp_tools.py`**. Exact-match edit, ast-grep metavariables, checkpoint/rewind, 16 KiB context notes, todo, skill name regex. **`tests/test_edit.py`** covers diff repair.
- **`tests/test_w6_model_policy.py`** (14). KDL model-policy parse and effects.
- **`tests/test_policy.py`** (6). Seat policy, advisor, audit.
- **`tests/test_heartbeat_runtime.py`** (50+) and **`tests/test_cron_store_atomic.py`** (13). Scheduler claims, restart recovery, atomic store. Precise but heavily thread-race-specific.
- **`tests/test_session_patterns.py`** (24+). Search ranking, resume, forged-row sanitisation, owner binding.
- **`tests/test_memory_recall.py`** (26+). Tenant-scoped recall, merge order, redaction, anti-spoof.
- **`tests/test_durable.py`** (5). Journal and workflow resume.
- **`tests/test_delegate.py`** (10), **`tests/test_swarm.py`** (15). Subagent and fan-out semantics.
- **`tests/test_mcp_server.py`**. MCP stdio roundtrip.
- **`tests/parity/*.json`**:
  - `pre_v10_loop_transcript.json` is real historical loop output.
  - `goal_token_delta.json`, `rlm_collect_timeout.json`, `rlm_no_host_errors.json`, `rlm_progress_note.json`, `harness_validation.json` and `status_vocabularies.json` are fixtures.
  - Best candidates for cross-language golden tests.

**Weaker as specs:**
- Python-process-specific suites such as `tests/test_dashboard_*`, `tests/test_grokbot_*` and `tests/ci_runners/*`.
- Racy thread-timing tests, which need a redesign for OTP/Rust.
- 203-SUMMARY lines 48–59 record that the W5 corpus had 3 contradictory test pairs (round 5 vs round 6) and that a restore-semantics debt existed in `providers/registry.py`. Treat the round-6 hull semantics as governing (adjudicated in the follow-up PR).

## Other facts for the port plan

- **Source of truth for behaviour.** The Python docstrings name upstream files (oh-my-pi `packages/agent/src/*.ts`, Hermes `agent/*.py`). Licences: MIT notices are in-file for oh-my-pi and Hermes; Evot is clean-room (203-SUMMARY lines 94–101). A Rust port should translate from the Python or upstream and keep these notices.
- **Estate-side decisions already made.** ADR 0001 rejected PyO3 and FFI embedding because prime-agent has no FFI wiring. Under that ADR the Rust workspace served only as a CI parity oracle.
- **Deployed copies.** Two estate services still run deployed Python copies outside the repo (`EX:ARCHIVE.md:24-26`).

## Not covered

- I did not read any Python module bodies beyond docstring and heading lines, and I did not read any test bodies.
- I did not enumerate the full test directory. Glob output was truncated, so I never saw all of `test_e*` through `test_g*`, or `test_s*` beyond the files listed above.
- I never found the 155-row port matrix file. The grep over `.planning` timed out, so row IDs (A/B/C/D) are cited only from docstrings.
- I did not read `PY:docs/adr/0002`, `PY:omega_prime/prompts`, `skills/`, `evals/`, `quotas/`, `learning/`, `greptile/`, `hosting/` or `grokbot/` bodies. They are listed but not analysed.
- On the Elixir side I read only the module doc heads of the main modules. I did not read `connections/*`, `learning/*`, `forge/*`, `cognitiveos/*`, the Elixir tests, or `docs/{supercompute-integration,quantum-rainforest,continuums-not-loops,session-provider}.md`.
- I did not check whether `Continuum`, `Harness` or other modules carry Rust or Rattle code beyond the NIF crate.
- All line numbers for `EX:` are from the grep head reads. Every other claim is at file level, so verify exact lines before citing.The Python build had a complete in-process agent, and the Elixir host has no agent loop of its own. I could not call `_yield` (the tool was removed mid-task), so this is the report as plain text; it matches the one I gave earlier.

**Evidence conventions.** `PY:` means a path in tag `python-build-final-2026-12-23`, read through `git://show/...` with grep. `EX:` means a path under `.wt/orch-base/cosmo_host/`. Line numbers come only from grep output I saw. Everything else is file level.

## What the Python build had

- **One process, one agent.** `PY:omega_prime/ARCHITECTURE.md:3` says Hermes (conversation loop), oh-my-pi (harness, tools, compaction) and Prime Agent (goals, autonomous mode, heartbeat, messaging, RLM) were merged into a single Python process. Evot was reimplemented clean-room.
- **Entry point.** The agent class is `PY:omega_prime/agent/runtime.py:50` (`OmegaPrimeAgent`).
- **Size.** The package had about 410 type-checked files and roughly 3,300 passing tests (`PY:.planning/BATCH-08-REPORT.md:3`).
- **Port programme.** The three-agent port landed on 2026-12-20 (`PY:.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md:14-20`).

## What the Elixir host has today

- **No model provider.** `EX:lib/cosmo_host/session_provider.ex:5` says it "holds no model provider". Agent turns go through the KanbanOS bridge to Muse.
- **`dispatch` is not a loop.** It writes a work order to Databend and publishes to JetStream (`EX:lib/cosmo_host/dispatch.ex:3-23`).
- **The NIF is a toy.** It exposes `echo`, `hash`, `fib_naive`/`slow_fib` and `panic_probe` (`EX:native/cosmo_native/src/lib.rs:18-56`).
- **Only 17 tools.** The kept set is the gate trio, desk reads, Ultrathink reads, `skill_read`, `forge_run` and `dispatch` (`EX:lib/cosmo_host/kept_tools.ex:25-34`). `EX:lib/cosmo_host/kept_tools.ex:4-5` says nothing from the ARCHIVE list (A1–A8) was rebuilt.
- **What is rebuilt.**
  - Continuum machine, ledger and flow (`EX:lib/cosmo_host/continuum.ex`).
  - Operator steer operations and the human-in-the-loop relay (`EX:lib/cosmo_host/harness.ex:3-35`).
  - Swarm workpools (`EX:lib/cosmo_host/workpool.ex`).
  - Learning, forge and event-currents continuums.
  - CognitiveOS (`EX:lib/cosmo_host/cognitiveos.ex`).
  - Skills carried as read-only data with a manifest (`EX:lib/cosmo_host/skills.ex:3-22`).
  - Five client connections: Core, Ultrathink, Substrate, Swarm, Realm (`EX:lib/cosmo_host/connections.ex:3-14`).

## Capability inventory

All Python paths are under `omega_prime/`. A skill, as used below, means a `SKILL.md` or `SKILL.json` file loaded as data.

| Capability | Python build | Elixir equivalent | Status |
|---|---|---|---|
| Conversation loop | `agent/conversation_loop.py:1-48`, `budget`, `interrupt`, `session_lease`, `turn_*` | None | LOST |
| Harness: steer, pause, speculation, replay | `agent/harness.py`, `agent/loop_mechanics.py:1-27` | `harness.ex` steers continuum nodes, not model turns | LOST (name collision, not equivalent) |
| Context compression and compaction | `agent/context_engine.py`, `context_compression.py`, `compression.py`, `compaction_planner.py` | None | LOST |
| Providers | `providers/`: anthropic, openai, grok, gemini, vertex, bedrock, ollama, codex_responses, `registry`, `http` | None (`kept_tools.ex:281` sets `anthropic: false`) | LOST |
| Core tools | 56 files in `tools/`; `agent/omp_tools.py` (edit, ast-grep, checkpoint, notes, todo) | 17 kept tools | LOST (most) |
| Tool batching (parallel-safe, barriers) | `agent/tool_execution.py:1-20`, `tool_search.py` | None | LOST |
| Subagents and RLM | `agent/delegate.py`, `agent/rlm.py`, `agent/swarm_fanout.py`, `tools/delegate.py`, `tools/swarm.py` | `workpool.ex` and `connections/swarm_ops.ex` only record and dispatch; the executor is external | LOST (child agents, RLM); partial (Swarm fan-out) |
| Skills | `skills_runtime/`, `agent/skills_manager.py`, `agent/curator.py` | Read-only data: `skills.ex`, `priv/skills/**/SKILL.json` | Equivalent for read; LOST for write and curate |
| Memory | `memory/*`, `agent/working_memory.py`, `agent/memory_skill.py` | None; `learning/boundaries.ex:38-70` defers to substrate-mcp | LOST (local memory and recall) |
| Scheduler | `cron/*`, `agent/cron_authoring.py`, `tools/cron_admin.py`, `routines/*` | None; one read tool, `cron_jobs_list` | LOST |
| Policy and safety | `policy/*`, `agent/security.py:1-30`, ApprovalGate in `agent/hermes_ops.py`, `credentials/*`, `quotas/*`, `audit/*` | Evidence guard on LAND (`harness.ex:20-26`), operator-only steer (`harness.ex:15`), content policy and land guard in learning | Partial; mostly LOST at tool level |
| Sessions and durability | `session/{persist,search}.py`, `agent/session_patterns.py`, `durable/*` | None for transcripts; `Continuum.Ledger` records graph transitions | LOST |
| MCP host | `mcp_server.py`, `tools/mcp_session.py`, `agent/client_surface.py` | Client reads only (`connections/substrate.ex`, `ultrathink.ex`) | LOST (server side) |
| Connectors | discord, telegram, x, devices, mobile, ide, solana, substrate, `sandbox_control` | Five connections only | LOST (discord, telegram, x, devices, solana); partial (substrate, swarm) |
| omp engine and sandbox | `engine/*`, `sandbox/*` | Docs only (`docs/omp-sandbox-engine.md`, `docs/omp-cli-agent-herdr.md` in the worktree) | LOST (drivers) |
| Prime ports | `agent/{goals,autonomous,messaging,rlm}.py`, `prime/*`, `cron/heartbeat*` | None | LOST |
| Red team | `redteam/`, 17 `commands/redteam_*` files, `tools/redteam.py` | Skills data only | LOST (runtime) |
| Learning, forge, event currents, CognitiveOS | `learning/`, `agent/refine.py` | `learning/*`, `forge/*`, `event_currents/*`, `cognitiveos/*` | Rebuilt or new |
| Console and dashboard | `dashboard/` | `cosmo_host_web/live/*` | Equivalent (different stack) |

The shelving was deliberate. `EX:ARCHIVE.md:3-26` and `EX:docs/retired-infrastructure.md:9-17` record that `omega_prime/` was archived whole. `git checkout python-build-final-2026-12-23` recalls it.

## Python tests that can serve as Rust behaviour specs

I know these only from test names and docstrings, not bodies.

**Strongest specs:**
- `tests/test_w6_loop_mechanics.py`: about 40 tests on compaction, steering order and expiry, speculation, replay, run collector, thinking ladder and injection scrubbing.
- `tests/test_w6_tool_execution.py`: 6 tests on batch segmentation, barriers and per-call error isolation (lines 16–87).
- `tests/test_loop.py`: 8 tests on the turn contract (lines 110–312).
- `tests/test_w6_context_engine.py`: 7 tests on compression (lines 34–143).
- `tests/test_harness.py`: 13 tests on events, pause, steer and speculation (lines 41–329).
- `tests/test_rlm.py`: 50+ tests on child agents, limits and recovery.
- `tests/test_goals_prime.py` (13 tests) and `tests/test_autonomous.py` (10 tests): goal budgets and gate retries.
- `tests/test_w6_ops.py`: ApprovalGate, process registry, session rules.
- `tests/test_w6_omp_tools.py` and `tests/test_edit.py`: edit semantics.
- `tests/test_w6_model_policy.py`: 14 tests on model policy.
- `tests/test_policy.py`: 6 tests on seat policy.

**Strong for wire formats and data contracts:**
- `tests/test_providers.py` and `tests/test_w6_providers.py`: per-provider wire formats, usage normalisation, streaming.
- `tests/test_session_patterns.py` and `tests/test_memory_recall.py`: session search and resume, tenant-scoped recall.
- `tests/test_durable.py`: 5 tests on journal and workflow resume.
- `tests/test_mcp_server.py`: MCP stdio roundtrip.
- `tests/parity/*.json`: golden fixtures. `pre_v10_loop_transcript.json` is real historical loop output. The rest are goal token delta, RLM collect timeout, no-host errors and progress note, harness validation and status vocabularies.

**Weaker as specs:**
- `tests/test_heartbeat_runtime.py` and `tests/test_cron_store_atomic.py`: very precise but tied to Python thread races, so they need redesign for OTP/Rust.
- `tests/test_dashboard_*`, `tests/test_grokbot_*` and `tests/ci_runners/*`: Python-process or infrastructure specific.
- The W5 corpus had 3 contradictory test pairs and a restore-semantics debt in `providers/registry.py` (`203-SUMMARY.md:48-59`). Treat the round-6 hull semantics as governing.

## Not covered

- **Python bodies.** I read only module docstrings and heads, and I did not read any test bodies.
- **Test inventory.** I did not enumerate the full test directory; glob output was truncated.
- **Port matrix.** I did not find the 155-row matrix file. The grep timed out, so row IDs come from docstrings only.
- **Python packages.** I did not examine the bodies of `prompts`, `skills`, `evals`, `quotas`, `learning`, `greptile`, `hosting`, `grokbot`, or ADR 0002.
- **Elixir side.**
  - I read only module-doc heads, not the full source of `connections/*`, `learning/*`, `forge/*`, `cognitiveos/*` or the Elixir tests.
  - I did not read `docs/{supercompute-integration,quantum-rainforest,continuums-not-loops,session-provider}.md`.
  - I did not check whether any Rattle or other Rust code exists beyond the NIF crate.
- **Line numbers.** Only the `EX:` heads and the specific `PY:` lines quoted above came from grep output; verify any other line before citing it.The Python build did hold the agent logic; the Elixir host does not. I could not call `_yield` (it was removed mid-task), so this is the report as text. It is the same report I gave in my last message, with a few line anchors added from the final grep.

## What the Python build had

- **One process, one agent.**
  - The `omega_prime/` package merged Hermes (conversation loop), oh-my-pi (harness, tools, compaction) and Prime Agent (goals, autonomous mode, heartbeat, messaging, recursive sub-agents) (`PY:omega_prime/ARCHITECTURE.md:3`). Evot was reimplemented clean-room.
  - The agent class is `PY:omega_prime/agent/runtime.py:50` (`OmegaPrimeAgent`).
- **Size.** About 410 type-checked files and roughly 3,300 passing tests (`PY:.planning/BATCH-08-REPORT.md:3`).
- **Port programme.** The three-agent port (155-row matrix) landed on 2026-12-20 (`PY:.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md:14-20`).
- **Anchors.** `PY:` is tag `python-build-final-2026-12-23`; `EX:` is `.wt/orch-base/cosmo_host/`. Python modules named in the table below sit under `omega_prime/`, so `agent/...` means `PY:omega_prime/agent/...`.

## What the Elixir host has today

- **No model provider.** `EX:lib/cosmo_host/session_provider.ex:5` says it "holds no model provider". Agent turns go through the KanbanOS bridge to Muse.
- **`dispatch` is not a loop.** It writes a work order to Databend and publishes to JetStream (`EX:lib/cosmo_host/dispatch.ex:3-23`).
- **The Rust NIF is a toy.** It exposes `echo`, `hash`, `fib_naive`/`slow_fib` and `panic_probe` (`EX:native/cosmo_native/src/lib.rs:18-56`).
- **Only 17 tools.** The kept set is the gate trio, desk reads, Ultrathink reads, `skill_read`, `forge_run` and `dispatch` (`EX:lib/cosmo_host/kept_tools.ex:25-34`). `EX:lib/cosmo_host/kept_tools.ex:4-5` says the ARCHIVE list was not rebuilt.
- **What was rebuilt.**
  - Continuum machine, ledger and flow, plus the steer relay (`harness.ex:3-35`).
  - Swarm workpools (`workpool.ex`).
  - Learning, forge and event-currents continuums.
  - CognitiveOS (`cognitiveos.ex:1-30`).
  - Skills as read-only data (`skills.ex:3-22`).
  - Five client connections (`connections.ex:3-14`).

## Inventory (Python vs Elixir equivalent)

| Capability | Python | Elixir equivalent | Status |
|---|---|---|---|
| Conversation loop | `agent/conversation_loop.py:1-48`, `budget`, `interrupt`, `session_lease` | None | LOST |
| Model-turn steering, pause, speculation, replay | `agent/harness.py`, `loop_mechanics.py:1-27` | `harness.ex` steers continuum nodes, not model turns | LOST (name collision) |
| Context compression and compaction | `agent/context_engine.py`, `context_compression.py`, `compaction_planner.py` | None | LOST |
| Providers | `providers/`: anthropic, openai, grok, gemini, vertex, bedrock, ollama, codex_responses, `registry`, `http` | None | LOST |
| Core tools | `tools/` has 56 files; `agent/omp_tools.py` covers edit, ast-grep, checkpoint, notes, todo | 17 kept tools | LOST (most) |
| Tool batching | `agent/tool_execution.py:1-20` | None | LOST |
| Subagents and recursive sub-agents (RLM) | `agent/delegate.py`, `agent/rlm.py`, `agent/swarm_fanout.py` | `workpool.ex` and `connections/swarm_ops.ex` only record and dispatch; the executor is external | LOST (child agents, RLM); partial (Swarm fan-out) |
| Skills | `skills_runtime/*`, `agent/skills_manager.py`, `agent/curator.py` | `skills.ex` with `priv/skills/**/SKILL.json`, read-only | Equivalent for read; LOST for write and curate |
| Memory | `memory/*`, `agent/working_memory.py`, `agent/memory_skill.py` | None; defers to substrate-mcp (`learning/boundaries.ex:38-70`) | LOST |
| Scheduler | `cron/*`, `routines/*`, `tools/cron_admin.py` | One read tool, `cron_jobs_list` | LOST |
| Policy and safety | `policy/*`, `agent/security.py:1-30`, ApprovalGate (`agent/hermes_ops.py:145`), `credentials/*`, `quotas/*`, `audit/*` | Evidence-guarded LAND and operator-only steer (`harness.ex:15-26`) | Partial; mostly LOST at tool level |
| Sessions and durability | `session/*`, `agent/session_patterns.py`, `durable/*` | None for transcripts; `Continuum.Ledger` records graph transitions | LOST |
| MCP host | `mcp_server.py`, `tools/mcp_session.py` | Client reads only (`connections/substrate.ex`, `ultrathink.ex`) | LOST (server side) |
| Connectors | discord, telegram, x, devices, solana, `integrations/*` | Five connections only | LOST for discord, telegram, x, devices, solana; partial for substrate and swarm |
| omp engine and sandbox | `engine/*`, `sandbox/*` | Docs only (`docs/omp-sandbox-engine.md`) | LOST (drivers) |
| Prime ports (goals, autonomous, messaging, heartbeat) | `agent/{goals,autonomous,messaging}.py`, `prime/*` | None | LOST |
| Red team | `redteam/`, 17 `commands/redteam_*` | Skills data only | LOST (runtime) |
| Learning, forge, event currents, CognitiveOS | `learning/`, `agent/refine.py` | `learning/*`, `forge/*`, `event_currents/*`, `cognitiveos/*` | Rebuilt or new |
| Console and dashboard | `dashboard/` | `cosmo_host_web/live/*` | Equivalent (different stack) |

The shelving was deliberate (`EX:ARCHIVE.md:3-26`, `EX:docs/retired-infrastructure.md:9-17`). `git checkout python-build-final-2026-12-23` recalls the source.

## Python tests usable as Rust behaviour specs

I know these from test names and docstrings only, not bodies.

**Strongest specs:**
- `tests/test_w6_loop_mechanics.py`: about 40 tests on compaction, steering, speculation, replay, thinking ladder and injection scrub.
- `tests/test_w6_tool_execution.py`: 6 tests on batching and error isolation.
- `tests/test_loop.py`: 8 tests on the turn contract.
- `tests/test_w6_context_engine.py`: 7 tests on compression.
- `tests/test_harness.py`: 13 tests.
- `tests/test_rlm.py`: 50+ tests on child agents, limits and recovery.
- `tests/test_goals_prime.py` (13) and `tests/test_autonomous.py` (10).
- `tests/test_w6_ops.py`: ApprovalGate, process registry, session rules.
- `tests/test_w6_omp_tools.py` and `tests/test_edit.py`.
- `tests/test_w6_model_policy.py` (14) and `tests/test_policy.py` (6).

**Strong for wire formats and data contracts:**
- `tests/test_providers.py` and `tests/test_w6_providers.py`.
- `tests/test_session_patterns.py`, `tests/test_memory_recall.py` and `tests/test_durable.py`.
- `tests/test_mcp_server.py`.
- `tests/parity/*.json`: golden fixtures. `pre_v10_loop_transcript.json` is real historical loop output.

**Weaker as specs:**
- `tests/test_heartbeat_runtime.py` and `tests/test_cron_store_atomic.py` are precise but tied to Python thread races, so they need redesign for OTP/Rust.
- Dashboard, grokbot and CI-runner tests are Python-process or infrastructure specific.
- The W5 corpus had 3 contradictory test pairs; treat round-6 semantics as governing (`203-SUMMARY.md:48-59`).

## Not covered

- **Python bodies and test inventory.** I read only Python docstrings and heads, no test bodies, and I did not enumerate the full test directory because glob output was truncated.
- **Port matrix.** I did not find the 155-row matrix file; the grep timed out.
- **Python packages.** I did not examine the bodies of the Python `prompts`, `skills`, `evals`, `quotas`, `learning`, `greptile`, `hosting` or `grokbot` packages, or ADR 0002.
- **Elixir side.** I read only the module-doc heads of the main modules. I did not read the full bodies of `connections/*`, `learning/*`, `forge/*`, `cognitiveos/*` or the Elixir tests. I did not read the docs `supercompute-integration`, `quantum-rainforest`, `continuums-not-loops` or `session-provider`.
- **Other Rust or Rattle code.** I did not check whether any exists beyond the NIF crate.
- **Line numbers.** Verify any line number not shown above before citing it.I could not call `_yield` (it was removed mid-task), so the full report is the message I gave two turns ago. In short:

- **The owner is right.** The Python build (tag `python-build-final-2026-12-23`) had a complete in-process agent: conversation loop, harness, compaction, 8 provider wires, 56 tool files, RLM sub-agents, memory, scheduler, policy, sessions, durable journal, MCP server and the Prime ports (goals, autonomous, messaging, heartbeat).
- **The Elixir host does not.** `cosmo_host` has no model provider, no agent loop, no memory, no scheduler and no MCP server. The Rust NIF is a toy (`echo`, `hash`, `fib`, `panic_probe`).
- **Rebuilt in Elixir.** Continuum/ledger/flow, the steer relay, Swarm workpools, learning, forge, event-currents, CognitiveOS, read-only skills, 5 client connections, and the 17-tool set. The Elixir `harness.ex` steers continuum nodes, not model turns.
- **Best Rust-port specs.**
  - `test_w6_loop_mechanics.py`, `test_w6_tool_execution.py`, `test_loop.py`, `test_w6_context_engine.py`, `test_harness.py`, `test_rlm.py`, `test_goals_prime.py`, `test_autonomous.py`, `test_w6_ops.py`, `test_w6_omp_tools.py`, `test_edit.py`, `test_w6_model_policy.py` and `test_policy.py`.
  - Provider wire tests (`test_providers.py`, `test_w6_providers.py`) and the `tests/parity/*.json` golden fixtures.
  - The heartbeat and cron suites are precise but tied to Python thread races, so they need redesign for OTP/Rust.
- **Not covered.**
  - I read only module docstrings and heads, never test bodies, and did not enumerate the full test directory.
  - I did not find the 155-row port matrix file.
  - I did not read most Elixir module bodies or the `docs/*` continuum and rainforest pages.
  - Verify any line number beyond those cited in that report before using it.
