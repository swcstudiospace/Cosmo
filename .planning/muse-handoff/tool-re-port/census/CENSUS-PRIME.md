# Census — Prime Agent (prime-agent clone)

- **Repo:** `/home/administrator/src/repos/prime-agent` (Texas)
- **Origin:** `https://github.com/PrimeIntellect-ai/prime-agent.git` (`PrimeIntellect-ai/prime-agent`)
- **Branch / HEAD:** `main` @ `1e2bfc6b204c0e788a5d029886ce68ce9935b8fa` (`1e2bfc6b2 fix(rpc): compact long sessions before the next model request (#4658)`) — matches the commissioned HEAD.
- **Working tree:** clean (`git status --porcelain` empty at census time).
- **Stack:** Rust workspace, 11 `pa-*` crates (`pa-telemetry`, `pa-types`, `pa-ai`, `pa-models`, `pa-agent`, `pa-core`, `pa-factory`, `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf`; workspace version 0.10.10) plus the vendored Python kernel package `prime-agent-runtime/` (`rlm` package).
- **Method:** every count below comes from files actually listed/read in source on Texas. Registration sites were extracted mechanically (`.register("…")` literals, `for request_type in […]` loop tables, and `*_REQUEST_TYPE` constants resolved to their string values), then cross-checked against the repo's own surface guard, `crates/pa-core/tests/prompt_guards.rs`.

## Headline counts (kept separate, never merged)

| Surface | Count |
|---|---|
| Model-facing tools (§1) | **1** |
| Host-request types, kernel → host (§2) | **52** |
| Kernel-local programmatic tokens — NOT host requests, NOT model tools (§2b) | 4 `mcp.*` + 20 `rlm.harness`-family (listed for disambiguation only) |
| Daemon surfaces (§3) | ACP present; A2A present |
| Bundled skills (§4) | **17** |

---

## 1. Model-facing tools — count: 1

The prior record is **verified**: Prime exposes exactly one tool to the model in the shipped configuration.

| # | Exact name | Function | Defining file |
|---|---|---|---|
| 1 | `python_repl` | Execute Python code in a persistent Python REPL kernel (top-level `await` supported; state persists across calls; params: `code` required, `timeout`, `stop_cell`) | Definition: `crates/pa-core/src/tools/ipython.rs` (`create_ipython_tool_definition`, `ipython_tool_schema`, `ipython_tool_description`); name constant `PYTHON_TOOL_NAME = "python_repl"` in `crates/pa-types/src/ai/mod.rs:279`; registered in `crates/pa-core/src/session_engine/engine.rs` (`create_session`, ~line 638) |

Notes / ambiguities:

- **Legacy aliases are not separate tools.** `pa_types::ai::is_python_tool_name()` also matches `"python"` and `"ipython"` (`crates/pa-types/src/ai/mod.rs:283`), and test/golden corpora use `ipython` — these are name-recognition aliases for the same single tool, not additional registrations.
- **Embedding extension point (flagged, not counted).** `SessionEngineConfig.tools: Vec<Arc<dyn AgentTool>>` (`crates/pa-core/src/session_engine/engine.rs:36`) lets a host embedding inject extra tools; `create_session` clones them and auto-adds `python_repl` only if absent. Every in-tree caller passes an empty list — daemon: `crates/pa-daemon/src/agent_engine/lifecycle.rs:1257` (`tools: vec![]`); CLI: `crates/pa-cli/src/print_auto_retry.rs`, `print_session_command.rs`, `print_goal.rs` (`tools: Vec::new()`). So the shipped daemon/CLI surface is exactly 1; a hypothetical external embedder's tools are not in this source tree and are not counted.
- **Generic MCP server tools are NOT model-facing.** Tools of connected MCP servers are never registered as model tools; the model reaches them only from inside a `python_repl` cell via the kernel-local `mcp.*` Python API (§2b). Their names/count are dynamic per connection and cannot be enumerated from source.
- The tool-definition plumbing type is `ToolDefinition` in `crates/pa-core/src/tools/tool_definition.rs`, bridged to the agent loop by `ToolDefinitionBridge` in `crates/pa-core/src/session_engine/tool_bridge.rs`. No other `create_*_tool_definition` exists in `crates/pa-core/src/tools/` (directory contains only `ipython.rs`/`ipython/`, `busy_wait.rs`, `tool_definition.rs`, `path_utils.rs`, `render_utils.rs`, `golden_replay.rs`).

---

## 2. Host-request surface (kernel → host) — count: 52

The kernel (Python, in the REPL) sends typed requests over the `rlm.host_request` / `host_request_sync` bridge (`prime-agent-runtime/src/rlm/__init__.py:225`, `prime-agent-runtime/src/rlm/repl.py:315`); the Rust host dispatches on the request `type` string via `HostRequestHandlers` registrations in `pa-core`. There is **no single enum** in source — the protocol is the registration set below (this is also exactly how `crates/pa-core/tests/prompt_guards.rs::registered_host_requests()` defines the surface).

### 2a. `rlm.*` — 19

| # | Request type | Function (one line) | Registration (defining) file |
|---|---|---|---|
| 1 | `rlm.run` | Spawn a recursive child agent (prompt-documented as `rlm.spawn`) | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 2 | `rlm.create_session` | Create and prompt a resident depth-0 daemon session | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 3 | `rlm.find_models` | Search models backed by the user's active credentials | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 4 | `rlm.list_subagents` | List direct RLM children of the current session | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 5 | `rlm.collect` | Collect typed results from direct RLM children | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 6 | `rlm.delete_subagent` | Delete a running/retained direct child | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 7 | `rlm.rename` | Rename this session or a direct child | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 8 | `rlm.progress.note` | Report a brief progress note to the parent (prompt token `rlm.progress_note`) | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 9 | `rlm.active_subagent_count` | **Internal** — kernel `bash` module queries live subagent count for await-window scaling; model never calls it | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 10 | `rlm.session.messages` | Read this session's own transcript messages | `crates/pa-core/src/session_engine/rlm_host.rs` |
| 11 | `rlm.inbox.read` | Read and drain the session inbox (bash-done / factory / agent-message / heartbeat notices) | `crates/pa-core/src/session_engine/inbox.rs` (`INBOX_READ_REQUEST_TYPE`) |
| 12 | `rlm.inbox.count` | Count waiting inbox messages without draining | `crates/pa-core/src/session_engine/inbox.rs` (`INBOX_COUNT_REQUEST_TYPE`) |
| 13 | `rlm.end_turn` | End the current turn from inside a cell — answered by the kernel manager's own dispatch, **not** the handlers map | Const: `crates/pa-core/src/kernel/shared.rs` (`END_TURN_REQUEST_TYPE`); dispatch: `crates/pa-core/src/kernel/manager/host_requests.rs` |
| 14 | `rlm.board.post` | Post/upsert to the tree-scoped shared swarm board | `crates/pa-core/src/session_engine/swarm_board.rs` (loop table) |
| 15 | `rlm.board.read` | Read a page of board posts | `crates/pa-core/src/session_engine/swarm_board.rs` |
| 16 | `rlm.board.claim` | Atomically claim a board key (expiring lease) | `crates/pa-core/src/session_engine/swarm_board.rs` |
| 17 | `rlm.board.release` | Release this session's board claim | `crates/pa-core/src/session_engine/swarm_board.rs` |
| 18 | `rlm.board.vote` | Record/update this session's vote on a proposal | `crates/pa-core/src/session_engine/swarm_board.rs` |
| 19 | `rlm.board.tally` | Read a proposal's vote tally | `crates/pa-core/src/session_engine/swarm_board.rs` |

### 2b. `mcp.*` — 6 (all in `crates/pa-core/src/mcp/mod.rs`)

| # | Request type | Function (one line) | Notes |
|---|---|---|---|
| 20 | `mcp.config` | Resolve a generic MCP server's config/credentials for the kernel client | Classed host-internal plumbing by `prompt_guards.rs` |
| 21 | `mcp.refresh` | Refresh an MCP server's auth/token | Host-internal per `prompt_guards.rs` |
| 22 | `mcp.begin_login` | Begin an MCP OAuth login flow | Host-internal; **conditional** — registered only when the host supplies a `begin_login` fn |
| 23 | `mcp.list_plugins` | Page the supported-service MCP catalog | Kernel caller: `prime-agent-runtime/src/rlm/mcp.py` |
| 24 | `mcp.search_plugins` | Search the MCP catalog | Kernel caller: `prime-agent-runtime/src/rlm/mcp.py` |
| 25 | `mcp.list_connections` | List the user's actual MCP connections | Kernel caller: `prime-agent-runtime/src/rlm/mcp.py` |

### 2c. `factory.*` — 7

| # | Request type | Function (one line) | Registration (defining) file |
|---|---|---|---|
| 26 | `factory.compile` | Compile/load a factory machine spec via the Rust loader | `crates/pa-core/src/session_engine/factory_host.rs` (`FACTORY_COMPILE_REQUEST_TYPE`) |
| 27 | `factory.describe` | Describe a stored factory spec | `crates/pa-core/src/session_engine/factory_host.rs` (`FACTORY_DESCRIBE_REQUEST_TYPE`) |
| 28 | `factory.validate` | Validate a factory spec against the machine rules | `crates/pa-core/src/session_engine/factory_host.rs` (`FACTORY_VALIDATE_REQUEST_TYPE`) |
| 29 | `factory.check` | Check a factory child's emitted outputs against its contract | `crates/pa-core/src/session_engine/factory_host.rs` (`FACTORY_CHECK_REQUEST_TYPE`) |
| 30 | `factory.inputs` | Return a factory child's bound inputs/params | `crates/pa-core/src/session_engine/factory_host.rs` (literal) |
| 31 | `factory.emit` | Factory child hands its outputs back to the executor | `crates/pa-core/src/session_engine/factory_host.rs` (literal) |
| 32 | `factory.progress` | **Internal** — factory run-milestone notice; model never calls it | `crates/pa-core/src/session_engine/bash_notices.rs` |

### 2d. `agent_message.*` / `agent_observe.*` — 6

| # | Request type | Function (one line) | Registration (defining) file |
|---|---|---|---|
| 33 | `agent_message.send` | Send a direct message to parent/sibling/direct child | `crates/pa-core/src/session_engine/agent_messaging.rs` |
| 34 | `agent_message.list_agents` | List reachable family agents (prompt token shared with `agent_observe.list`) | `crates/pa-core/src/session_engine/agent_messaging.rs` |
| 35 | `agent_observe.list` | List the agent family roster (prompt token `agent_observe.list_agents`) | `crates/pa-core/src/session_engine/agent_messaging/observe.rs` |
| 36 | `agent_observe.get` | Inspect one family agent (prompt token `agent_observe.get_agent`) | `crates/pa-core/src/session_engine/agent_messaging/observe.rs` |
| 37 | `agent_observe.recent` | Read bounded recent-message previews of a family agent (prompt token `agent_observe.recent_messages`) | `crates/pa-core/src/session_engine/agent_messaging/observe.rs` |
| 38 | `agent_observe.session_messages` | Read another agent's session messages | `crates/pa-core/src/session_engine/agent_messaging/observe.rs` |

### 2e. `goal.*` / `rlm_heartbeat.*` — 7 (all in `crates/pa-core/src/session_engine/runtime.rs`, loop tables)

| # | Request type | Function (one line) | Notes |
|---|---|---|---|
| 39 | `goal.get` | Read the persistent thread goal | |
| 40 | `goal.create` | Start a persistent thread goal | |
| 41 | `goal.complete` | Mark the active goal complete | |
| 42 | `rlm_heartbeat.list` | List agent-owned heartbeat jobs | **Conditional** — registered only on a runtime with cron wiring (`cron_store` present) |
| 43 | `rlm_heartbeat.create` | Create a heartbeat job | Conditional, as above. Note the underscore prefix: the type is `rlm_heartbeat.*`, not `rlm.heartbeat.*` |
| 44 | `rlm_heartbeat.update` | Update/pause a heartbeat job | Conditional, as above |
| 45 | `rlm_heartbeat.delete` | Delete a heartbeat job | Conditional, as above |

### 2f. Turn-boundary and misc — 7

| # | Request type | Function (one line) | Registration (defining) file |
|---|---|---|---|
| 46 | `model.info` | **Internal** — current model info for the kernel (used e.g. by attach-image/attach-video skills) | `crates/pa-core/src/session_engine/turn_boundary.rs` |
| 47 | `compact.status` | Context-usage status for compaction | `crates/pa-core/src/session_engine/turn_boundary.rs` |
| 48 | `compact.run` | Schedule/run conversation compaction | `crates/pa-core/src/session_engine/turn_boundary.rs` |
| 49 | `refine.status` | Continual-harness refinement state | `crates/pa-core/src/session_engine/turn_boundary.rs` |
| 50 | `refine.run` | Schedule continual-harness refinement at turn end | `crates/pa-core/src/session_engine/turn_boundary.rs` |
| 51 | `bash.completed` | **Internal** — background `bash()` completion notice (`[bash-done]` lane); kernel fires it, model never calls it | `crates/pa-core/src/session_engine/bash_notices.rs` (const `BASH_COMPLETED_REQUEST_TYPE` in `crates/pa-core/src/kernel/shared.rs`) |
| 52 | `bash.consumed` | **Internal** — mark a bash-completion notice consumed | `crates/pa-core/src/session_engine/bash_notices.rs` |

**Internal-plumbing subset (8 of the 52):** `model.info`, `mcp.config`, `mcp.refresh`, `mcp.begin_login`, `bash.completed`, `bash.consumed`, `factory.progress`, `rlm.active_subagent_count` — exactly the `INTERNAL_HOST_REQUESTS` list in `crates/pa-core/tests/prompt_guards.rs`. They are counted here because they are real registered host-request types, and flagged because the model never calls them directly.

**Not counted, and why:**

- **Test-only registrations** — `crates/pa-core/src/session_engine/runtime_wiring.rs` (in-test handler map: `agent_message.send`, `agent_observe.list`, `rlm_heartbeat.create` duplicates), `crates/pa-core/src/session_engine/engine/tests.rs`, and negative-test literals in `crates/pa-core/src/session_engine/host_requests.rs` (`goal.nope`, `rlm_heartbeat.nope`) are test fixtures, not production registrations; the names that are also production-registered are counted once above.
- **Daemon-supplied duplicate registrations** — the daemon worker can supply `extra_host_handlers` (`crates/pa-daemon/src/agent_engine/lifecycle.rs::extra_host_handlers`) re-registering `agent_message.*` / `agent_observe.*` (plus kernel-notice handlers) against the supervisor link. Same request types, second wiring — not new names, not double-counted.

### 2g. Kernel-local programmatic surface — NOT host requests (do not add to the 52)

These are Python functions inside the kernel package that the model calls in-cell; they never cross the host bridge as request types (per `prompt_guards.rs`'s `KERNEL_LOCAL_TOKENS` / `HARNESS_TOKENS`, plus source reading):

| Token(s) | Where | What it actually does |
|---|---|---|
| `mcp.list_tools`, `mcp.call_tool`, `mcp.search_tools`, `mcp.describe_tool` | `prime-agent-runtime/src/rlm/mcp.py` | Kernel-local MCP registry: opens servers locally (config resolved via the `mcp.config` host request) and dispatches tool calls in-kernel |
| `rlm.harness.create_memory` / `update_memory` / `delete_memory`, `rlm.harness.create_prompt_note` / `update_prompt_note` / `delete_prompt_note`, `rlm.harness.create_skill` / `update_skill` / `delete_skill`, `rlm.harness.create_subagent` / `update_subagent` / `delete_subagent`, `rlm.harness.record_refinement`, `rlm.harness.plan_refinement`, `rlm.harness.overview`, `rlm.harness.search`, `rlm.get_harness_state` (17 tokens in the guard's list) | `prime-agent-runtime/src/rlm/harness.py` | Continual-harness CRUD implemented as local file state in the kernel (no `host_request` call) |
| `rlm.harness.create_factory` / `update_factory` / `delete_factory` (3 further methods) | `prime-agent-runtime/src/rlm/harness.py` (`HarnessState::create_factory` etc., ~lines 1098–1174) | Present in source but **absent from the guard's `HARNESS_TOKENS` list** — flagged ambiguity; still kernel-local file CRUD, factory-gated |
| `rlm.factory.run` / `status` / `stop` / `resume` / `graph` / `watch` / `help`, `bash(…)`, `rlm.spawn` (Python wrapper), `rlm.inbox` (wrapper) etc. | `prime-agent-runtime/src/rlm/factory.py`, `bash.py`, `__init__.py` | Kernel-local Python APIs whose only host crossings are the `factory.*` / `rlm.*` request types already counted in §2a–2c |

---

## 3. Daemon surfaces — ACP: present; A2A: present

Both are first-class CLI modes (`--mode <text|json|rpc|acp|a2a|daemon>`, `crates/pa-cli/src/args.rs`, `crates/pa-cli/src/mode.rs`) implemented in `pa-daemon`.

### 3a. ACP (Agent Client Protocol) — PRESENT

- **Code:** `crates/pa-daemon/src/acp/` (`mod.rs`, `daemon.rs`, `sessions.rs`, `jsonrpc.rs`, `types.rs`, `producer.rs`, `config_options.rs`, `mcp.rs`, `meta.rs`, `wire_config.rs`, `wire_events.rs`); entry point `pa_daemon::acp::daemon::run_daemon_attached_acp_mode`, invoked from `crates/pa-cli/src/print_runtime.rs::run_acp_mode`.
- **Client → agent requests** (dispatch in `crates/pa-daemon/src/acp/daemon.rs`): `initialize`, `session/new`, `session/load`, `session/list`, `session/set_config_option`, `session/prompt`, `session/close`, plus extension methods `_session/steering` and `_session/rename`.
- **Client → agent notification:** `session/cancel`.
- **Agent → client notification:** `session/update` (`crates/pa-daemon/src/acp/producer.rs`).
- **Not present:** no ACP client-side `fs/*`, `terminal/*`, or `session/request_permission` methods were found in `crates/pa-daemon/src/acp/*.rs` (grep returned none) — the agent does not call back into the client for filesystem/terminal/permission operations.

### 3b. A2A (Agent-to-Agent) — PRESENT

- **Code:** `crates/pa-daemon/src/a2a/` (`mod.rs`, `server.rs`, `http.rs`, `jsonrpc.rs`, `tasks.rs`, `types.rs`); entry point `pa_daemon::a2a::run_daemon_attached_a2a_mode` from `crates/pa-cli/src/print_runtime.rs::run_a2a_mode`. HTTP JSON-RPC server, bearer-token auth, defaults `--a2a-host 127.0.0.1`, `--a2a-port 7800`, `--a2a-max-contexts 64`.
- **Discovery:** `GET /.well-known/agent-card.json` (`crates/pa-daemon/src/a2a/http.rs`); the card advertises one A2A skill entry, `id: "prime-agent"` ("Conversation, tool use, and multi-step coding and research tasks") — this is an A2A card entry, **not** a §4 skill.
- **Supported JSON-RPC methods** (dispatch in `crates/pa-daemon/src/a2a/server.rs`): `SendMessage`, `SendStreamingMessage`, `GetTask`, `ListTasks`, `CancelTask`, `SubscribeToTask`.
- **Explicitly unsupported (named in dispatch, answered with a protocol error):** `CreateTaskPushNotificationConfig`, `GetTaskPushNotificationConfig`, `ListTaskPushNotificationConfigs`, `DeleteTaskPushNotificationConfig` (PushNotificationNotSupported), `GetExtendedAgentCard` (UnsupportedOperation). Card capabilities likewise declare `pushNotifications: false`, `extendedAgentCard: false`, `streaming: true`.

---

## 4. Skills — count: 17

- **Location:** top-level `skills/` directory; a repo-wide `find -name SKILL.md` (excluding `.git`) returns exactly these 17 files and no others.
- **Format:** Agent Skills standard — one directory per skill containing `SKILL.md` with YAML frontmatter (`name`, `description`) + markdown body; loader is `crates/pa-core/src/skills/discovery.rs` / `frontmatter.rs`. **Python-backed variant:** the directory also ships `pyproject.toml` + `src/<package>/__init__.py`, installing a callable package into the persistent kernel. **Markdown-only variant:** `SKILL.md` only, optionally with `references/`.
- **Prior-record check:** all 13 skills named in the prior (Python-build) record are present — `agent-message`, `agent-observe`, `attach-image`, `compact`, `edit`, `factory`, `goal`, `mcp`, `prime-intellect`, `refine`, `rlm-heartbeat`, `skill-creator`, `websearch`. **4 additional skills exist upstream that were not in that list:** `apply-patch`, `artifact`, `attach-video`, `rlm-review-evidence`. 13 + 4 = 17.

| # | Skill name | Kind | Location | One-line function |
|---|---|---|---|---|
| 1 | `agent-message` | Python | `skills/agent-message/` | Message parent/siblings/direct children via the daemon (`agent_message.send`) |
| 2 | `agent-observe` | Python | `skills/agent-observe/` | Read-only family roster/observation (`agent_observe.*`) |
| 3 | `apply-patch` | Python | `skills/apply-patch/` | Apply a whole Codex/DeepSeek V4A patch with preflight validation |
| 4 | `artifact` | Python | `skills/artifact/` | Publish artifacts to private Hugging Face Spaces (`artifact.publish`) |
| 5 | `attach-image` | Python | `skills/attach-image/` | Load an on-disk image into model context as an attachment |
| 6 | `attach-video` | Python | `skills/attach-video/` | Load an on-disk video clip into model context as an attachment (also ships `tests/`) |
| 7 | `compact` | Python | `skills/compact/` | Check context usage / run compaction from the REPL (`compact.status`/`run`) |
| 8 | `edit` | Python | `skills/edit/` | Replace one exact, unique string in a file (read-guarded) |
| 9 | `factory` | Markdown-only | `skills/factory/` | Run state-machine workflows of child agents via `rlm.factory` / harness factory entries |
| 10 | `goal` | Python | `skills/goal/` | Manage the persistent thread goal (`goal.get`/`create`/`complete`) |
| 11 | `mcp` | Markdown-only | `skills/mcp/` | Use external MCP services generically via the kernel `mcp` module |
| 12 | `prime-intellect` | Markdown + references | `skills/prime-intellect/` (+ `references/compute.md`, `environments.md`, `inference.md`, `sandboxes.md`) | Prime Intellect products via `prime` CLI/SDKs (envs, evals, training, sandboxes, inference, GPU) |
| 13 | `refine` | Python | `skills/refine/` | Trigger continual-harness refinement (`refine.status`/`run`) |
| 14 | `rlm-heartbeat` | Python | `skills/rlm-heartbeat/` | Manage agent-owned RLM heartbeats (`rlm_heartbeat.*`) |
| 15 | `rlm-review-evidence` | Markdown-only | `skills/rlm-review-evidence/` | Opt-in evidence-reporting convention for RLM review/audit of large files/logs |
| 16 | `skill-creator` | Markdown + references | `skills/skill-creator/` (+ `references/python-skills.md`) | Create/validate/install Prime Agent skills |
| 17 | `websearch` | Python | `skills/websearch/` | Web search via the configured provider (Serper / You.com Eco) |

Kind tally: **12 Python-backed** (rows 1–8, 10, 13, 14, 17) + **5 markdown-only** (rows 9, 11, 12, 15, 16) = 17.

Skill ambiguities / gating (flagged, all 17 still counted as shipped definitions):

- **`websearch` is settings/credential-gated** — keyless installs exclude it from sessions (`prompt_guards.rs::settings_gated_bundled_skills`); it ships in source regardless.
- **`factory`'s runtime is opt-in** — `factory.enabled` defaults off (`/factory on` enables); the skill itself is markdown-only because the implementation is the runtime package's `rlm.factory` (§2g).
- **Auth-gated MCP integrations are not extra skills in this tree:** `crates/pa-core/src/mcp/mod.rs::BUILTIN_MCP_CATALOG` contains only `linear` and `notion`; unauthed integrations are excluded from the prompt's skill inventory by generated `-<server>/SKILL.md` paths, but no such directories exist under `skills/` — nothing extra to count.
- **Not skills:** the 3 factory machine seeds `prime-agent-runtime/src/rlm/machines/{builder,pr-manager,review-sweep}/MACHINE.md` are factory machines, not `SKILL.md` skills, and are not counted.
- The repo's own guard test `every_shipped_skill_is_discoverable` (`crates/pa-core/tests/prompt_guards.rs`) asserts the loaded skill set equals the `skills/` directory set name-for-name, corroborating the count of 17.
