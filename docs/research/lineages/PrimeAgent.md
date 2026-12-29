
Grep works for reading. Dependencies per crate:The `_yield` tool was removed mid-task, so this is my final report as plain text.

I did not run any builds, tests or other commands. Every number and claim comes from `grep` and `glob` over `/home/administrator/src/repos/prime-agent`. LOC is the last line number of each file, so tests inside `src/` are included.

## Summary

Prime Agent v0.10.10 (MIT, edition 2021) is an 11-crate Rust workspace plus a Python runtime, `prime-agent-runtime`. Its design is a recursive-language-model (RLM) harness: the model's only built-in tool is `ipython`, a persistent Python REPL. File edits, shell, subagents and MCP all run as Python code inside that kernel. They reach Rust through a JSON-lines `host_request` bridge.

Only two crates are NIF-ready: `pa-agent` (the turn loop) and `pa-factory`. `pa-ai` and `pa-models` look reusable but depend on process-global statics and a tokio context. `pa-core` and `pa-daemon` assume a Python subprocess, a process-per-session supervisor, and on-disk layouts, so they cannot be dropped in. I would write your own session engine on `pa-agent` and port individual pieces from the others.

## Crate map (`Cargo.toml:3-15`, `crates/*/Cargo.toml`)

Each line shows the crate, its workspace dependencies, and LOC (src only unless noted).

| Crate | Depends on | LOC |
|---|---|---|
| `pa-agent` | none (`Cargo.toml:11-16`) | 5,795 |
| `pa-types` | none | ~46 files; only `daemon/*` and `ai/*` measured, about 6.4k in those |
| `pa-factory` | none (serde, toml) | 6,241 |
| `pa-telemetry` | none (reqwest, rustix) | 4,340 |
| `pa-ai` | `pa-types` | 84 files; `models_generated.rs` alone is 4,652, `oauth/*` about 5k |
| `pa-models` | `pa-ai`, `pa-types` | 5,464 (`prime_inference.rs` is 2,207) |
| `pa-core` | `pa-types`, `pa-factory`, `pa-ai`, `pa-models`, `pa-agent`, `pa-telemetry` | 300+ files; `tools` 3,695, `kernel` partial (36 files), `session` about 7.5k |
| `pa-daemon` | `pa-types`, `pa-core`, `pa-agent`, `pa-ai`, `pa-telemetry` | 277 files; `acp/daemon.rs` alone is 5,695 |
| `pa-tui` | `pa-types` | large; not measured |
| `pa-cli` | `pa-types`, `pa-core`, `pa-ai`, `pa-agent`, `pa-daemon`, `pa-tui`, `pa-telemetry`, `pa-factory` | large; not measured. Builds the `prime-agent` binary. |
| `pa-perf` | `pa-types`, `pa-core`, `pa-daemon` | not shipped; `publish = false` |

Edges taken from the manifests:
- `pa-agent` → ∅.
- `pa-ai` → `pa-types`.
- `pa-models` → `pa-ai`, `pa-types`.
- `pa-core` → `pa-agent`, `pa-ai`, `pa-models`, `pa-factory`, `pa-telemetry`, `pa-types`.
- `pa-daemon` → `pa-core`, `pa-agent`, `pa-ai`, `pa-telemetry`, `pa-types`.
- `pa-cli` → `pa-daemon`, `pa-tui`, `pa-core`, `pa-agent`, `pa-ai`, `pa-factory`, `pa-telemetry`, `pa-types`.

The workspace also patches `crossterm` to a vendored copy (`Cargo.toml:20-21`) and sets `unsafe_code = forbid`; `pa-types` is exempt for platform bindings. `AGENTS.md:15-17` states the rule: one owned area per crate, `pa-types` the only shared crate, no cycles.

**`prime-agent-runtime`** is Python (`pyproject.toml:1-22`, package `src/rlm`), not Rust. It depends on `mcp`, `pyjwt`, `opentelemetry-api` and `tyro`. Modules:
- `repl.py`
- `bash.py`
- `harness.py`
- `factory.py`: 7,312+ lines.
- `file_guard.py`
- `board.py`
- `mcp.py` and `mcp_base.py`
- `_winjob.py`
- `machines/{builder,pr-manager,review-sweep}/MACHINE.md`

The `skills/` directory holds Python skills. I did not measure its size.

## Agent turn engine (`pa-agent`)

**Types** (`pa-agent/src/types.rs`):
- `AgentMessage` is an untagged enum of `Standard(Message)` or `Custom(CustomAgentMessage)` (`:359-363`). `Message` is `User`, `Assistant` or `ToolResult` (`:340-344`).
- `AgentTool` is the trait at `:532-562`. Methods: `name`, `description`, `parameters` (a JSON schema `Value`), `prepare_arguments`, `accepts_alias`, `execution_mode`, and `execute(self: Arc<Self>, id, params, AbortSignal, on_update) -> BoxFut<'static, anyhow::Result<AgentToolResult>>`. `Err` means a tool error.
- `AgentToolResult` (`:479`) carries `content`, `details` and `terminate: Option<bool>`.
- `AgentContext` (`:566`) holds the system prompt, messages and tools.
- `ToolExecutionMode` is `Sequential` or `Parallel`; Parallel is the default (`:51-56`).

**Events** (`AgentEvent`, `:574-626`):
- Run and turn: `AgentStart`, `AgentEnd{messages, aborted}`, `TurnStart`, `TurnEnd{message, tool_results}`.
- Messages: `MessageStart`, `MessageUpdate{Arc<..>}`, `MessageEnd`.
- Tools: `ToolExecutionStart`, `ToolExecutionProgress`, `ToolExecutionUpdate`, `ToolExecutionEnd`.

**Streaming** (`stream.rs`):
- `AssistantMessageEvent` is the stream protocol: Start, Text/Thinking/ToolCall start-delta-end, then terminal Done or Error.
- `ModelStream` is a trait at `:195` with `next_event`, `result` and `close`.
- `StreamFn` is an `Arc` closure, `StreamRequestOptions` carries an `AbortSignal` (`:136-148`), and an in-memory `event_stream()` pair sits at `:236`.
- Provider failures are encoded as a terminal `error` event; a `StreamFn` returning `Err` is a run failure.

**Loop** (`agent_loop/`):
- Entry points are `run_agent_loop` and `run_agent_loop_continue` (`entry.rs:15`, `:56`).
- `AgentLoopConfig` (`mod.rs:96-123`) holds the hook closures: `convert_to_llm`, `transform_context`, `get_system_prompt`, `get_api_key`, `should_stop_before_turn`, `should_stop_after_turn`, steering, follow-up and continuation pollers, `before_tool_call`/`after_tool_call`, and `tool_progress`.
- Events go to an `AgentEventSink` that is awaited per event, so ordering is strict (`mod.rs:17`).
- `run_loop` (`run.rs:21`) is an inner loop over `while has_more_tool_calls || pending_messages`, with an outer loop for follow-up and continuation. A stop reason of `Error` or `Aborted` emits `TurnEnd` then `AgentEnd` and returns (`:76-89`).

**Tool dispatch:**
- `tools.rs:42-278`: a sequential and a parallel path. Parallel spawns one `tokio::spawn` per call (`:208`) and emits end events in completion order. Result messages are emitted in source order afterwards. Any single result with `terminate` ends the turn after the whole batch has run (`:274-278`).
- `tool_call.rs:22-110`: preparation covers lookup, `prepare_arguments`, schema validation (`validation.rs:15`, a TypeBox-style JSON-Schema subset with coercion) and the `before_tool_call` hook.
- `tool_call.rs:116-228`: execution races the tool against abort, forwards updates over an mpsc channel to an emitter task, and runs a heartbeat task guarded by `HeartbeatGuard` (`:233`).

**`Agent` facade** (`agent.rs`):
- Steering and follow-up queues with `QueueMode`.
- `subscribe`/`Subscription::unsubscribe`.
- `prompt` (`:1294`), `continue_run` (`:1370`), `abort` (`:1220`), `wait_for_idle`, `reserve_idle`, and `event_sink`.
- Setters for model, tools, messages and thinking level.
- `AgentContinueError` gives typed busy refusals.

**Cancellation:**
- `AbortSignal` (`abort.rs:40`) is a `tokio::sync::watch<bool>`; `AbortController` is the sender. `race_with_abort` (`:138`) drops the losing future.
- The abort polls are cooperative at every await point (`run.rs:46,50`), and a requested abort wins over a result that is ready in the same poll (test at `:224`).
- `pa-core` has a second, separate signal. Its `ToolDefinition` uses `tokio_util::CancellationToken` (`tool_definition.rs:83`), and the kernel has its own wrapper (`kernel/cancellation.rs:9`). Tool bridging converts between them (`session_engine/tool_bridge.rs`).

## Tool system

- **Single model tool:** `ipython`, built at `pa-core/src/tools/ipython.rs:635` and registered at `session_engine/engine.rs:638`. Parameters are `code` and `stop_cell`, plus a timeout.
- **Definition and bridge:** `ToolDefinition` is at `tools/tool_definition.rs:101`. `ToolDefinitionBridge` and `bridge_tool` adapt it to `AgentTool` (`tool_bridge.rs:16,136`).
- **Injection point:** `SessionEngineConfig.tools: Vec<Arc<dyn AgentTool>>` (`engine.rs:36`) lets a host inject extra Rust tools. This is the main hook for Cosmo.
- **Kernel runtime:** the kernel is `python -m rlm.repl` over protocol version 3 (`kernel/protocol.rs:14`, spec in `prime-agent-runtime/src/rlm/repl.md`). It speaks JSON lines: `execute`, `interrupt`, `host_reply`, `snapshot`, `restore`, `list_names`, `mcp_status`, `bash_activity` and `shutdown` requests. Events include `ready`, `stdout`/`stderr`, `result`, `display`, `host_request` and `done`.
- **Host requests:** the `rlm.*` calls (`spawn`, `create_session`, `collect`, `list_subagents`, `delete_subagent`, `rename`, `progress.note`, `session.messages`, `find_models`) are handled in `session_engine/rlm_host.rs`. `mcp.*`, `compact.run` and `inbox` calls go through the same mechanism.
- **Spawn:** `kernel/manager/startup.rs:206-222` runs `tokio::process::Command::new(python)` with piped stdio and `env_clear().envs(...)`.
- **Snapshot and restore:** the namespace is serialized with dill, with per-variable and total byte caps (`repl.md` snapshot section; `kernel/state_snapshot.rs`).

## Sandboxing

There is **no OS-level sandbox**. I grepped for seccomp, landlock, bwrap and sandbox-exec in `*.rs` and found only test-fixture "sandbox" homes. What exists:
- Environment sanitation:
  - `kernel/python_env.rs` rejects PATH entries inside the opened repo, so a repository cannot hijack interpreter startup.
  - `kernel_spawn_env` clears the environment.
  - The Python home and user site are disabled (`kernel/mod.rs:42-45`).
- Process isolation:
  - `platform/process.rs:27,38` provide `set_new_process_group` and `set_new_session` (setsid, no controlling terminal). `kernel/orphan_journal.rs` and `live_kernels.rs` track orphans.
  - On Windows, `_winjob.py` uses Job Objects.
- `file_guard.py`: a Python `sys.addaudithook` enforces read-before-edit and detects external changes (`:112`).
- A daemon model allowlist (`models/allowlist.rs:35`, enforced in the factory and child spawn paths).
- Protocol hygiene: fd 0 is rebound to `/dev/null` and fds 1 and 2 go through pipes, so model code cannot corrupt framing (`repl.md:8-11`).

## Subagents and RLM

- Python side: `rlm.spawn(...)` and `create_session` (`rlm/__init__.py`; `RLMSpawnHandle`, `RLMChildResult`, `RLMSubagent`).
- Host side: `SupervisorChildSessions` in `pa-daemon/src/rlm_children/{host,lifecycle,registry,run_state,retirement}.rs`. **Each child is a full session in its own worker OS process** (`pa-daemon/src/lib.rs:1-4`: the supervisor spawns one worker process per active session, with restart backoff). The `ChildRecord` settle watcher and an inbox (`session-artifacts/<id>/inbox.jsonl`) carry results back.
- Depth tracking: the config field `rlm_depth` (`engine.rs:61`).
- Factory: `pa-factory` is a pure machine-directory loader, type checker and compiler; `factory.py` runs it and `factory_host.rs` bridges it.
- Heartbeat, cron and goal drivers sit on top: `pa-core/src/{cron,goals,autonomous}`, `goal_driver.rs`, `refinement/`.
- Remote surfaces: `pa-daemon` also serves ACP and A2A HTTP.

## Compaction

- Decision logic is `session_engine/compaction.rs` (constants at `:12-22`):
  - Reserve 16,384 tokens and keep the most recent 20,000.
  - Threshold ratio 0.95 of the context window, plus a combined input-plus-output ceiling that reserves the output budget (`:161-196`).
  - Token estimate is chars/4 anchored on the last real assistant usage (`:229-246`).
- Cut points and preparation are in `compact_session/prepare.rs:61` and `cut_math.rs`, with skip guards in `CompactSkip` (`:13`).
- Execution is `compaction_exec.rs`: summarization request building (`:44`), `complete_summary_call` (`:143`), split-turn handling, and one retry when the summary stops at the length cap. It calls `pa_ai::complete_simple`.
- Trigger arms are in `compaction_arms.rs`. The daemon side adds `auto_compaction.rs`, `compaction_supervision.rs` and `compact_autorefine.rs`.
- The `compact` skill and the `compact.run` host request also exist.

## Persistence

- Sessions are append-only JSONL: the first line is a header, then one `FileEntry` per line (`pa-types/src/session.rs:1-4`). Entry types include message, thinking_level_change, service_tier_change, model_change, compaction, branch_summary, custom, label, session_info, session_state and git_state.
- Format version 3 is `CURRENT_SESSION_VERSION` (`pa-core/src/session/mod.rs:20`). Migrations are at `:258-279`, and context reconstruction at `:302` (`build_session_context`). The tree is a parent chain plus leaf id, with branch summaries.
- Writes use an atomic temp file, fsync and rename (`session/manager/persist.rs:158`). Malformed lines are skipped on parse (`session/mod.rs:118`).
- Other durable state: `settings`, `auth.json` (`auth/storage.rs`), and the kernel snapshot plus manifest.

## NIF embedding assessment

| Crate | Verdict | Why |
|---|---|---|
| `pa-agent` | **Embed as a path/git dependency** | No global statics or process spawning. `tokio::spawn` (needs a runtime context) is used at `agent.rs:1336`, `tool_call.rs:148,296`, `tools.rs:208`. A panicking tool task in the parallel path surfaces as a `JoinError`; the sequential path has no `catch_unwind`. `now_ms` has an `expect` that cannot realistically fire (`lib.rs:26`). |
| `pa-types` | **Embed** (leaf) | Libc and socket2 platform code is irrelevant to Cosmo. `regex` and `tokio` are the only other non-serde dependencies. |
| `pa-factory` | **Embed** (pure, sync, serde/toml) | Optional. |
| `pa-telemetry` | **Skip or stub** | Exposes a global sink; Cosmo has its own telemetry. |
| `pa-ai` | **Embed with care** | Process-global state: `OnceLock` reqwest clients (`utils_inner/http.rs:15-16`), a rustls `LazyLock` config (`tls.rs:11`), a provider registry (`registry.rs:36`), Codex WebSocket session state (`openai_codex_responses/session.rs:38`), a Bedrock credential cache (`bedrock/credential_process.rs:23`), a log sink (`log.rs:48`). Needs a tokio runtime and an explicit rustls provider. It is the only Rust model-provider layer here, so reuse it if Cosmo wants Rust streaming providers; otherwise stay with Cosmo's existing providers. |
| `pa-models` | **Embed only if `pa-ai` is embedded** | Catalog fetch over HTTP with `OnceLock`/mutex caches (`pa-core/models/catalog_chain.rs:25`). |
| `pa-core` | **Rewrite or port selected modules** | A Python subprocess is mandatory for `ipython`. Statics: kernel boot permits, a live-kernel registry, an auth read cache, a command-result cache, a bootstrap in-flight lock. It spawns OS threads with private runtimes at `agent_traces/continuous.rs:424-437` and `auth/provider_oauth.rs:81-87`. It also does venv and uv installs and a package manager. Reusable seams: `compaction.rs`, `compaction_exec.rs`, `compact_session`, the `session` JSONL manager and tree, `skills` and `prompts`, `tool_definition`. |
| `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf` | **Do not embed** | The daemon assumes a process-per-session supervisor, Unix sockets, a wire protocol and ACP/A2A. TUI and CLI are UI. |

Rules for a NIF host, taken from the code:
- **Runtime ownership:** `pa-daemon/src/async_safe_runtime.rs:11-57` shows the pattern. It owns a multi-thread runtime and drops it on a dedicated OS thread, because dropping a runtime from async context panics. Mirror it, and run NIF work as `Runtime::spawn` rather than `block_on` on a BEAM scheduler.
- **Blocking:** the BEAM has no tokio runtime, so any `tokio::spawn` panics unless called inside the runtime. Use dirty-IO schedulers or a message-passing handle.
- **Cancellation:** map the pa-agent `AbortController` to an Erlang-side reference or message.
- **Event stream:** the `AgentEventSink` future could send each event to a BEAM `LocalPid` via `OwnedEnv`.
- **Panics:** rustler converts NIF panics to Erlang exceptions, but panics inside spawned tasks are caught as `JoinError` and never propagate on their own. Add explicit handling.
- **Process spawning:** only `pa-core::kernel` does it. A NIF can avoid it entirely by not using `ipython`.

## What I did not cover

- Exact LOC for `pa-tui`, `pa-cli`, `pa-perf`, most of `pa-core` (about 300 files; only `tools`, `session` and part of `kernel` measured), `pa-daemon` (277 files), and most of `pa-types`, `pa-ai` and `skills/`. The crate totals above are partial where marked.
- Contents of `kernel/manager/*`, `orphan_journal`, `provisioner`, the `harness.py`, `bash.py` and `factory.py` internals, the `refinement/` and `cron/` modules, and the ACP/A2A surfaces beyond their outlines.
- `.github/` CI, `Makefile`, `deny.toml`, `CHANGELOG`, and the `docs/*.md` files.
- Whether `pa-agent` builds cleanly as a standalone path dependency. It has no workspace dependencies in `Cargo.toml`, but I did not verify this.
- `pa-agent`'s `[lints] workspace = true`, which inherits workspace lint settings.
- `AGENTS.md` also lists the crates, the dependency table and further rules, but I read only lines 1-64; the "Crates table" it mentions was not in that range.The `_yield` tool was removed during the session, so this report is delivered as plain text. It repeats my previous message, and I made no further tool calls beyond one no-op grep of `Cargo.toml`. I ran no builds or tests; everything below comes from `grep`/`glob` over `/home/administrator/src/repos/prime-agent`.

## Summary

Prime Agent v0.10.10 (MIT) is an 11-crate Rust workspace plus a Python package, `prime-agent-runtime`. Its design is a recursive-language-model harness: the only built-in model tool is `ipython`, a persistent Python REPL. File edits, shell, subagents and MCP all run as Python in that kernel. They reach Rust through a JSON-lines `host_request` bridge. It has no OS-level sandbox.

- **Embed as path/git dependencies:** `pa-agent` (the turn loop, no workspace dependencies), `pa-types`, `pa-factory`.
- **Embed with care:** `pa-ai` and `pa-models` (process-global statics, tokio and rustls required).
- **Rewrite or port selectively:** `pa-core`.
- **Do not embed:** `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf`.

## Crate map

Manifests are at `crates/*/Cargo.toml`; workspace members are listed at `Cargo.toml:3-15`.

| Crate | Depends on | LOC |
|---|---|---|
| `pa-agent` | none | 5,795 |
| `pa-types` | none (libc, socket2, regex, tokio) | 46 files; `daemon/*` plus `ai/*` ≈ 6.4k measured |
| `pa-factory` | none | 6,241 |
| `pa-telemetry` | none | 4,340 |
| `pa-ai` | `pa-types` | 84 files; `models_generated.rs` is 4,652 |
| `pa-models` | `pa-ai`, `pa-types` | 5,464 |
| `pa-core` | `pa-agent`, `pa-ai`, `pa-models`, `pa-factory`, `pa-telemetry`, `pa-types` | about 300 files; `tools` 3,695, `session` about 7.5k |
| `pa-daemon` | `pa-core`, `pa-agent`, `pa-ai`, `pa-telemetry`, `pa-types` | 277 files; `acp/daemon.rs` alone is 5,695 |
| `pa-tui` | `pa-types` | not measured |
| `pa-cli` | all of the above | not measured; builds the `prime-agent` binary |
| `pa-perf` | `pa-types`, `pa-core`, `pa-daemon` | not shipped |

`prime-agent-runtime` is Python: `pyproject.toml:1-22`, package `src/rlm` (`repl.py`, `bash.py`, `harness.py`, `factory.py`, `file_guard.py`, `_winjob.py`). The workspace patches crossterm to a vendored copy (`Cargo.toml:20-21`). `AGENTS.md:15` states the rule: one owned area per crate, `pa-types` the only shared crate, no cycles.

## Turn engine (`pa-agent`)

- **Message types:** `AgentMessage` is `Standard(Message)` or `Custom`, `types.rs:359`. `Message` is User, Assistant or ToolResult, `types.rs:340`.
- **Tool trait:** `AgentTool` is at `types.rs:532-562`. Its `execute` takes `Arc<Self>, id, params, AbortSignal, on_update` and returns `BoxFut<anyhow::Result<AgentToolResult>>`. `AgentToolResult.terminate` ends the turn.
- **Execution mode:** `ToolExecutionMode` is Sequential or Parallel, with Parallel the default (`:51`).
- **Events:** `AgentEvent`, `types.rs:574-626`:
  - Run: AgentStart, AgentEnd{aborted}
  - Turn: TurnStart, TurnEnd
  - Message: MessageStart/Update/End
  - Tool: ToolExecutionStart/Progress/Update/End
- **Stream:** `ModelStream` is a trait at `stream.rs:195`. The stream protocol is `AssistantMessageEvent`. Provider failures arrive as a terminal `error` event.
- **Loop config:** `AgentLoopConfig` at `agent_loop/mod.rs:96` holds the hooks.
  - The event sink is awaited per event, so ordering is strict.
  - The loop is `run_loop` at `run.rs:21`, entered via `run_agent_loop` at `entry.rs:15`.
- **Tool dispatch:** `tools.rs:42-278`.
  - Parallel mode spawns one task per call (`:208`) and emits end events in completion order.
  - Result messages are emitted afterwards in source order.
  - Any single result with `terminate` ends the turn after the whole batch runs (`:274`).
- **Single call:** `tool_call.rs:22-228` covers arg preparation, schema validation (`validation.rs:15`), before/after hooks, abort racing, and a heartbeat guard (`:233`).
- **`Agent` facade:** `agent.rs`. Steering and follow-up queues, `subscribe`, `prompt` (`:1294`), `continue_run` (`:1370`), `abort` (`:1220`), `wait_for_idle`, `reserve_idle`.
- **Cancellation:** `AbortSignal` is a `tokio::sync::watch` (`abort.rs:40`). `race_with_abort` (`:138`) drops the losing future. An abort that is already requested wins over a result ready in the same poll.
- **Second signal type:** `pa-core` uses a separate `CancellationToken` (`tool_definition.rs:83`, `kernel/cancellation.rs:9`), bridged in `tool_bridge.rs`.

## Tool system

- **Only built-in tool:** `ipython` (`tools/ipython.rs:635`, registered at `session_engine/engine.rs:638`). Parameters are `code` and `stop_cell`.
- **Definition:** `ToolDefinition` at `tool_definition.rs:101`, adapted to `AgentTool` by `bridge_tool` (`tool_bridge.rs:136`).
- **Injection point for Cosmo:** `SessionEngineConfig.tools: Vec<Arc<dyn AgentTool>>` (`engine.rs:36`).
- **Kernel:** `python -m rlm.repl`, protocol version 3 (`kernel/protocol.rs:14`). The spec is `prime-agent-runtime/src/rlm/repl.md`.
  - Requests: execute, interrupt, host_reply, snapshot, restore, list_names, mcp_status, bash_activity, shutdown.
  - Events: ready, stdout/stderr, result, display, host_request, done.
- **Spawn:** `kernel/manager/startup.rs:206-222` uses `tokio::process::Command` with piped stdio and `env_clear`.
- **Namespace snapshot:** serialized with dill.
- **Host requests:** `rlm.*` is handled in `session_engine/rlm_host.rs`; `mcp.*` and `compact.run` use the same mechanism.

## Sandboxing

There is no seccomp, landlock or bwrap. I grepped `*.rs` for these and the only "sandbox" hits were test fixtures. The protections that exist:
- PATH and env sanitising against repo hijack of interpreter startup (`kernel/python_env.rs`, `kernel/mod.rs:42`).
- setsid and process groups (`platform/process.rs:27,38`) and Windows Job Objects (`_winjob.py`).
- A read-before-edit audit hook (`file_guard.py:112`).
- The daemon model allowlist (`models/allowlist.rs:35`).
- fd isolation of the protocol channel (`repl.md:8-11`).

## Subagents and RLM

- **Python API:** `rlm.spawn`, `create_session`, `collect`, `list_subagents`.
- **Host side:** `pa-daemon/src/rlm_children/{host,lifecycle,registry,run_state,retirement}.rs`.
- **One OS worker process per session, children included** (`pa-daemon/src/lib.rs:1-4`). Restart backoff and a durable inbox sit on top.
- **Depth tracking:** the `rlm_depth` config field.
- **Other surfaces:**
  - Factory, via `pa-factory` plus `factory.py`.
  - Goal, cron and heartbeat drivers.
  - ACP and A2A servers in `pa-daemon`.

## Compaction

- **Decision logic:** `session_engine/compaction.rs:12-246`.
  - Reserve 16,384 tokens, keep the most recent 20,000.
  - Trigger threshold is 0.95 of the context window, with a combined input-plus-output ceiling.
  - Token estimate is chars/4, anchored on real usage.
- **Preparation:** `compact_session/prepare.rs:61`. Skip guards are `CompactSkip` (`:13`).
- **Execution:** `compaction_exec.rs`. Includes split-turn handling and one length-cap retry. It calls `pa_ai::complete_simple`.
- **Triggers:** `compaction_arms.rs` and the daemon's `auto_compaction.rs`.

## Persistence

- **Format:** append-only JSONL, header line then entries, entry types listed at `pa-types/src/session.rs:1-300`. Format version 3 (`session/mod.rs:20`), with migrations at `:258`.
- **Context rebuild:** `build_session_context` (`session/mod.rs:302`) rebuilds from a parent chain and leaf, summary-first when a compaction is on the path.
- **Atomic write:** temp file, fsync and rename (`session/manager/persist.rs:158`).

## NIF embedding assessment

| Crate | Verdict |
|---|---|
| `pa-agent` | **Embed.** Needs tokio runtime context: `tokio::spawn` at `agent.rs:1336`, `tool_call.rs:148,296`, `tools.rs:208`. No global state, no process spawning. Sequential tool path has no `catch_unwind`, and a parallel panic becomes a `JoinError`. |
| `pa-types`, `pa-factory` | **Embed.** Pure. |
| `pa-telemetry` | **Skip.** Global sink. |
| `pa-ai` | **Embed with care.** Global statics in `utils_inner/http.rs:15-16`, `utils_inner/tls.rs:11`, `registry.rs:36`, `openai_codex_responses/session.rs:38`, `bedrock/credential_process.rs:23`, `utils_inner/log.rs:48`. Needs an explicit rustls provider (`ring`). |
| `pa-models` | **Only with `pa-ai`.** `catalog_chain.rs:25` is a global cache. |
| `pa-core` | **Port selectively.** Kernel needs Python and venv/uv bootstrap. Statics at `kernel/provisioner.rs:52`, `kernel/live_kernels.rs:13`, `auth/storage.rs:157,221`, `auth/resolve_config_value.rs:9`. Private-runtime threads at `agent_traces/continuous.rs:424-437` and `auth/provider_oauth.rs:81-87`. Reusable seams: compaction, session JSONL manager and tree, skills and prompts, tool definition. |
| `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf` | **Do not embed.** |

Runtime ownership pattern to copy: `pa-daemon/src/async_safe_runtime.rs:11-57`. It owns a runtime and drops it on a dedicated OS thread, because dropping a runtime from async context panics. In a NIF:
- Never call `block_on` on a BEAM scheduler.
- Run work on a private runtime and send events back to a `LocalPid` via `OwnedEnv`.
- Map `AbortController` to an Erlang-side handle.
- Catch panics in spawned tasks explicitly.

## Not covered

- LOC for `pa-tui`, `pa-cli` and `pa-perf`, most of `pa-core` (about 300 files; only `tools`, `session` and part of `kernel` measured), `pa-daemon` (277 files; `acp/`, `a2a/` and a few top-level files measured), and most of `pa-types`, `pa-ai` and `skills/`.
- Internals of `kernel/manager/*`, `orphan_journal`, `provisioner`, `harness.py`, `bash.py`, `factory.py`, `refinement/`, `cron/`, and the ACP and A2A servers beyond outlines.
- CI workflows, `Makefile`, `deny.toml`, `CHANGELOG` and `docs/*.md`.
- Whether `pa-agent` builds standalone outside the workspace. Its manifest shows no workspace dependencies, but `[lints] workspace = true` inherits workspace lint settings.
- `AGENTS.md`: I read only lines 1-64; the "Crates table" it mentions was not in that range.`AGENTS.md:15` points to a "Crates table below" that does not exist in the file; the dependency graph here comes from the manifests instead. This is the final report for the prime-agent assignment, delivered as plain text because the `_yield` tool was removed mid-session. Everything comes from `grep`/`glob` over `/home/administrator/src/repos/prime-agent`; I ran no builds, tests or other commands.

## Summary

Prime Agent v0.10.10 (MIT) is an 11-crate Rust workspace plus a Python package, `prime-agent-runtime`. It is a recursive-language-model harness: the only built-in model tool is `ipython`, a persistent Python REPL. File edits, shell, subagents and MCP all run as Python inside that kernel and reach Rust through a JSON-lines `host_request` bridge. There is no OS-level sandbox.

For a Cosmo NIF:
- **Embed as path or git dependencies:** `pa-agent` (the turn loop), `pa-types`, `pa-factory`.
- **Embed with care:** `pa-ai` and `pa-models`, which hold process-global statics and need tokio plus an explicit rustls provider.
- **Rewrite or port selectively:** `pa-core`.
- **Do not embed:** `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf`.

## Crate map

Manifests are at `crates/*/Cargo.toml`; workspace members are listed at `Cargo.toml:3-15`.

| Crate | Workspace dependencies | LOC |
|---|---|---|
| `pa-agent` | none (`pa-agent/Cargo.toml:11-16`) | 5,795 |
| `pa-types` | none | 46 files; `daemon/*` and `ai/*` measured at about 6.4k |
| `pa-factory` | none | 6,241 |
| `pa-telemetry` | none | 4,340 |
| `pa-ai` | `pa-types` | 84 files; `models_generated.rs` is 4,652 |
| `pa-models` | `pa-ai`, `pa-types` | 5,464 |
| `pa-core` | `pa-agent`, `pa-ai`, `pa-models`, `pa-factory`, `pa-telemetry`, `pa-types` | about 300 files; `tools` 3,695, `session` about 7.5k |
| `pa-daemon` | `pa-core`, `pa-agent`, `pa-ai`, `pa-telemetry`, `pa-types` | 277 files; `acp/daemon.rs` alone is 5,695 |
| `pa-tui` | `pa-types` | not measured |
| `pa-cli` | all of the above except `pa-models` and `pa-perf` | not measured; builds the `prime-agent` binary |
| `pa-perf` | `pa-types`, `pa-core`, `pa-daemon` | not shipped (`publish = false`) |

`prime-agent-runtime` is Python (`pyproject.toml:1-22`, package `src/rlm`). Its modules are `repl.py`, `bash.py`, `harness.py`, `factory.py` (7,312+ lines), `file_guard.py`, `board.py`, `mcp.py` and `_winjob.py`. Crossterm is patched to a vendored copy (`Cargo.toml:20-21`).

## Turn engine (`pa-agent`)

- **Messages:** `AgentMessage` is `Standard(Message)` or `Custom` (`types.rs:359`). `Message` is User, Assistant or ToolResult (`:340`).
- **Tool trait:** `AgentTool` at `types.rs:532-562`. `execute(self: Arc<Self>, id, params, AbortSignal, on_update)` returns `BoxFut<anyhow::Result<AgentToolResult>>`. `AgentToolResult.terminate` ends the turn.
- **Execution mode:** `ToolExecutionMode` is Sequential or Parallel, Parallel by default (`:51`).
- **Events:** `AgentEvent` at `types.rs:574-626`: AgentStart, AgentEnd{aborted}, TurnStart, TurnEnd, MessageStart/Update/End, ToolExecutionStart/Progress/Update/End.
- **Streaming:** `ModelStream` trait (`stream.rs:195`). `AssistantMessageEvent` is the stream protocol. Provider failures arrive as a terminal `error` event.
- **Loop config:** `AgentLoopConfig` (`agent_loop/mod.rs:96-123`) holds the hooks:
  - `convert_to_llm`, `transform_context`, `get_system_prompt`
  - `get_api_key`
  - `should_stop_before_turn` and `should_stop_after_turn`
  - steering, follow-up and continuation pollers
  - `before_tool_call` and `after_tool_call`
  - `tool_progress`
- **Entry points:** `run_agent_loop` and `run_agent_loop_continue` (`entry.rs:15,56`). The loop itself is `run_loop` (`run.rs:21`). The event sink is awaited per event, so ordering is strict (`mod.rs:17`).
- **Tool dispatch** (`tools.rs:42-278`):
  - Parallel mode spawns one task per call (`:208`).
  - Tool end events go out in completion order; result messages afterwards in source order.
  - Any single result with `terminate` ends the turn after the whole batch runs (`:274`).
- **Single call** (`tool_call.rs:22-228`): argument preparation, schema validation (`validation.rs:15`), hooks, abort racing, a heartbeat task guarded by `HeartbeatGuard` (`:233`).
- **`Agent` facade** (`agent.rs`): steering and follow-up queues, `subscribe`, `prompt` (`:1294`), `continue_run` (`:1370`), `abort` (`:1220`), `wait_for_idle`, `reserve_idle`, and a typed `AgentContinueError` for busy refusals.
- **Cancellation:** `AbortSignal` is a `tokio::sync::watch` (`abort.rs:40`). `race_with_abort` (`:138`) drops the losing future. An abort already requested wins over a result ready in the same poll.
- **Second signal type:** `pa-core` uses a different one, a `tokio_util` `CancellationToken` (`tool_definition.rs:83`, `kernel/cancellation.rs:9`), bridged in `tool_bridge.rs`.

## Tool system

- **Only built-in model tool:** `ipython` (`tools/ipython.rs:635`, registered at `session_engine/engine.rs:638`).
- **Bridging:** `ToolDefinition` (`tool_definition.rs:101`) is adapted to `AgentTool` by `bridge_tool` (`tool_bridge.rs:136`).
- **Injection point for Cosmo:** `SessionEngineConfig.tools: Vec<Arc<dyn AgentTool>>` (`engine.rs:36`).
- **Kernel:** `python -m rlm.repl`, protocol version 3 (`kernel/protocol.rs:14`; spec in `prime-agent-runtime/src/rlm/repl.md`).
  - Requests: execute, interrupt, host_reply, snapshot, restore, list_names, mcp_status, bash_activity, shutdown.
  - Events: ready, stdout/stderr, result, display, host_request, done.
- **Spawn:** `kernel/manager/startup.rs:206-222` uses `tokio::process::Command` with piped stdio and `env_clear`.
- **Namespace snapshots** are serialized with dill.
- **Host requests:** `rlm.*` calls are handled in `session_engine/rlm_host.rs`; `mcp.*` and `compact.run` use the same bridge.

## Sandboxing

There is no seccomp, landlock or bwrap; the only "sandbox" hits in `*.rs` are test fixtures. What exists:
- Environment sanitising against repo hijack of interpreter startup (`kernel/python_env.rs`, `kernel/mod.rs:42`).
- `setsid` and process groups (`platform/process.rs:27,38`), and Windows Job Objects (`_winjob.py`).
- A read-before-edit audit hook in Python (`file_guard.py:112`).
- The daemon model allowlist (`models/allowlist.rs:35`).
- fd isolation of the protocol channel (`repl.md:8-11`).

## Subagents and RLM

- **Python side:** `rlm.spawn`, `create_session`, `collect` and `list_subagents` (`rlm/__init__.py`).
- **Host side:** `pa-daemon/src/rlm_children/{host,lifecycle,registry,run_state,retirement}.rs`.
- **Every session, children included, runs in its own worker OS process** (`pa-daemon/src/lib.rs:1-4`).
- **Durable inbox and depth:**
  - Results come back through a durable inbox.
  - `rlm_depth` tracks nesting (`engine.rs:61`).
- **Other surfaces:**
  - Factory machines: `pa-factory` plus `factory.py`.
  - Goal, cron and heartbeat drivers.
  - ACP and A2A servers in `pa-daemon`.

## Compaction

- **Decision logic:** `session_engine/compaction.rs:12-246`.
  - Reserve 16,384 tokens and keep the most recent 20,000.
  - Trigger at 0.95 of the context window, with a combined input-plus-output ceiling.
  - Token estimate is chars/4 anchored on real usage.
- **Preparation:** `compact_session/prepare.rs:61`, with skip guards in `CompactSkip` (`:13`).
- **Execution:** `compaction_exec.rs`. It handles split turns and retries once when the summary hits the length cap. It calls `pa_ai::complete_simple`.
- **Triggers:** `compaction_arms.rs` and the daemon's `auto_compaction.rs`.

## Persistence

- **Format:** append-only JSONL, a header line then one entry per line (`pa-types/src/session.rs:1-300`). Version 3 (`session/mod.rs:20`), with migrations at `:258`. The tree is a parent chain plus a leaf id; context is rebuilt by `build_session_context` (`:302`).
- **Writes:** atomic temp file, fsync, rename (`session/manager/persist.rs:158`).

## NIF embedding assessment

| Crate | Verdict |
|---|---|
| `pa-agent` | **Embed.** No global statics, no process spawning. It needs a tokio runtime context because of `tokio::spawn` at `agent.rs:1336`, `tool_call.rs:148,296` and `tools.rs:208`. A panic in a parallel tool task surfaces as a `JoinError`; the sequential path has no `catch_unwind`. |
| `pa-types`, `pa-factory` | **Embed.** Pure code. |
| `pa-telemetry` | **Skip.** Global sink. |
| `pa-ai` | **Embed with care.** Global state in `utils_inner/http.rs:15-16`, `tls.rs:11`, `registry.rs:36`, `openai_codex_responses/session.rs:38`, `bedrock/credential_process.rs:23`, `log.rs:48`. Needs an explicit rustls provider. |
| `pa-models` | **Only together with `pa-ai`.** The global cache is `pa-core/models/catalog_chain.rs:25`. |
| `pa-core` | **Port selectively.** The kernel requires Python and a venv/uv bootstrap. Statics: `kernel/provisioner.rs:52`, `kernel/live_kernels.rs:13`, `auth/storage.rs:157,221`, `auth/resolve_config_value.rs:9`. It starts OS threads with private runtimes at `agent_traces/continuous.rs:424-437` and `auth/provider_oauth.rs:81-87`. Reusable parts: compaction, session JSONL manager and tree, skills and prompts, tool definition. |
| `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf` | **Do not embed.** |

For runtime ownership, copy `pa-daemon/src/async_safe_runtime.rs:11-57`: it owns a runtime and drops it on a dedicated OS thread, because dropping a runtime from async context panics. In a NIF:
- Never `block_on` on a BEAM scheduler.
- Run the work on a private runtime and send events back to a `LocalPid` via `OwnedEnv`.
- Map `AbortController` to an Erlang-side handle.
- Catch panics in spawned tasks explicitly.

## Not covered

- LOC for `pa-tui`, `pa-cli`, `pa-perf`, most of `pa-core` (only `tools`, `session` and part of `kernel` measured), most of `pa-daemon`, and most of `pa-types`, `pa-ai` and `skills/`.
- Internals of `kernel/manager/*`, `orphan_journal`, `provisioner`, `harness.py`, `bash.py`, `factory.py`, `refinement/`, `cron/`, and the ACP and A2A servers beyond outlines.
- CI workflows, `Makefile`, `deny.toml`, `CHANGELOG` and `docs/*.md`.
- Whether `pa-agent` builds standalone outside the workspace; its manifest shows no workspace dependencies but I did not verify a build.I could not submit this through `yield`: the tool was withdrawn mid-session, and every other tool call I tried (`status`, `exec`, `report_issue`) was refused or denied. This is the final report as plain text. It rests entirely on `grep`/`glob` reads of `/home/administrator/src/repos/prime-agent`; I ran no builds or tests.

## Summary

Prime Agent v0.10.10 (MIT) is an 11-crate Rust workspace plus a Python package, `prime-agent-runtime`. Its only built-in model tool is `ipython`, a persistent Python REPL. File edits, shell, subagents and MCP all run as Python in that kernel and reach Rust over a JSON-lines `host_request` bridge. There is no OS-level sandbox.

For a Cosmo NIF:
- **Embed as path or git dependencies:** `pa-agent` (the turn loop), `pa-types`, `pa-factory`.
- **Embed with care:** `pa-ai` and `pa-models` (process-global statics, need tokio and an explicit rustls provider).
- **Port selectively or rewrite:** `pa-core`.
- **Do not embed:** `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf`.

## Crate map

Manifests are at `crates/*/Cargo.toml`; workspace members are at `Cargo.toml:3-15`.

| Crate | Workspace dependencies | LOC |
|---|---|---|
| `pa-agent` | none | 5,795 |
| `pa-types` | none | 46 files; `daemon/*` and `ai/*` ≈ 6.4k measured |
| `pa-factory` | none | 6,241 |
| `pa-telemetry` | none | 4,340 |
| `pa-ai` | `pa-types` | 84 files; `models_generated.rs` is 4,652 |
| `pa-models` | `pa-ai`, `pa-types` | 5,464 |
| `pa-core` | `pa-agent`, `pa-ai`, `pa-models`, `pa-factory`, `pa-telemetry`, `pa-types` | about 300 files; `tools` 3,695, `session` about 7.5k |
| `pa-daemon` | `pa-core`, `pa-agent`, `pa-ai`, `pa-telemetry`, `pa-types` | 277 files; `acp/daemon.rs` alone is 5,695 |
| `pa-tui` | `pa-types` | not measured |
| `pa-cli` | all of the above except `pa-models` and `pa-perf` | not measured; builds the `prime-agent` binary |
| `pa-perf` | `pa-types`, `pa-core`, `pa-daemon` | not shipped (`publish = false`) |

`AGENTS.md:15` points to a "Crates table below" that is not in the file, so the graph above comes from the manifests.

`prime-agent-runtime` is Python (`pyproject.toml:1-22`, package `src/rlm`). Its modules are `repl.py`, `bash.py`, `harness.py`, `factory.py`, `file_guard.py`, `board.py`, `mcp.py` and `_winjob.py`.

## Turn engine (`pa-agent`)

- **Messages:** `AgentMessage` is `Standard(Message)` or `Custom` (`types.rs:359`).
- **Tool trait:** `AgentTool` at `types.rs:532-562`. `execute(self: Arc<Self>, id, params, AbortSignal, on_update)` returns `BoxFut<anyhow::Result<AgentToolResult>>`. `AgentToolResult.terminate` ends the turn.
- **Execution mode:** `ToolExecutionMode` is Sequential or Parallel; Parallel is the default (`:51`).
- **Events:** `AgentEvent` at `types.rs:574-626`.
  - Run: AgentStart and AgentEnd{aborted}.
  - Turn: TurnStart and TurnEnd.
  - Message: MessageStart, MessageUpdate, MessageEnd.
  - Tool: ToolExecutionStart, Progress, Update, End.
- **Streaming:** `ModelStream` is a trait (`stream.rs:195`). Provider failures arrive as a terminal `error` event.
- **Loop config:** `AgentLoopConfig` (`agent_loop/mod.rs:96-123`) holds the hooks: `convert_to_llm`, `transform_context`, `get_system_prompt`, `get_api_key`, `should_stop_before_turn`, `should_stop_after_turn`, steering and follow-up and continuation pollers, `before_tool_call`/`after_tool_call`, `tool_progress`.
- **Entry points:** `run_agent_loop` and `run_agent_loop_continue` (`entry.rs:15,56`); the loop is `run_loop` (`run.rs:21`). The event sink is awaited per event, so ordering is strict (`mod.rs:17`).
- **Tool dispatch** (`tools.rs:42-278`):
  - Parallel mode spawns one task per call (`:208`).
  - End events go out in completion order, result messages afterwards in source order.
  - Any single result with `terminate` ends the turn after the whole batch (`:274`).
- **Single call** (`tool_call.rs:22-228`): preparation, schema validation (`validation.rs:15`), hooks, abort racing, and a heartbeat task guarded by `HeartbeatGuard` (`:233`).
- **`Agent` facade** (`agent.rs`): queues, `subscribe`, `prompt` (`:1294`), `continue_run` (`:1370`), `abort` (`:1220`), `wait_for_idle`, `reserve_idle`.
- **Cancellation:** `AbortSignal` is a `tokio::sync::watch` (`abort.rs:40`). `race_with_abort` (`:138`) drops the losing future. An abort already requested wins over a result ready in the same poll.
- **Second signal type:** `pa-core` uses a different `CancellationToken` (`tool_definition.rs:83`, `kernel/cancellation.rs:9`), bridged in `tool_bridge.rs`.

## Tool system

- **Only built-in tool:** `ipython` (`tools/ipython.rs:635`, registered at `session_engine/engine.rs:638`).
- **Definition and bridge:** `ToolDefinition` (`tool_definition.rs:101`) adapts to `AgentTool` through `bridge_tool` (`tool_bridge.rs:136`).
- **Cosmo injection point:** `SessionEngineConfig.tools: Vec<Arc<dyn AgentTool>>` (`engine.rs:36`).
- **Kernel:** `python -m rlm.repl`, protocol version 3 (`kernel/protocol.rs:14`; spec in `prime-agent-runtime/src/rlm/repl.md`).
  - Requests: execute, interrupt, host_reply, snapshot, restore, list_names, mcp_status, bash_activity, shutdown.
  - Events: ready, stdout/stderr, result, display, host_request, done.
- **Spawn:** `kernel/manager/startup.rs:206-222` uses `tokio::process::Command` with piped stdio and `env_clear`.
- **Host requests:** the `rlm.*` calls are handled in `session_engine/rlm_host.rs`; `mcp.*` and `compact.run` use the same bridge.

## Sandboxing

There is no seccomp, landlock or bwrap; the only "sandbox" hits in `*.rs` are test fixtures. What exists:
- Environment sanitising against repo hijack of interpreter startup (`kernel/python_env.rs`, `kernel/mod.rs:42`).
- `setsid` and process groups (`platform/process.rs:27,38`), and Windows Job Objects (`_winjob.py`).
- A read-before-edit audit hook (`file_guard.py:112`).
- The daemon model allowlist (`models/allowlist.rs:35`).
- fd isolation of the protocol channel (`repl.md:8-11`).

## Subagents and RLM

- **Python API:** `rlm.spawn`, `create_session`, `collect`, `list_subagents` (`rlm/__init__.py`).
- **Host side:** `pa-daemon/src/rlm_children/{host,lifecycle,registry,run_state,retirement}.rs`.
- **Every session, children included, runs in its own worker OS process** (`pa-daemon/src/lib.rs:1-4`). Results return through a durable inbox, and `rlm_depth` tracks nesting (`engine.rs:61`).
- **Related surfaces:** factory machines (`pa-factory` plus `factory.py`), goal/cron/heartbeat drivers, and ACP and A2A servers in `pa-daemon`.

## Compaction

- **Decision logic:** `session_engine/compaction.rs:12-246`.
  - Reserve 16,384 tokens, keep the most recent 20,000.
  - Trigger at 0.95 of the context window, plus a combined input-and-output ceiling.
  - Token estimate is chars/4 anchored on real usage.
- **Preparation:** `compact_session/prepare.rs:61`, skip guards in `CompactSkip` (`:13`).
- **Execution:** `compaction_exec.rs`. Handles split turns and retries once when the summary hits the length cap. Calls `pa_ai::complete_simple`.
- **Triggers:** `compaction_arms.rs` and the daemon's `auto_compaction.rs`.

## Persistence

- Sessions are append-only JSONL: a header line, then entries (`pa-types/src/session.rs:1-300`).
- Format version 3 (`session/mod.rs:20`), migrations at `:258`.
- The tree is a parent chain plus a leaf id, rebuilt by `build_session_context` (`:302`).
- Writes are atomic: temp file, fsync, rename (`session/manager/persist.rs:158`).

## NIF embedding assessment

| Crate | Verdict |
|---|---|
| `pa-agent` | **Embed.** No global statics, no process spawning. Needs a tokio runtime context because of `tokio::spawn` at `agent.rs:1336`, `tool_call.rs:148,296`, `tools.rs:208`. A panic in a parallel tool task surfaces as a `JoinError`; the sequential path has no `catch_unwind`. |
| `pa-types`, `pa-factory` | **Embed.** Pure code. |
| `pa-telemetry` | **Skip.** Global sink. |
| `pa-ai` | **Embed with care.** Global state at `utils_inner/http.rs:15-16`, `tls.rs:11`, `registry.rs:36`, `openai_codex_responses/session.rs:38`, `bedrock/credential_process.rs:23`, `log.rs:48`. Needs an explicit rustls provider. |
| `pa-models` | **Only together with `pa-ai`.** Global cache at `pa-core/models/catalog_chain.rs:25`. |
| `pa-core` | **Port selectively.** The kernel needs Python and a venv/uv bootstrap. Statics: `kernel/provisioner.rs:52`, `kernel/live_kernels.rs:13`, `auth/storage.rs:157,221`, `auth/resolve_config_value.rs:9`. It starts OS threads with private runtimes at `agent_traces/continuous.rs:424-437` and `auth/provider_oauth.rs:81-87`. Reusable: compaction, the session JSONL manager and tree, skills and prompts, the tool definition. |
| `pa-daemon`, `pa-tui`, `pa-cli`, `pa-perf` | **Do not embed.** |

Copy the runtime-ownership pattern from `pa-daemon/src/async_safe_runtime.rs:11-57`, which owns a runtime and drops it on a dedicated OS thread because dropping a runtime from async context panics. In a NIF:
- Never `block_on` on a BEAM scheduler.
- Run the work on a private runtime and send events back to a `LocalPid` via `OwnedEnv`.
- Map `AbortController` to an Erlang-side handle.
- Catch panics in spawned tasks explicitly.

## Not covered

- LOC for `pa-tui`, `pa-cli`, `pa-perf`, most of `pa-core` (only `tools`, `session` and part of `kernel` measured), most of `pa-daemon`, and most of `pa-types`, `pa-ai` and `skills/`.
- Internals of `kernel/manager/*`, `orphan_journal`, `provisioner`, `harness.py`, `bash.py`, `factory.py`, `refinement/`, `cron/`, and the ACP and A2A servers beyond outlines.
- CI workflows, `Makefile`, `deny.toml`, `CHANGELOG` and `docs/*.md`.
- Whether `pa-agent` builds standalone outside the workspace; its manifest shows no workspace dependencies, but I did not verify a build.
