# Cosmo Lost-Tool Inventory — W1 (INVENTORY), scoping only

- **Date / basis:** 2026-12-29. Read-only scoping; no code changed.
- **Repo:** `swcstudiospace/Cosmo` on Texas, `~/src/repos/Cosmo` (HEAD `5248cc20` at read time).
- **Shelved source:** git tag `python-build-final-2026-12-23` (all Python paths below are at that tag, prefix `omega_prime/`).
- **Sources used (fact):** `.wt/_ref/research/{HermesAgent,OhMyPi,EvotAgent,PrimeAgent}.md`, `.wt/_ref/research/PythonPort.md`, `.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md`, `ARCHIVE.md`, `docs/retired-infrastructure.md`, the tag's generated `docs/tool-catalog.md` + `omega_prime/contracts/tool-rosters/omega-prime.yaml`, and current `cosmo_host/lib/cosmo_host/kept_tools.ex` + `cosmo_host/lib/cosmo_host/agent/tools/*.ex` + `cosmo_host/priv/skills/manifest.json`.
- **Labels:** **fact** = read from a named source/file in this pass. **design claim** = asserted by a dossier/PythonPort, not independently re-verified here. **unverified** = could not be established from the record.
- **Given from this morning's audit (not redone):** current host = KeptTools 17 served tools, phase-208 agent engine 33 session tools, 147 skill files as data; all four lineages PARTIAL.

## Summary counts (enumerated from source vs claimed)

| Lineage | Claimed in sources | Enumerated from source in this pass | Lost (enumerated) | Present — excluded |
|---|---|---|---|---|
| Hermes Agent | "70+ tools, 28 toolsets" + 21 platform adapters (Hermes dossier §10, **design claim** — dossier did not read `tools/toolsets.py`/`tools/registry.py` internals) | 31 roster tools attributable to Hermes families (see §1) + non-roster subsystems (cron engine, memory, curator, learning fork, approval, gateways) | **19 roster tools** + all non-roster subsystems in §1.2 | 12 roster tools (1 KeptTools + 11 agent-engine equivalents) |
| Omp / oh-my-pi | No single tool count claimed in OhMyPi dossier (it maps behaviour contracts C1–C19, not a tool census) | 6 roster tools (LSP/DAP/exec-jobs) + 6 non-roster tool-behaviour classes in `agent/omp_tools.py` (1,581 LOC) | **3 roster tools** (`lsp_diagnostics`, `dap_stop`, `exec_job_poll`) + all 6 non-roster classes in §2.2 (ast-grep search/rewrite and checkpoint/rewind among them) | 3 roster tools (`exec_job_start/wait/kill` as agent-engine `job_*`) |
| Evot | No tool count claimed; dossier enumerates upstream built-ins by name (see §3) | **0 roster tools cleanly attributable** — no Evot-named tool exists in the Python roster/catalogue | Upstream-named tools in §3 have **no Python-build equivalent under those names**; whether the W5 clean-room port (PR #149) re-implemented them under other names is **unverified** | `schedule`/`manage_task` pattern is arguably covered by Hermes-attributed `cron_*` — attribution **unverified**, not counted as present |
| Prime Agent | 1 model tool (`ipython`) + `rlm.*` host-request surface (Prime dossier, fact from upstream source) | 14 roster tools in Prime families (goals/heartbeat/autonomous/messaging/`execute_code`) + RLM kernel surface (§4.2) | **14 roster tools** (incl. `execute_code`) + RLM kernel, `rlm.*` host requests, ACP/A2A daemon surfaces | 0 roster tools. Prime's 13 skills survive as data (§4.3) — not tools, not lost |
| Cosmo-native / desk (no lineage attribution in any source) | — | 120 roster tools | **107 roster tools** (§5) | 13 roster tools (KeptTools) |
| **Roster total** | 155-row port matrix (203-SUMMARY / PythonPort) — **matrix file itself MISSING (fact, §7)** | **171 tools** in tag's `docs/tool-catalog.md` and roster YAML (both counts agree, fact) | **143 of 171 roster tools lost** | **28 of 171** (14 KeptTools-exact + 14 agent-engine equivalents) |

> Count tension (fact): the roster/catalogue enumerates **171**, the port matrix is said to have **155 rows**. These are different artefacts (matrix = port rows across 3 agents, landed 2026-12-20 per 203-SUMMARY; catalogue = the Python build's full served roster at shelving, including desk/Cosmo-native families). Do not equate them. See Record gaps.

**Non-roster losses not in the 143:** all model-provider wires (§2.3), the conversation loop/harness/compaction, the MCP server, the RLM kernel, Hermes platform adapters, Evot masking/ACP, redteam runtime, skill write/curate, local memory/recall — itemised per lineage below. PythonPort's capability table (design claim corroborated at file level in this pass) marks every one of these LOST in the Elixir host.

---

## 1. Hermes Agent

### 1.1 Roster tools
Attribution basis (fact): families registered by `register_coding_tools` / `register_growth_tools` / `register_delegate_tools` / cron / X / Telegram / Discord in `omega_prime/tools/*.py`; `tools/registry.py` docstring states "Adapted from Hermes `tools/registry.py`". X/Telegram/Discord are the Python build's realisations of Hermes gateway toolsets (design claim for lineage, fact for the Python files).

### Lost

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `patch_file` | Apply one unified diff to one file inside the workspace root. If a hunk's context does not match, the file is left byte-for-byte unchanged. | `omega_prime/tools/file_ops.py` (~370 LOC, shared file) | LOST |
| `web_search` | Search the web through the injected transport and return its payload. There is no default network client. | `omega_prime/tools/web.py` (~37 LOC, shared file) | LOST |
| `web_extract` | Extract content for the given URLs through the injected transport and return its payload. There is no default network client. | `omega_prime/tools/web.py` (~37 LOC, shared file) | LOST |
| `vision_analyze` | Analyze an image through the injected transport and return its payload. There is no default network client. | `omega_prime/tools/vision.py` (~31 LOC, shared file) | LOST |
| `skill_manage` | Create, edit, or patch a skill's SKILL.md. create refuses an existing name. patch replaces one exact string and leaves the file unchanged when the match is not unique. | `omega_prime/tools/growth.py` (~208 LOC, shared file) | LOST |
| `skill_view` | Read a skill's SKILL.md from disk and return its text. | `omega_prime/tools/growth.py` (~208 LOC, shared file) | LOST |
| `browser_navigate` | Open a URL through the injected browser transport and return the page text. No socket is opened. A missing browser is an error. | `omega_prime/tools/browser.py / playwright_browser.py` (~126 LOC, shared file) | LOST |
| `browser_snapshot` | Return the injected browser transport's current page text. No socket is opened. A missing browser is an error. | `omega_prime/tools/browser.py / playwright_browser.py` (~126 LOC, shared file) | LOST |
| `x_mentions` | Read recent mentions of an X user (defaults to the bot itself). Read-only; no approval needed. | `omega_prime/tools/x.py` (~349 LOC, shared file) | LOST |
| `x_read_post` | Read one X post by id. Read-only; no approval needed. | `omega_prime/tools/x.py` (~349 LOC, shared file) | LOST |
| `x_post` | Publish one X post, optionally as a reply or with staged media. Requires approval. | `omega_prime/tools/x.py` (~349 LOC, shared file) | LOST |
| `x_post_thread` | Publish a thread: each text replies to the previous. Requires approval. | `omega_prime/tools/x.py` (~349 LOC, shared file) | LOST |
| `x_upload_media` | Stage media bytes for a later post. Returns a media id. | `omega_prime/tools/x.py` (~349 LOC, shared file) | LOST |
| `telegram_updates` | Read recent Telegram updates for the bot. Read-only; no approval needed. | `omega_prime/tools/telegram.py` (~260 LOC, shared file) | LOST |
| `telegram_send` | Send one Telegram message, optionally as a reply. Requires approval. | `omega_prime/tools/telegram.py` (~260 LOC, shared file) | LOST |
| `discord_read` | Read recent Discord messages in a channel. Read-only; no approval needed. | `omega_prime/tools/discord.py` (~240 LOC, shared file) | LOST |
| `discord_send` | Send one Discord message to a channel. Requires approval. | `omega_prime/tools/discord.py` (~240 LOC, shared file) | LOST |
| `cron_job_create` | Create one scheduled job in the scheduler's own store. Kinds are what the scheduler's drivers actually run: 'prompt' (run by the model-driven tick; one-shot without interval_second | `omega_prime/tools/cron_admin.py` (~282 LOC, shared file) | LOST |
| `cron_job_remove` | Remove one scheduled job by id from the scheduler's store. | `omega_prime/tools/cron_admin.py` (~282 LOC, shared file) | LOST |

### Already present — excluded

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `read_file` | Read a UTF-8 text file inside the workspace root. A path that escapes the root is an error. Returns the file contents. | `omega_prime/tools/file_ops.py` (~370 LOC, shared file) | PRESENT-agent-engine as workspace_read (agent/tools/workspace.ex) |
| `write_file` | Write a UTF-8 text file inside the workspace root, replacing any existing content. Parent directories are created. A path that escapes the root is an error and writes nothing. | `omega_prime/tools/file_ops.py` (~370 LOC, shared file) | PRESENT-agent-engine as workspace_write (agent/tools/workspace.ex) |
| `edit_file` | Apply one unified diff to one file inside the workspace root, repairing hunks the exact apply cannot place by re-anchoring unique context or matching whitespace-insensitively. If n | `omega_prime/tools/edit_pipeline.py` (~129 LOC, shared file) | PRESENT-agent-engine as workspace_edit (agent/tools/workspace.ex) |
| `search_text` | Find a literal string under the workspace root and return the matching relative paths. The query is not a regular expression. Paths outside the root are not searched or returned. | `omega_prime/tools/search.py` (~70 LOC, shared file) | PRESENT-agent-engine as workspace_search (agent/tools/workspace.ex) |
| `run_terminal` | Run a program from an argv list with its working directory inside the workspace root. This is not a shell: the command string is not parsed or expanded. stdout, stderr, and the exi | `omega_prime/tools/terminal.py` (~91 LOC, shared file) | PRESENT-agent-engine as shell (agent/tools/shell.ex) |
| `todo_write` | Replace the in-memory task list with the given items. This is not a merge: items omitted from the list are dropped. Returns the stored list. | `omega_prime/tools/todo.py / coding.py` (~39 LOC, shared file) | PRESENT-agent-engine as plan_write (agent/tools/plan.ex) |
| `todo_read` | Return the task list last stored by todo_write. | `omega_prime/tools/todo.py / coding.py` (~39 LOC, shared file) | PRESENT-agent-engine as plan_read (agent/tools/plan.ex) |
| `clarify` | Send a question to a live human operator and return their answer. If no operator interaction is configured, return an undeliverable error; never echo the question. | `omega_prime/tools/clarify.py` (~32 LOC, shared file) | PRESENT-agent-engine as ask_operator (agent/tools/ask.ex) |
| `memory` | Add, replace, or remove one memory or user-profile entry. A duplicate add does not append. An over-limit add leaves the file unchanged. | `omega_prime/tools/growth.py` (~208 LOC, shared file) | PRESENT-agent-engine as memory (agent/tools/memory.ex) |
| `session_search` | Find stored session messages whose content contains the query as a literal substring. An empty query is an error. | `omega_prime/tools/growth.py` (~208 LOC, shared file) | PRESENT-agent-engine as session_search (agent/tools/session_search.ex) |
| `delegate_task` | Delegate one goal, or a batch of goals, to a child agent. The result is the child's final response. background returns a handle and the child runs when that handle is joined. | `omega_prime/tools/delegate.py` (~88 LOC, shared file) | PRESENT-agent-engine as delegate (agent/tools/delegate.ex) |
| `cron_jobs_list` | List every job in the scheduler's store (root/cron/jobs.json): id, kind, prompt, schedule and interval fields, next due, completion. | `omega_prime/tools/cron_admin.py` (~282 LOC, shared file) | PRESENT-KeptTools |

### 1.2 Non-roster Hermes losses (fact: files at tag; lost: PythonPort capability table)

| Item | What it did | Python impl (at tag) | Dependencies |
|---|---|---|---|
| Conversation loop | One turn = interrupt, budget, one model call, tool round or text, finalize; system prompt installed once | `agent/conversation_loop.py` + `turn_tool_round.py`, `turn_finalizer.py`, `budget.py`, `interrupt.py`, `session_lease.py` | Model providers (§2.3) |
| Cron/scheduler engine | Occurrence ledger, fire-claim leases (300 s), catch-up collapse, delivery queue; tick 60 s | `cron/scheduler.py` (1,682 LOC), `cron/apscheduler_backend.py` (97), `cron/desk_driver.py` (182), `agent/cron_authoring.py` | APScheduler; only read `cron_jobs_list` survives |
| Memory system | Provider/manager, tenant-safe recall/retain, Hindsight + Mnemopi backends, MEMORY.md/USER.md store | `memory/` (`manager.py`, `recall.py`, `retain.py`, `hindsight.py`, `mnemopi.py`, `store.py`, `backends.py`), `agent/memory_skill.py`, `agent/working_memory.py`, `agent/hermes_ops.py` (MemoryTool facade) | Hindsight service; substrate holds remote memory today, local memory/recall lost. Note: an agent-engine `memory` tool exists (present, §1.1) — the backend system behind the Python tool does not |
| Background learning review fork + idle Curator | Post-turn review fork (cadence ~10 turns) that writes skills/memory; idle-triggered skill-library maintenance, never-delete | `agent/curator.py`, `agent/refine.py`, `skills_runtime/{guards,manager}.py`, `agent/skills_manager.py` | Skill **write/curate lost**; skills today are read-only data (147 files) |
| Approval gate + safety | ApprovalGate (decide-once, TTL), argv screen, seat policy hooks, skill guard/AST audit | `agent/hermes_ops.py`, `tools/approvals.py` (122 LOC), `agent/security.py`, `policy/{policy,advisor}.py` | Partial Elixir equivalent only (LAND evidence guard) — tool-level gate lost |
| Session persistence/search backend | SQLite transcript, literal + pattern search, resume, forged-row sanitising | `session/{persist,search}.py`, `agent/session_patterns.py` | SQLite. (`session_search` tool name survives in agent engine; this backend does not) |
| Durable journal/workflows | Crash-resume turn journal, checkpointed workflows | `durable/{journal,workflows}.py` | Only `durable_status` read survives |
| **Platform adapters (21 claimed, Hermes dossier §10)** | Gateway ingress/delivery for chat platforms | Python build realised only 3 as roster tools: Telegram (`tools/telegram.py`, 260 LOC), Discord (`tools/discord.py`, 240 LOC), X (`tools/x.py`, 349 LOC) — all lost except none | External platform APIs/tokens |
| MCP server | Registry served as MCP stdio server | `mcp_server.py`, `engine/mcp_bridge.py` | Host today is MCP **client only** — server lost (`mcp_call` tool also lost, §5) |

**Hermes platform adapters — enumerated vs claimed (fact/gap):** dossier claims **21** adapters under upstream `plugins/platforms/` but names only **12**: telegram, discord, slack, matrix, signal, whatsapp, teams, email, sms, irc, line, ntfy ("and others"). The other 9 are **not enumerated in any source read**. In the Python build only telegram/discord/x appear as tools. Status for all 21: **lost** (no gateway/adapters in `cosmo_host/`; current connections = Core, Ultrathink, Substrate, Swarm, Realm clients only).

**Hermes toolsets:** "28 toolsets" (design claim, dossier §10; `tools/toolsets.py` internals explicitly not read by the dossier). No toolset grouping survives; host has no toolset concept. **Lost as a structure.**

### 1.3 Hermes dependencies summary
Model providers (§2.3), APScheduler, SQLite, Hindsight, platform APIs (Telegram/Discord/X + the 12 named upstream platforms), MCP SDK (for `mcp_call`/server).

---

## 2. Omp / oh-my-pi

### Lost

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `lsp_diagnostics` | Ask a spawned language server for one file's diagnostics inside the workspace root. The command is an argv list that speaks LSP over stdio. Returns the diagnostics. | `omega_prime/tools/lsp.py` (~127 LOC, shared file) | LOST |
| `dap_stop` | Launch one file under a spawned debug adapter, stop on one breakpoint line, and report the stop with its stack frames. The command is an argv list that speaks DAP over stdio. | `omega_prime/tools/dap.py` (~167 LOC, shared file) | LOST |
| `exec_job_poll` | Check whether a process-local argv job has finished. | `omega_prime/tools/exec_jobs.py` (~304 LOC, shared file) | LOST |

### Already present — excluded

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `exec_job_start` | Start a screened argv process in the configured work directory. | `omega_prime/tools/exec_jobs.py` (~304 LOC, shared file) | PRESENT-agent-engine as job_start (agent/tools/shell.ex) |
| `exec_job_wait` | Wait up to 30 seconds for a process-local argv job. | `omega_prime/tools/exec_jobs.py` (~304 LOC, shared file) | PRESENT-agent-engine as job_wait (agent/tools/shell.ex) |
| `exec_job_kill` | Terminate a process-local argv job. | `omega_prime/tools/exec_jobs.py` (~304 LOC, shared file) | PRESENT-agent-engine as job_kill (agent/tools/shell.ex) |

### 2.2 Non-roster Omp losses — `omega_prime/agent/omp_tools.py` (1,581 LOC, fact)
Docstring (fact): "MIT translation port of oh-my-pi built-in tool behaviour… **This module is self-contained behaviour only: it is NOT wired into the MCP host or the tool roster.**" So these were ported-but-never-served in Python, and absent in Elixir — lost twice over.

| Item | What it did | Source in omp_tools.py |
|---|---|---|
| **ast-grep search (`AstGrep`)** | Structural search with `$NAME` / `$$$NAME` metavariables; repeated metavariable must capture identical code | Classes `AstGrep`, `_Matcher`, `AstMatch`. Python impl on stdlib `ast` + line-mode fallback; upstream used tree-sitter native binding (not installed — fact from docstring) |
| **ast-grep rewrite (`AstEdit`)** | Structural rewrite from a pattern + template using the same captures | Class `AstEdit` |
| **Checkpoint / rewind (`CheckpointManager`)** | Named snapshots of a tracked file set; rewind restores contents, removes files absent at checkpoint, refuses protected state stores / enforcement modules / skill paths | Classes `Checkpoint`, `CheckpointManager` (`checkpoint()`, `rewind()`) |
| Exact-match edit engine (`EditEngine`) | Replacement only on unique exact match; whitespace-flexible detection; `replace_all` mode | Class `EditEngine` (the served `edit_file` used `tools/edit_pipeline.py` instead) |
| Context notes + `new_context` | Durable per-branch notebook, 16 KiB UTF-8 cap, latest revision wins, reset boundary; fresh window carrying notebook forward | Classes `ContextNotes`, `ContextBundle`, `NewContext` |
| Managed skills (`ManageSkill`) | Create/update/delete isolated managed skills, strict kebab-case names, bounded body | `ManageSkill`, `sanitize_skill_name`, `validate_skill_document` (served analogue `skill_manage` is Hermes-attributed, §1) |

### 2.3 Also lost — Omp harness/provider layer (shared with Hermes loop; filed here per PythonPort grouping)

| Item | What it did | Python impl (at tag) | Dependencies |
|---|---|---|---|
| Harness / loop mechanics | Compaction, live steering, speculative execution, replay policy, run collector, thinking ladder | `agent/harness.py`, `agent/loop_mechanics.py` | Elixir `harness.ex` steers continuum nodes, **not** model turns — name collision, not equivalent (PythonPort, fact-checked at doc level) |
| Context compression/compaction | Context engine, compression, compaction planner | `agent/context_engine.py`, `context_compression.py`, `compression.py`, `compaction_planner.py` | — |
| Tool batch planning / tool search | Parallel-safe batch segmentation, barriers, order preservation; tool search | `agent/tool_execution.py`, `agent/tool_search.py` | — |
| **All provider wires** | Per-provider streaming adapters, usage normalisation, registry with generation-aware restore, HTTP retries + host allowlist | `providers/anthropic.py` (276), `openai.py` (461, Responses + chat fallback), `grok.py` (22), `gemini.py` (262), `vertex.py` (88), `bedrock.py` (297), `ollama.py` (132), `codex_responses.py` (188), `prime.py` (493), `registry.py` (357), `http.py` (426), `base.py` (243), `fake.py` (49), `destination.py` (2,105, egress) | Anthropic, OpenAI, xAI/Grok, Google Gemini/Vertex, AWS Bedrock, Ollama, Codex Responses APIs + credentials. Host today: **no model provider at all** (`kept_tools.ex` sets `anthropic: false`) |
| Browser (full) | Playwright browser automation + egress-controlled browser | `tools/playwright_browser.py` (301 LOC), `tools/browser.py` (126), `tools/browser_egress.py` (1,771) | Playwright. Roster `browser_navigate`/`browser_snapshot` (injected-transport stubs) also lost (§1) |
| Vision | Image analysis via injected transport | `tools/vision.py` (31 LOC); roster `vision_analyze` lost (§1) | Vision model provider |
| omp engine / sandbox drivers | Omp RPC driver, lanes, jobs, HITL, sandbox-Omp bridge, plan router | `engine/{omp_driver,protocol,lanes,jobs,hitl,sandbox,sandbox_omp,plan_router,attach}.py`, `sandbox/{runner,policy_gen}.py` | Docs only in current tree; drivers lost. (Roster `sandbox_*` tools lost separately, §5) |
| Model policy | KDL model-policy parse + effects | `agent/model_policy.py`, `agent/model.py` | — |

---

## 3. Evot (clean-room, W5 / PR #149)

**Provenance (fact):** 203-SUMMARY — Evot surfaces are clean-room pattern reimplementations under owner ruling 2026-12-18; no Evot code copied. Evot dossier enumerated **upstream** tools; the Python build contains **no Evot-named modules** (`git ls-tree` at tag: no `evot` paths under `omega_prime/`). Therefore per-tool Python LOC cannot be given for Evot — that absence is itself the finding.

| Upstream Evot tool (dossier, fact for upstream) | What it did | In Python build | Status |
|---|---|---|---|
| `schedule` | Schedule future/recurring agent work | No tool of this name; nearest = `cron_job_create` (Hermes-attributed) — **lost** (§1) | **Lost / never ported under this name (unverified which)** |
| `manage_task` | Create/manage background tasks | No equivalent name; nearest = exec-jobs / swarm families | **Lost / unverified** |
| `web_fetch` | Fetch a URL as readable content | No `web_fetch`; Python had `web_search`/`web_extract` (injected transport) — both lost (§1) | **Lost** |
| `invoke_subagent` / `manage_subagents` | Spawn/manage subagents (max 8 concurrent, 25 turns, 8 KiB reports — upstream) | No such names; Python had `delegate_task` + `swarm_*` + RLM (§4) | **Lost as Evot surface** |
| `read`/`bash`/`edit`/`write`, grep/glob/BM25 `search`, `update_steps`, `search_transcript` | Core + readonly toolset | Python equivalents exist under other names; several survive as agent-engine equivalents (§1.1) | Present-equivalent in part; Evot **tool-set assembly** (`app/agent/tools/build.rs` upstream) lost |
| Privacy **masking** (`MaskingProvider`) | Swap secrets for keyed-hash placeholders at the provider boundary, restore in reply; one-way upload scrub | No masking module at tag (nearest: `credentials/redact.py`, redaction only) | **Lost / never ported — unverified** |
| **ACP** server | Agent Client Protocol server surface (app crate) | No ACP module at tag (Prime daemon also had ACP, §4) | **Lost / never ported — unverified** |
| HostBridge / host tools | Host-owned tools forwarded over one bridge trait, per-call oneshot responders | Python analogue = `agent/host_tools.py` (765 LOC, HostTool directory) — lost (§4.2 note) | **Lost** |
| Engine patterns (doom-loop detector, spill-to-disk, ToolPlan settlement, IdleClock, steering queues) | Behaviour contracts, not tools | W5 clean-room port claimed (PR #149) but no per-pattern file mapping survives in sources read | **Unverified** — see Record gaps |

---

## 4. Prime Agent

### Lost

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `execute_code` | Run Python source in a short-lived local process whose working directory is the bot home. Empty code is refused. A timeout kills the process. | `omega_prime/tools/platform.py` (~156 LOC, shared file) | LOST |
| `goal_set` | Set a persistent goal (objective + optional steps and token budget). The goal persists across turns until completed, paused, or cleared. | `omega_prime/tools/goals.py` (~165 LOC, shared file) | LOST |
| `goal_pause` | Pause the active goal. | `omega_prime/tools/goals.py` (~165 LOC, shared file) | LOST |
| `goal_resume` | Resume a paused goal. | `omega_prime/tools/goals.py` (~165 LOC, shared file) | LOST |
| `goal_clear` | Clear the goal and its steps. | `omega_prime/tools/goals.py` (~165 LOC, shared file) | LOST |
| `goal_status` | Read the goal's objective, steps, budget accrual, and stale state. | `omega_prime/tools/goals.py` (~165 LOC, shared file) | LOST |
| `heartbeat_set` | Schedule a recurring heartbeat that re-enters a named session with a prompt on an interval. | `omega_prime/tools/heartbeat.py` (~157 LOC, shared file) | LOST |
| `heartbeat_list` | List all heartbeat jobs. | `omega_prime/tools/heartbeat.py` (~157 LOC, shared file) | LOST |
| `heartbeat_clear` | Remove one heartbeat by job id. | `omega_prime/tools/heartbeat.py` (~157 LOC, shared file) | LOST |
| `autonomous_start` | Start a bounded autonomous run: turn/token/minute budgets plus an optional quality gate (argv). Reaching a limit stops cleanly and does not imply task success. | `omega_prime/tools/autonomous.py` (~179 LOC, shared file) | LOST |
| `autonomous_status` | Read the current autonomous run's budget usage and stop state. | `omega_prime/tools/autonomous.py` (~179 LOC, shared file) | LOST |
| `autonomous_stop` | Stop the current autonomous run. | `omega_prime/tools/autonomous.py` (~179 LOC, shared file) | LOST |
| `agent_message_send` | Send a message to another registered session. A missing recipient is a structured error, never a silent drop. | `omega_prime/tools/agent_message.py` (~135 LOC, shared file) | LOST |
| `agent_observe` | Read this session's inbox (marks messages read). | `omega_prime/tools/agent_message.py` (~135 LOC, shared file) | LOST |

### Already present — excluded

_None._
> Table note: `execute_code` (in `tools/platform.py`, 156 LOC) is the Python build's analogue of Prime's single model tool `ipython` — run Python in a short-lived process. It is counted in the Prime lost total (14) in the summary.

### 4.2 Prime runtime losses (non-roster)

| Item | What it did | Python impl (at tag) | Dependencies |
|---|---|---|---|
| **`ipython` tool / RLM kernel** | The single model-facing tool: execute Python in a persistent kernel (`python -m rlm.repl`, protocol v3, JSON lines: execute/interrupt/host_reply/snapshot/restore/list_names/mcp_status/bash_activity/shutdown); namespace snapshot/restore via dill with byte caps | `agent/rlm.py` (987 LOC, `RlmHost`: spawn/collect/list/delete/rename/progress_note/create_session/recovery), kernel side upstream in Prime dossier | Python interpreter subprocess, dill. **No kernel, no ipython in current host** |
| **`rlm.*` host-request surface** | Kernel→host requests: `rlm.spawn`, `rlm.create_session`, `rlm.collect`, `rlm.list_subagents`, `rlm.delete_subagent`, `rlm.rename`, `rlm.progress.note`, `rlm.session.messages`, `rlm.find_models`; plus `mcp.*`, `compact.run`, `inbox` through the same mechanism (Prime dossier, fact for upstream) | Python side: `RlmHost` methods in `agent/rlm.py` + `agent/host_tools.py` (765 LOC, guarded HostTool directory) | Daemon-backed session required; without one, spawn/create_session return explicit errors (fact, `rlm.py` docstrings) |
| Autonomous mode | Budgeted autonomous running with gate-retry semantics | `tools/autonomous.py` (179), `prime/autonomous.py` (282), `agent/autonomous.py` | Gated `prime.autonomous.enabled`, default off |
| Messaging | Inter-agent messaging surface | `tools/agent_message.py` (135), `prime/messaging.py` (152), `agent/messaging.py` | Gated, default off |
| Goals system (backend) | Typed goal state/contracts behind `goal_*` tools | `prime/goals.py` (254), `agent/goals.py` | Hermes also has a goals system (dossier §3) — Python build's `goal_*` tools are Prime-family per roster gating (`prime.<family>.enabled`) |
| Heartbeat drivers | Prime heartbeat runtime behind `heartbeat_*` tools | `prime/heartbeat.py` (155), `cron/heartbeat.py` (1,012), `cron/heartbeat_runtime.py` (858) | Largest single Prime-family files; lost |
| Harness (Prime) | Prime continual harness | `prime/harness.py` (344), `agent/harness.py` (shared) | — |
| ACP + A2A daemon surfaces | `pa-daemon` served ACP and A2A HTTP; process-per-session supervisor | No daemon at tag beyond `prime/` connectors + `providers/prime.py` (493, retained with clean degradation per 203-SUMMARY open flags) | **Lost** |

### 4.3 Already present — excluded (Prime)
- **13 Prime skills survive as data (fact):** `cosmo_host/priv/skills/prime-agent/{agent-message, agent-observe, attach-image, compact, edit, factory, goal, mcp, prime-intellect, refine, rlm-heartbeat, skill-creator, websearch}/SKILL.json` — read-only via `skill_read`. These are **not lost tools**; Prime's losses are the runtime pieces above.
- `delegate` and `superpose` exist **live** in the agent engine (`agent/tools/delegate.ex`, `superpose.ex`) — nested-tool points generally: **not lost, not listed above**. They are not the RLM kernel: no persistent Python namespace, no `rlm.*` host requests.

---

## 5. Cosmo-native / desk roster tools (no four-lineage attribution in any source)

These were in the Python build's served roster and are lost, but no source attributes them to Hermes/Omp/Evot/Prime; attributing them would be invention. Includes the nested tool-packs structure (§5.1).

### Lost

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `omega_command` | Run one Omega Prime slash command. Pass the user's /omega-... text exactly. Use this instead of the underlying tools when the user typed a slash command or asked for onboard, conne | `omega_prime/tools/omega_command.py` (~74 LOC, shared file) | LOST |
| `mcp_call` | Call one MCP tool over an initialized SDK session: the server is spawned from an argv, reached with the initialize handshake plus tools/call over stdio, and reaped on timeout. comm | `omega_prime/tools/mcp_session.py` (~292 LOC, shared file) | LOST |
| `lead_docs_search` | Search the docs index. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_memory_retain` | Keep one memory entry. Needs receipt_path or source. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_memory_recall` | Recall matching entries across configured memory backends. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_ownership_resolve` | Resolve path owners from ownership.yaml. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_event_emit` | Append a lead event; forward when configured. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_render_prompt` | Assemble the seat prompt in an exported tree. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_intake_next` | Claim the oldest open work order. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_intake_ack` | Ack one order; notify a GitHub link when present. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_graph_register` | Register a planning graph. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_graph_state` | Claim, release, or complete a graph node. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_bus_start` | Start one agent-bus job. Requires approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `lead_bus_wait` | Wait for one bus job. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | LOST |
| `sys_index_query` | Run one index SQL query. Read-only. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `sys_events_query` | Query the substrate event ledger with structured filters. Read-only. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `sys_cache` | Get, set, or delete one cache entry. Requires approval. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `sys_lsp_diagnostics` | Tier-1 diagnostics for one file via a spawned server. Read-only. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `sys_contract_propose` | Build a contract-change bundle for the operator. Requires approval. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `sys_design_artifact_get` | Read one file at a VCS ref. Read-only. | `omega_prime/tools/systems.py` (~566 LOC, shared file) | LOST |
| `web_vercel_deployments` | List Vercel deployments, or fetch one. Read-only. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `web_vercel_promote` | Promote one deployment to production. Requires approval. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `web_vercel_rollback` | Roll production back to one deployment. Requires approval. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `web_preview_check` | Fetch one URL: status, latency, hash. Read-only. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `web_bundle_secret_scan` | Scan bundle files for credential shapes. Read-only. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `web_review_page` | Connectivity + screenshot + vision analysis in one report. Read-only. | `omega_prime/tools/webpack.py` (~570 LOC, shared file) | LOST |
| `mob_play_track_status` | One Play track's releases. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_play_staged_rollout` | Staged Play rollout; 100% production needs confirm_full. Requires approval. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_play_halt_rollout` | Halt in-progress releases on one track. Requires approval. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_artifact_size_delta` | Byte delta between two APK/AAB/IPA files. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_lint_baseline_diff` | Lint baseline growth across two refs. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_testflight_status` | Recent TestFlight builds. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_appstore_phased_release` | Activate a phased release. Requires approval. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_appstore_pause_release` | Pause a phased release. Requires approval. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_entitlements_diff` | Entitlement changes across two refs. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_review_risk_check` | App Review risks in added lines. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_device_list` | Devices across the configured backends. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_device_review` | Screenshot one device and run vision analysis. Read-only. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `mob_device_act` | One tap/type/back on an Appium device. Requires approval. | `omega_prime/tools/mobile.py` (~949 LOC, shared file) | LOST |
| `infra_railway_status` | Railway project/service/deploy shapes. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_railway_logs` | Recent log lines for a deployment. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_railway_variable_names` | Variable names for a service. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_railway_redeploy` | Redeploy one service. Requires approval. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_tailscale_status` | Tailnet self/peers plus forwarder probes. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_vps_units` | Systemd unit states. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `infra_db_health` | Data-plane health summary. Read-only. | `omega_prime/tools/infra.py` (~484 LOC, shared file) | LOST |
| `qua_greptile_review` | Trigger, get, or list Greptile review comments. Requires approval. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | LOST |
| `qua_receipt_approve` | Validate, stamp, and write one receipt. Requires approval. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | LOST |
| `qua_waiver_record` | Write a Greptile waiver record. Requires approval. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | LOST |
| `qua_contract_ack` | Record one consumer ack. Requires approval. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | LOST |
| `qua_contract_ack_status` | Ack coverage for one change. Read-only. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | LOST |
| `app_tools_load` | Load or unload an application tool pack. Requires approval. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_api_smoke` | Hit the app API health endpoint. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_supabase_query` | Read-only SQL through the app API. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_push_test` | Send a test push to a test device. Requires approval. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_feature_flags` | Feature flags for one environment. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_crash_reports` | Recent crash groups. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_scoreboard_get` | Lane standings from the scoreboard endpoint. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_store_listing_get` | Store listing text and assets manifest. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `app_render_job_status` | Status of one render job. Read-only. | `omega_prime/tools/packs.py` (~495 LOC, shared file) | LOST |
| `ult_track_complete` | Finish tracker rows for one session. Requires approval. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | LOST |
| `ult_session_mark` | Mark one session kicked-off or synced. Requires approval. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | LOST |
| `ult_ship_pr` | Push and open (or reuse) the ship PR. Requires approval. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | LOST |
| `ult_ship_review` | Run/resume the Greptile review. Requires approval. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | LOST |
| `ult_ship_merge` | Merge the reviewed PR when policy allows. Requires approval. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | LOST |
| `substrate_docs_search` | Search the product documentation (RAGflow-backed retrieval through the substrate). Returns redacted excerpt chunks with provenance (document, dataset, score) when a dataset answers | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_graph_claim` | Claim a Graph-of-Thought node for this surface. Returns the lease (expiry + token) or the existing claim. Requires approval. | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_graph_release` | Release this surface's claim on a node without marking it complete. Requires approval. | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_graph_complete` | Mark a node completed and drop its claim. Requires approval. | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_graph_heartbeat` | Refresh the lease TTL for an active claim using its lease_id. | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_solana_anchor_construct` | Build a canonical Solana devnet anchor payload and its SHA-256 anchor hash (local, pure). Devnet state can reset; an anchor is evidence of submission, not permanence. | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_solana_anchor_verify` | Verify a Solana devnet anchor record by re-deriving its canonical form and hash and comparing them. Records read from the wh_anchors warehouse mirror must pass freshness mirror or  | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `substrate_solana_anchor_submit` | Submit a Solana devnet anchor. NOT CONFIGURED by design: always returns the not_configured envelope naming the owner activation switch (W64) and performs no network call. Takes an  | `omega_prime/tools/substrate_tools.py / solana_anchor.py` (~382 LOC, shared file) | LOST |
| `swarm_decompose` | Decompose a brief into a Swarm task DAG (orch_plan pattern DAG, or one task per parallel slice), each task assigned to a registry identity under one correlation. Requires approval. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `swarm_dispatch` | Open exactly one Swarm task under a correlation, assigned to a registry identity (A01..A30) that offers the capability. The task lands PLANNED. Requires approval. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `swarm_transition` | Move one Swarm task to a new lifecycle state (claim is the transition to CLAIMED). Swarm enforces legal transitions and audits the reason. Requires approval. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `swarm_ingest` | Apply one task.result v1 for a task and reconcile its correlation (a task with no unsatisfied gates closes to DONE). Requires approval. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `swarm_status` | Per-task states, gates and verdicts for one correlation (default: latest). Read-only. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `swarm_verify` | The X6 proof verdict for one correlation. Read-only; never writes state. | `omega_prime/tools/swarm.py` (~603 LOC, shared file) | LOST |
| `autolearn_turn` | Consider one finished turn for lesson capture: with enough tool calls, write the lesson as a skill (created, or edited when it already exists). Answers learned false with a reason  | `omega_prime/tools/learning_surface.py` (~179 LOC, shared file) | LOST |
| `advisor_note` | Build one advisor note together with its rendered advisory block. | `omega_prime/tools/learning_surface.py` (~179 LOC, shared file) | LOST |
| `advisor_render` | Render several advisor notes as escaped advisory lines. | `omega_prime/tools/learning_surface.py` (~179 LOC, shared file) | LOST |
| `omega_dispatch` | Route one JobSpec to the local sandbox lane or the coding fleet. The same fields are sent either way. Requires approval and confirm_token. The token is not stored. This tool does n | `omega_prime/tools/dispatch.py` (~233 LOC, shared file) | LOST |
| `omega_jobs_status` | Read coding-fleet job status. Pass job_id to poll one job and its events. Omit it to read GET /status and GET /jobs. Does not call a model HTTP API. | `omega_prime/tools/dispatch.py` (~233 LOC, shared file) | LOST |
| `omega_jobs_cancel` | Cancel one coding-fleet job (POST /jobs/:id/cancel). Requires approval. Does not call a model HTTP API. | `omega_prime/tools/dispatch.py` (~233 LOC, shared file) | LOST |
| `sandbox_create` | Create an OpenShell sandbox (Podman driver) named ompsbx-<slug>-<hex> from the omp-sandbox image and policy, wait for Ready, and evaluate the readiness gate (container, broker rela | `omega_prime/tools/sandbox_control.py` (~232 LOC, shared file) | LOST |
| `sandbox_exec` | Run one argv (no shell string) in an ompsbx-* sandbox. The cwd must be under /sandbox. Secret-shaped env names are refused. Output tails are bounded and redacted. report_exit=true  | `omega_prime/tools/sandbox_control.py` (~232 LOC, shared file) | LOST |
| `sandbox_down` | Delete an ompsbx-* sandbox and verify no containers, volumes or list rows remain. Emits the removed lifecycle event. Requires approval. | `omega_prime/tools/sandbox_control.py` (~232 LOC, shared file) | LOST |
| `sandbox_status` | Read one OpenShell sandbox: phase, Ready condition, exit code, owner and owning task. Read-only. | `omega_prime/tools/sandbox_control.py` (~232 LOC, shared file) | LOST |
| `sandbox_list` | List OpenShell sandboxes on this gateway with phase and whether these tools own them (ompsbx-*). Read-only. | `omega_prime/tools/sandbox_control.py` (~232 LOC, shared file) | LOST |
| `harness_upsert` | Create or update one supplemental harness entry (prompt note, memory, skill description, subagent spec, or factory spec). Session-local by default; global_=true writes the cross-se | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `harness_get` | Read one harness entry by kind and id. | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `harness_list` | List harness entries, optionally one kind. | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `harness_delete` | Delete one harness entry. | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `harness_refine` | Review proposals against the current trajectory and apply only the evidence-backed ones. Every applied refinement is snapshotted for rollback; the base system prompt is never rewri | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `harness_rollback` | Restore the most recent pre-refinement snapshot exactly. | `omega_prime/tools/harness.py` (~288 LOC, shared file) | LOST |
| `tempest_status` | Mission + provider status from the loopback gateway (GET /api/mission/status + /api/llm/status). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_mission_start` | Start a mission on the loopback gateway (POST /api/mission/start). Requires approval. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_mission_stop` | Stop the active mission on the loopback gateway (POST /api/mission/stop). Requires approval. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_report` | Engagement report for a mission (GET /api/mission/report). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_operators_list` | List backend operators and their states (GET /api/operators/list). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_operator_task` | Dispatch a task to one backend operator (POST /api/operators/:id/task). Requires approval. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_findings` | Ledger findings, optionally for one mission (GET /api/findings). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_providers` | Provider + subscription-session state (GET /api/llm/status + /api/oauth/status). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_purple_synthesize` | Purple posture synthesis from red findings + blue detection gaps (POST /api/teams/purple/synthesize). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_hats_list` | Specialist hats with parent teams and live tool grants (GET /api/teams/tool-grants + /api/operators/prompts). Read-only. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |
| `tempest_hat_dispatch` | Spawn one specialist hat and dispatch a task to it (POST /api/operators/spawn {archetype} then POST /api/operators/:id/task). Requires approval. | `omega_prime/tools/redteam.py` (~978 LOC, shared file) | LOST |

### Already present — excluded

| Tool | What it did (catalog, fact) | Python impl (at tag) | Status |
|---|---|---|---|
| `lead_brief` | Seat brief: recall, packs, intake, reminders. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | PRESENT-KeptTools |
| `lead_receipt_check` | Validate a receipt dict or file. Read-only; never raises. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | PRESENT-KeptTools |
| `lead_doctor` | Check seat integrity (read-only). register, install_prompt, and repair still require a human approval. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | PRESENT-KeptTools |
| `lead_roster_status` | Registered packs, absorbed desk seats, intake queue. Read-only. | `omega_prime/tools/lead.py` (~1724 LOC, shared file) | PRESENT-KeptTools |
| `qua_gates_run` | Run the target repo's gates and report each suite's real exit code. Read-only. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | PRESENT-KeptTools |
| `qua_supply_chain_check` | Lockfile/manifest change flags. Read-only. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | PRESENT-KeptTools |
| `qua_secret_scan` | Secret-shape scan of files. Read-only. | `omega_prime/tools/quality.py` (~1007 LOC, shared file) | PRESENT-KeptTools |
| `ult_status` | Ultrathink planner status. Read-only. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | PRESENT-KeptTools |
| `ult_ship_assess` | Assess ship readiness for one session. Read-only. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | PRESENT-KeptTools |
| `ult_sessions_list` | List client-loop planning sessions from the loop state dir. Read-only. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | PRESENT-KeptTools |
| `ult_session_get` | Read one client-loop session's status, plan, or graph. Read-only. | `omega_prime/tools/ultrathink.py` (~474 LOC, shared file) | PRESENT-KeptTools |
| `durable_status` | Report the cron turn journal, workflow checkpoint count, RoE lifecycle, and purple-team engagement posture digest. | `omega_prime/tools/durable_surface.py` (~477 LOC, shared file) | PRESENT-KeptTools |
| `omega_capacity` | Report per-plan remaining quota from omp usage and the compliance allowlist. The default allowlist is empty. API-key profiles are listed when their environment variable is set. Ant | `omega_prime/tools/capacity.py` (~160 LOC, shared file) | PRESENT-KeptTools |

### 5.1 HEADLINE — nested tool-packs structure (`app_tools_load`)
- **Fact:** `tools/packs.py` (495 LOC) registers 9 `app_*` tools (all lost, table above). `app_tools_load` dynamically loads a per-app pack for one ticket, subject to `MAX_LIVE_TOOLS = 20` and ≤5 tools per pack.
- **Nested packs at tag (fact, `omega_prime/contracts/tool-packs/*.yaml`):** ClippyOS 4 tools (`clippyos_api_smoke`, `clippyos_render_job_status`, `clippyos_push_test`, `clippyos_crash_reports`); DeskLanes 5 (`desklanes_api_smoke`, `desklanes_scoreboard_get`, `desklanes_push_test`, `desklanes_store_listing_get`, `desklanes_crash_reports`); KanbanOS 5 (`kanbanos_api_smoke`, `kanbanos_supabase_query`, `kanbanos_push_test`, `kanbanos_feature_flags`, `kanbanos_crash_reports`) = **14 nested tools** behind the 9 generic `app_*` backends (api_smoke, supabase_query [read-only SQL guard], push_test, feature_flags, crash_reports, scoreboard_get, store_listing_get, render_job_status).
- **Status: the whole nested structure is lost.** Current host has no pack loading, no live-tool ceiling, no per-ticket tool mounting. (A `core/tool-packs` skill survives as data — instructions only, not the mechanism.)

### 5.2 Other non-roster Cosmo-native losses (fact: files at tag; lost per PythonPort)
Redteam runtime (`tools/redteam.py` 978 LOC + `redteam/` + 17 `commands/redteam_*.py`; only redteam skills data survives), substrate leverage tools (`tools/substrate_leverage.py` 858 LOC), webpack/web desk backend (`tools/webpack.py` 570), systems backend (`tools/systems.py` 566), infra backend (`tools/infra.py` 484), durable surface backend (`tools/durable_surface.py` 477), Ultrathink write/ship tools' backend (`tools/ultrathink.py` 474 — only the 4 read tools survive), quality backend beyond the kept trio (`tools/quality.py` 1,007 LOC), lead backend beyond kept reads (`tools/lead.py` 1,724 LOC), mobile backend (`tools/mobile.py` 949), swarm backend (`tools/swarm.py` 603), solana anchor backend (`tools/solana_anchor.py` 329), devices/IDE/mobile connectors (`tools/devices.py` 210, `tools/ide.py` 217), plugins (`tools/plugins.py` 108), `omega_command` runtime (74 LOC — host refuses `omega_command` by design today), integrations (Linear/Notion gateways, `integrations/*.py` — since retired estate-wide), dashboard, grokbot, ci_runners, eventstream (Pulsar — retired, JetStream today), evals, quotas, credentials broker.

---

## 6. Already present — consolidated exclusion list (fact, current source)

- **KeptTools 17** (`cosmo_host/lib/cosmo_host/kept_tools.ex`): `qua_gates_run`, `qua_secret_scan`, `qua_supply_chain_check`, `lead_roster_status`, `lead_doctor`, `lead_brief`, `lead_receipt_check`, `omega_capacity`, `durable_status`, `cron_jobs_list`, `ult_status`, `ult_ship_assess`, `ult_sessions_list`, `ult_session_get`, `skill_read`, `forge_run`, `dispatch`. (14 of these were roster tools; `skill_read`/`forge_run`/`dispatch` are new/bounded — roster `omega_dispatch` is **not** the same surface and is counted lost with a partial note.)
- **Agent-engine equivalents (33 session tools per audit; modules fact):** Builtin (wraps KeptTools), `memory`, `session_search`, `history_search`, `ask_operator`, `delegate`, `superpose`, `plan_write`/`plan_read`, workspace (`workspace_read/write/edit/search/list`), shell (`shell`, `job_start/wait/kill`). Roster names mapped to these are marked PRESENT-agent-engine in the tables and excluded from lost counts. Caveat: equivalence is functional, not name/contract-identical (e.g. no `exec_job_poll`, no `patch_file` distinct from `workspace_edit`).
- **Skills as data:** 147 `SKILL.json` files (manifest count 147, fact) incl. Prime 13 (§4.3), redteam pack, QR levels. Read-only; skill **write/curate/manage runtime is lost** (§1.2).
- **Rebuilt, not lost:** continuum/ledger/flow, harness steer relay (continuum nodes), Swarm workpools (record/dispatch only), learning/forge/event-currents continuums, CognitiveOS, console/LiveView, 5 client connections (Core/Ultrathink/Substrate/Swarm/Realm).

---

## 7. Record gaps

1. **The 155-row port matrix file is MISSING (fact).** PythonPort: "I never found the 155-row port matrix file. The grep over `.planning` timed out, so row IDs (A/B/C/D) are cited only from docstrings." Not found in this pass either. Consequence: per-row port verdicts cannot be checked; this inventory is reconstructed from the tag's catalogue/roster + dossiers, not the matrix.
2. **171 vs 155:** catalogue/roster enumerate 171 served tools at shelving; the matrix's 155 rows cover the three-agent port only (203-SUMMARY title says "three-agent" — Evot+Omp+Hermes; Prime was W7 "retirement"/separate). The 16-tool difference is **unverified** as an exact reconciliation.
3. **Hermes "70+ tools / 28 toolsets":** dossier design claim; its author explicitly did not read `tools/toolsets.py` or `tools/registry.py` internals. Enumerated here: 31 Hermes-attributed roster tools. The gap (70+ upstream vs 31 ported) is consistent with a partial port but the upstream 70+ was **not enumerated** in any source.
4. **Hermes platform adapters:** 21 claimed, only 12 named in the dossier; 9 unnamed anywhere in the record read.
5. **Evot port mapping:** W5 (PR #149) is recorded as landing a clean-room Evot core, but no source read maps Evot tools/patterns to Python files or names. Whether `schedule`/`manage_task`/masking/ACP were ported, renamed, or never ported is **unverified**.
6. **PythonPort coverage limits (inherited):** its author read Python docstrings/heads only, not bodies or test bodies, and did not enumerate the full test directory. LOC figures here are file-level (`wc -l` at tag, fact); per-tool LOC inside shared files (e.g. `lead.py` 1,724 LOC for 16 tools) cannot be split from the record.
7. **`omp_tools.py` wiring:** docstring says NOT wired into the roster/MCP host — so ast-grep/checkpoint were ported behaviour, never served tools. Any downstream claim that they were "live tools" would be wrong on this record.
8. **ARCHIVE list A1–A8:** `kept_tools.ex` says nothing from the ARCHIVE list was rebuilt, but the A1–A8 list itself was not found in the sources read; its contents are **unverified** beyond PythonPort's capability table.
9. **Prime upstream counts:** Prime dossier covers the Rust upstream (`pa-*` crates, ~300 `pa-core` files partially measured); exact upstream tool counts beyond the single `ipython` tool + `rlm.*` surface are not enumerated there.
10. **203-SUMMARY debts:** W5 corpus had 3 contradictory test pairs (round-6 semantics govern) and `providers/registry.py` had restore-semantics debt — behaviour-spec caveats for any re-port, recorded in 203-SUMMARY §§A20.


---

## Addendum — source checkouts on Texas (added by W2, 2026-12-29)

The four upstream source projects live on Texas. The shelved Python build at tag `python-build-final-2026-12-23` in `swcstudiospace/Cosmo` remains the record of what the PORT contained; these checkouts are the port's source material (upstream truth), not the port record.

| Project | Checkout (Texas) | State (fact, read 2026-12-29) |
|---|---|---|
| Hermes Agent | `/home/administrator/src/repos/hermes-agent` | branch `main`, HEAD `110042b2e12` (2026-12-25), clean (0 dirty), origin `https://github.com/NousResearch/hermes-agent.git` |
| Omp / oh-my-pi | `/data/vps-staging/src/repos/oh-my-pi` | branch `main`, HEAD `16d329db66` (2026-12-14), 2 dirty files, origin `https://github.com/can1357/oh-my-pi.git`. Also present: `~/src/vps-merge/oh-my-pi` (detached HEAD, ~6,499 dirty files — a merge workspace, NOT a clean source) and vendored `THIRD_PARTY/oh-my-pi` subsets inside `kanbanos`, `wt-*` and other repos (provider-catalog extracts per their NOTICE.md, not full source trees) |
| Evot | `/home/administrator/src/repos/evot` | branch `main`, HEAD `cebe8a5e` (2026-12-17), clean (0 dirty), origin `https://github.com/evotai/evot.git` |
| Prime Agent | `/home/administrator/src/repos/prime-agent` | branch `main`, HEAD `1e2bfc6b2` (2026-12-24), clean (0 dirty), origin `https://github.com/PrimeIntellect-ai/prime-agent.git` |
