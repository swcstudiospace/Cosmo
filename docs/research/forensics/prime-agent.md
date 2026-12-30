# Forensic report — Prime Agent (Prime Intellect)

Provenance: reviewed checkout `/home/administrator/src/repos/prime-agent`, git commit `1e2bfc6b204c0e788a5d029886ce68ce9935b8fa` (2026-12-24, `fix(rpc): compact long sessions before the next model request (#4658)`), workspace version `0.10.10`.
All source anchors below are relative to that checkout root unless they begin with `cosmo_host/` or `docs/`, which are relative to this Cosmo repo (HEAD `9a3a07cb`, 2026-12-31).
Read-only forensics; every claim is from source or marked `[INFERENCE]`.

---

## 1. Snapshot & architecture

- **Path / commit / stack.** Rust workspace, edition 2021, MIT, version `0.10.10` (`Cargo.toml:1-40`).
- Eleven crates prefixed `pa-`, one owned area each, strict dependency direction, `pa-types` the only shared vocabulary crate (`AGENTS.md:15`, `AGENTS.md:95-117`).
- Workspace lints: `unsafe_code = "forbid"` (`Cargo.toml:69-72`) and a large pedantic clippy set promoted to warnings (`Cargo.toml:74-160`); merge gates are `cargo fmt --check`, `clippy -D warnings`, `cargo test --workspace` (`AGENTS.md:135-141`).
- **Language mix.** Rust for host/daemon/TUI/provider layer/session engine; Python for the model-facing runtime: `prime-agent-runtime/src/rlm/` (~45k lines with tests) — `repl.py` 2043, `bash.py` 2318, `harness.py` 1403, `factory.py` 8112, `mcp.py` 1126, `__init__.py` 1291.
- Python is the RLM kernel, not an FFI library: it speaks a line-delimited JSON protocol with the Rust host (`crates/pa-core/src/kernel/mod.rs:1-5`; `prime-agent-runtime/src/rlm/repl.md:1-11`).
- **Crates and ownership** (`AGENTS.md:95-117`, per-crate `README.md`s):
  - `pa-types` — shared wire/domain types, zero workspace deps (`AGENTS.md:100`).
  - `pa-agent` — provider-independent turn loop; no workspace dependencies (`crates/pa-agent/README.md:1-18`).
  - `pa-ai` — provider trait, per-provider streaming clients (anthropic, openai-completions/responses, azure, google, vertex, mistral, bedrock, openai-codex), model registry, retry/overflow utils; depends only on `pa-types` (`crates/pa-ai/README.md:1-18`).
  - `pa-factory` — declarative machine directory format: loader, type checker, validator, compiler (`crates/pa-factory/README.md:1-65`).
  - `pa-core` — session engine, tools, skills, kernel manager, settings, MCP host side, package manager, refinement/harness state (`crates/pa-core/README.md:1-60`).
  - `pa-daemon` — supervisor (one worker process per active session), worker turn runner, ACP/A2A wire servers (`crates/pa-daemon/README.md:1-40`; `AGENTS.md:121`).
  - `pa-tui` renders from wire types without linking the engine; `pa-cli` is a composition root with no business logic (`AGENTS.md:113-117`).
  - `pa-telemetry` (versioned event schema, sinks), `pa-models` (live catalog transport), `pa-perf` (pty benchmarks, never shipped) (`AGENTS.md:95-111`).
- **Entry points.**
  - `prime-agent` binary: `crates/pa-cli/src/main.rs:1-26` — allocator arena cap, terminal resume token scrubbed from env, worker-identity env strip on non-`worker` invocations, dispatch to `pa_cli::main_with_runtime`.
  - `pa-daemon` binary: `crates/pa-daemon/src/main.rs:9-48` — `supervisor` and `worker` subcommands.
  - Agent loop entry: `run_agent_loop` (`crates/pa-agent/src/agent_loop/entry.rs:15-56`); session assembly: `create_session` (`crates/pa-core/src/session_engine/engine.rs:269`).
- **Process model.**
  - Three tiers: (1) CLI/TUI or headless/rpc/acp/print host client; (2) a supervisor process owning a JSONL Unix socket, spawning **one dedicated OS worker process per active session**, supervising restarts with backoff and persisting worker descriptors so a restarted supervisor adopts live sessions (`crates/pa-daemon/src/supervisor.rs:1-5`; `AGENTS.md:121`); (3) per session a **persistent CPython kernel subprocess** (`python -m rlm.repl`) plus child session workers for `rlm.spawn` (`crates/pa-daemon/src/rlm_children.rs:1-5`).
  - Subagents are real supervised daemon sessions, not in-process threads (`crates/pa-daemon/src/rlm_children.rs:1-5`).
- **Central product abstractions** (README):
  - **Recursive Language Model (RLM)** — context as variables and tools as function calls inside a persistent REPL (`README.md:38`).
  - **Continual Harness** — durable supplemental prompts, memories, skills and subagent specs the agent can refine, local to the session by default (`README.md:39`).
- **Surface contract** (must not change, `AGENTS.md:88-93`):
  - Model-exposed tools: `python_repl` is the only tool registered by the daemon (`crates/pa-daemon/src/agent_engine/lifecycle.rs:1256`; `AGENTS.md:90`); `bash`, `edit`, `python_repl` listed as the tool surface with internal helpers (`AGENTS.md:90`).
  - Kernel API: `rlm.spawn/find_models/collect/list_subagents/delete_subagent/create_session/progress_note`, `rlm.harness` CRUD, `agent_message.send`, `agent_observe`, `compact`, `goal`, `refine`, `attach_image`, skills (`AGENTS.md:91`).
  - System prompt: layered — cache-stable static layer files plus one dynamic tail, harness digest as a separate user message (`AGENTS.md:92`).

## 2. Core agent loop

- **Where it lives.** Crate-pure (`pa-agent`), tool-agnostic: receives an `AgentTool` boundary, emits awaited events to `AgentEventSink`, returns new messages (`crates/pa-agent/src/lib.rs:1-13`; `crates/pa-agent/src/agent_loop/mod.rs:15-18`). The session engine wires it with hooks (`crates/pa-core/src/session_engine/engine.rs:869-932`).
- **Turn walkthrough** (`crates/pa-agent/src/agent_loop/run.rs:21-262`):
  1. `AgentStart`; `start_turn` emits `TurnStart` and optionally calls `refresh_context` to rebuild history from durable storage (`crates/pa-agent/src/agent_loop/mod.rs:132-147`).
  2. Prompt messages are emitted as start/end events and appended (`crates/pa-agent/src/agent_loop/entry.rs:30-44`).
  3. Inner loop `while has_more_tool_calls || !pending_messages.is_empty()` (`run.rs:49`): drain pending steering/follow-up rows, then `stream_assistant_response` (`run.rs:74-75`).
  4. On `StopReason::Error | Aborted`: emit `TurnEnd` + `AgentEnd{aborted}` and return (`run.rs:78-92`).
  5. Tool calls extracted from the assistant message; `execute_tool_calls` runs the batch; results appended to context and new messages (`run.rs:94-114`).
  6. `TurnEnd`, abort check, `should_stop_after_turn` hook raced with the abort signal (`run.rs:116-159`).
  7. Post-turn polling in order: steering (`run.rs:169-196`), follow-up (`run.rs:202-221`), continuation (`run.rs:226-251`); each poll is raced with abort and can end the run.
  8. `should_stop_before_turn` checked before each next turn (`run.rs:34-43`, `160-167`).
- **Message schema.** `crates/pa-agent/src/types.rs` serializes camelCase to match the TS wire format byte-for-byte for session JSONL parity (`types.rs:1-4`).
  - `ThinkingLevel` Off→Max (`types.rs:12-24`); `StopReason` = `stop|length|toolUse|error|aborted` (`types.rs:56-72`).
  - Assistant content blocks `Text | Thinking | ToolCall` with opaque signatures for wire replay (`types.rs:93-143`).
  - `Usage` = input/output/cacheRead/cacheWrite/totalTokens plus dollar cost (`types.rs:145-190`).
  - The loop carries `AgentMessage` (session roles incl. custom rows) and converts to LLM-bound `Message` via `convert_to_llm` at the model-call boundary (`crates/pa-agent/src/lib.rs:1-3`; `crates/pa-core/src/session_engine/messages.rs:497-576`).
- **Streaming.** Model calls are streams (`crates/pa-agent/src/agent_loop/response.rs:14-76`) producing partial-message events; the daemon forwards one `message_update` per provider delta and coalesces broadcasts in a single-slot 50 ms flusher (`crates/pa-daemon/README.md` streaming section).
- **Multi-step tool iteration.** Unbounded at the loop level; termination comes from host policy (`should_stop_after_turn`), a tool result's `terminate: true` (any call in the batch), or abort (`run.rs:45-254`; `crates/pa-agent/src/agent_loop/tools.rs:274-283`).
- `rlm.end_turn()` is the sanctioned terminal call and maps to `terminate: true` (`crates/pa-core/src/prompts/layers/core.md:28`; `crates/pa-core/src/tools/ipython.rs:64-70`).
- **Parallel tool calls.** `ToolExecutionMode { Sequential, Parallel }`, default Parallel (`crates/pa-agent/src/types.rs:52-60`).
  - Dispatch is sequential if config is sequential **or any call in the batch resolves to a tool that declares `Sequential`** (`tools.rs:42-79`).
  - Parallel path: preflight (lookup, `prepare_arguments`, schema validation, `before_tool_call`) runs sequentially; each prepared call is `tokio::spawn`ed; results are awaited in **source order** (`tools.rs:153-245`).
  - `tool_execution_end` is emitted in completion order, result-message events afterwards in source order (`tools.rs:150-152`, `247-252`).
  - Batch terminate rule: `any(terminate == Some(true))` ends the turn, not every call (`tools.rs:274-283`).
- **Single tool-call pipeline** (`crates/pa-agent/src/agent_loop/tool_call.rs`):
  - `prepare_tool_call` (22-51): exact-name then alias lookup (`tools.rs:31-40`), `prepare_arguments`, JSON-schema validation (`validation.rs`), and the `before_tool_call` hook raced with abort (54-104). Any failure becomes an immediate error `AgentToolResult` — the pipeline never returns `Err` for a bad call.
  - `execute_prepared_tool_call` (116-227): races `tool.execute` against the abort signal, streams `on_update` callbacks through an unbounded channel into `ToolExecutionUpdate` events, and runs a heartbeat task emitting `ToolExecutionProgress` on the configurable cadence (default 60 s; `mod.rs:124-126`; `tool_call.rs:289-309`).
  - `HeartbeatGuard` aborts the tick task on normal return, panic, and dropped futures (`tool_call.rs:233-251`).
  - An aborted call yields the model-facing error `"Tool execution aborted"` with `durationMs` details (`tool_call.rs:310-330`).
  - `after_tool_call` finalization (331-390) and result-message events (404-437).
- **Queues, steering, interrupts.**
  - Two explicit queues (`steering_queue`, `follow_up_queue`) with `QueueMode::All | OneAtATime` (default OneAtATime; a single enqueue call's vector is one batch) (`crates/pa-agent/src/agent.rs:22-27`, `149-195`).
  - `steer`/`follow_up` enqueue; `remove_queued_messages` withdraws by predicate (`agent.rs:1107-1201`).
  - `abort()` sets the active run's `AbortController`; `RunEndGuard` guarantees the run slot and `is_streaming` clear on normal exit, panic, or dropped future (`agent.rs:337-372`).
  - An `admission` mutex plus `reserve_idle()` serialize run admission against idle context commits (`agent.rs:1250-1284`); `prompt`/`prompt_and_wait`/`continue_run` are the host-facing entry points (`agent.rs:1308-1445`).
  - Abort checks call `throw_if_aborted_signal` at every loop head; `race_with_abort`/`settle_post_turn` wrap post-turn hooks (`crates/pa-agent/src/agent_loop/abort.rs:11-56`; `run.rs:46,50`).
  - `run_agent_loop_continue` re-issues a turn from existing context without adding a prompt — the retry/compaction-recovery seam (`entry.rs:58-101`).
- **Hook seams are the policy surface** (`crates/pa-agent/src/agent_loop/mod.rs:20-98`): `convert_to_llm`, `refresh_context`, `transform_context`, `get_system_prompt`, `get_api_key`, `should_stop_after_turn`, `should_stop_before_turn`, `get_steering_messages`, `get_follow_up_messages`, `get_continuation_messages`, `before_tool_call`, `after_tool_call`. Only tool preparation converts errors into tool results; all other hook failures bubble as loop errors.

## 3. Context & prompt engineering

- **Layered system prompt with a cache-stable prefix.** `crates/pa-core/src/prompts/mod.rs:1-15`: cached static prefix of human-editable layer files that never varies per session, followed by one dynamic tail.
- `system_prompt_breakdown` (`crates/pa-core/src/prompts/system_prompt.rs:134-267`):
  - Static prefix: a user `--system-prompt` replacement, else `core.md` + `usage.md` + `opinionated.md` from `include_str!` (`crates/pa-core/src/prompts/layers.rs:1-18`) plus optional per-model prompt extras (TOML rule map: `crates/pa-core/src/prompts/layers/model_prompts.toml:1-13`; `model_prompts.rs:1-50`).
  - `cached_prefix_len` is the byte length of the static prefix; tests assert `assembled[..cached_prefix_len]` is byte-identical across differing dynamic inputs and that dynamic markers never leak into the prefix (`system_prompt.rs:171-175`, tests 560-660).
  - Dynamic tail in fixed order: packages → AGENTS.md project context → skills inventory → generic MCP servers → environment (date, cwd, conversation log path, image capability) → session role (recursion depth, daemonless/can_spawn, agent inbox, bash wait contract, cell wait budget) → explicit subagent-effort layer → appended prompt (`system_prompt.rs:177-255`, `297-455`).
- **The prompt is the API documentation.** `crates/pa-core/src/prompts/layers/core.md` (216 lines) is the authoritative contract the model reads:
  - one tool `python_repl` and programmatic tool calling (line 3); harness notices and `<harness_notice>` tags (line 5).
  - bash handle semantics incl. `persistent=True` surviving restarts (9-23); `edit`/`apply_patch` (24-25); `attach_image`/`attach_video` (26-27); `rlm.end_turn` (28); inbox read/count (29-42).
  - subagent tree up to `rlmMaxDepth`, `rlm.spawn`, `spawn_many` (concurrency 8), `create_session`, `find_models`, `list/delete/rename/collect`, `progress_note` (46-82).
  - a2a messaging and tree board with TTL claims/votes (84-93).
  - continual harness memory/prompt/skill/subagent CRUD and refinement (95-157); compaction and 16 MiB variable pruning (159-172); goals (174-180); heartbeats (182-189); artifacts (191-198); MCP (200-210); executable skills (212-216).
- **Instructions / skills loading.**
  - Skills discovered from user (`<agent_dir>/skills`) and project (`<cwd>/.prime/agent/skills`) directories plus explicit paths; first-wins on name collisions with structured diagnostics; each skill is Markdown or a Python package with an import name (`crates/pa-core/src/skills/loader.rs:48-160`; `crates/pa-core/src/skills/mod.rs:65-110`).
  - The prompt inventory is an XML list of name/type/python_import/description/location, emitted only when a file-access tool is active (`skills/mod.rs:209-247`; `prompts/system_prompt.rs:187-200`).
  - Markdown skills are instructions read from disk; Python skills are pre-imported into the kernel as callable programmatic tools (`core.md:214-216`).
- **Project context.** `LoadedResources.agents_files` render under `# Project Context` with path headers (`system_prompt.rs:272-290`); resources resolve through a package manager (user/project/auto-discovered/bundled) with provenance metadata (`crates/pa-core/src/resources/resolution.rs:1-140`).
- **Compaction / summarisation.**
  - Defaults: reserve 16,384 tokens, keep recent 20,000 tokens, threshold 95 % of window (`crates/pa-core/src/session_engine/compaction.rs:12-18`).
  - Effective threshold: max(percentage, retention floor = keep_recent + 2×reserve) capped by `context_window − max_output − max(reserve, 4096)` (`compaction.rs:169-199`).
  - Token estimation: chars/4 (conservative overestimate), images 4,800 chars (~1,200 tokens), video estimated tokens; usage read from the last non-error assistant message when available (`compaction.rs:42-150`).
  - Summarizer prompt: serialized `<conversation>`, optional `<previous-summary>`, optional `<recent-state-anchor>` (newest retained assistant text so the update summary cannot lag the kept tail), custom instructions (`crates/pa-core/src/session_engine/compaction_exec.rs:44-95`).
  - A split turn runs a second summarizer call over the turn prefix and merges with a `**Turn Context (split turn):**` marker (`compaction_exec.rs:97-120`; `compaction.rs:470`).
  - Summarizer system prompt at `compaction_utils.rs:305`; a truncated (`Length`) summary is retried once; `ToolUse`/`Aborted` replies are refused so a fragment can never replace the transcript (`compaction_exec.rs:150-210`).
  - Compaction entries persist `tokensBefore`, retained count, custom instructions, `harnessDigest`, `harnessStateFingerprint` (`crates/pa-types/src/session.rs:133-160`); the summary is presented to the model as a prefixed user turn (`messages.rs:13-18, 543-560`).
  - Compaction arms: `Threshold | Overflow | EmptyReply | Requested` (`messages.rs:43-60`); one overflow compact-and-retry per overflow (`crates/pa-daemon/src/overflow_compaction.rs:1-8`); an empty final reply on a context ≥ half-window (or 200k tokens) compacts once before retry (`crates/pa-core/src/session_engine/provider_retry.rs:155-180`).
  - REPL state survives compaction: the kernel namespace is snapshotted/restored except variables over 16 MiB, which are pruned and reported (`core.md:161`; `crates/pa-core/src/kernel/state_snapshot.rs:7-32`).
- **Token budgeting at the provider boundary.** `budgeted_input_tokens` anchors on the last settled assistant reply's provider-reported usage for the same `(provider, model)` and adds a chars/4 estimate of only the unsent trailing messages; falls back to full estimation (system + tool JSON with envelope chars + messages, images 1,200 tokens) when no valid anchor exists (`crates/pa-ai/src/stream.rs:74-144`).
- **Prompt caching.** Anthropic requests receive `cache_control: {type: "ephemeral"}` (retention preference) on system/tools and the last user message (`crates/pa-ai/src/providers/anthropic/convert.rs:257-330`; `providers/anthropic/params.rs:20-100`; `providers/anthropic/mod.rs:196-230`).
- Every request carries the session id, which providers use as cache key (`prompt_cache_key`), session headers, WebSocket/`previous_response_id` reuse (`crates/pa-core/src/session_engine/engine.rs:869-875`).
- Cache pricing multipliers: read 0.1×, 5 m write 1.25×, 1 h write 2.0×, including blended `cache_creation` usage (`crates/pa-ai/src/cache_pricing.rs:5-70`).
- **Memory files.** Continual-harness state (`memory`, `prompt`, `skill`, `subagent`, `factory` entries) is durable under the agent dir / session artifact dir with a `refinement_history.jsonl` audit (`crates/pa-core/src/refinement/mod.rs:1-110`).
- A rendered `[harness-digest]` user message is injected at cold boundaries (session start, resume, compaction head), ranked by relevance terms from the goal objective and recent texts, with a state fingerprint so unchanged state does not re-deliver (`crates/pa-core/src/session_engine/harness_digest.rs:1-90`; `messages.rs:16-17`).
- The base system prompt is never rewritten by refinement (`README.md:39,98`).

## 4. Tool system

- **Registration & schema.** Model-facing `ToolDefinition` records carry name, label, description, prompt snippet, JSON parameters, optional `ExecutionMode::Sequential`, optional `prepare_arguments`, and `ExecuteFn` (`crates/pa-core/src/tools/tool_definition.rs:99-125`).
- They bridge into the loop's `AgentTool` trait with exact/alias matching (`python_repl` accepts alias names) and an abort-token bridge (`crates/pa-core/src/session_engine/tool_bridge.rs:21-130`; alias rule `tool_bridge.rs:82-84`).
- In practice the session registers **one** model tool, `python_repl` (`crates/pa-daemon/src/agent_engine/lifecycle.rs:1256`; `core.md:3`); the wider "catalogue" is the Python RLM API imported into the kernel (skills plus `rlm.*`/`mcp.*`/`bash`/`edit`/`apply_patch`).
- **Dispatch path.** Model tool call → `execute_tool_calls` → preflight (schema validation, hooks) → tool execute → `IpythonKernelProvisioner::ensure` (lazy start; concurrent callers await one in-flight startup; failure clears the memo) (`crates/pa-core/src/tools/ipython.rs:145-185`).
- Then `ReplKernelManager::execute` (protocol-repair wait, enqueue, post-ok snapshot refresh) (`crates/pa-core/src/kernel/manager/mod.rs:897-927`) → JSON-lines frames on stdin/stdout of `python -m rlm.repl` (`crates/pa-core/src/kernel/mod.rs:1-5`).
- Requests other than `interrupt`, `host_reply` and `bash_activity` run strictly in order, one at a time (`prime-agent-runtime/src/rlm/repl.md:13-28`).
- **Kernel protocol (v3)** (`prime-agent-runtime/src/rlm/repl.md:1-80`):
  - requests: `execute`, `interrupt`, `host_reply`, `snapshot`, `restore`, `list_names`, `mcp_status`, `bash_activity`, `shutdown` (`repl.md:13-28`).
  - events: `ready`, `stdout/stderr` (cell-id-tagged where provable, `id:null` for raw-fd writes), `result` (repr capped 1,048,576 chars), `display`, `host_request`, `error`, `done` (`repl.md:29-40`).
  - Python-level writes ship ≤64 Ki chars per frame; `display`/`host_request` payloads over 16 Mi chars raise `ValueError` in the cell instead of wedging the protocol (`repl.md:29-40`).
  - Cells compile with `PyCF_ALLOW_TOP_LEVEL_AWAIT` on a persistent event loop and register in `linecache` as `<cell-N>` so tracebacks show source lines (`repl.md:41-43`).
- **Host-request bridge.** Python calls `await rlm.repl.host_request(data)`; the host answers with `host_reply` routed on the reader thread (never the request queue, since the awaiting cell is the in-flight execute); replies for unknown ids or cancelled cells are dropped (`repl.md:60-62`; `prime-agent-runtime/src/rlm/__init__.py:216-280`).
- Host handlers are registered on a `HostRequestHandlers` map across `pa-core` and `pa-daemon` (`crates/pa-core/src/kernel/shared.rs`; `crates/pa-daemon/src/agent_engine/lifecycle.rs:946-965`).
- **Permissions / approval gates.** None inside the harness: the README states Prime Agent executes model-generated Python and project commands with the user's permissions and that worker/kernel isolation is lifecycle recovery, **not** a security sandbox (`README.md:81`).
- The loop exposes `before_tool_call`/`after_tool_call` hooks a host could use for policy (`crates/pa-agent/src/agent_loop/mod.rs:80-98`), but the shipped wiring installs no approval UI or ask/deny classifier `[INFERENCE from absence of any approval/confirm module in pa-core/pa-daemon/pa-tui]`.
- **Sandboxing / isolation.** Not a sandbox: kernel and bash run as the same user in the session cwd (`README.md:81`). What exists:
  - `sys.addaudithook` read-before-edit/file-change guard in the Python kernel (`prime-agent-runtime/src/rlm/file_guard.py:1-8`).
  - kernel env scrubbing — ambient Python import roots and user site disabled (`kernel/mod.rs:43-49`; `kernel/python_env.rs`).
  - orphan-process journal so the host can reap bash process groups after a crashed kernel, using pid + `proc:<starttime>` against pid reuse (`crates/pa-core/src/kernel/orphan_journal.rs:1-70`).
  - private file modes 0600/0700 for auth/journal/snapshots (`crates/pa-core/src/platform/perms.rs`; `session/manager/repair.rs:104`).
  - snapshot MAC (see §8).
- **Output truncation / streaming.**
  - Tool results stream partial updates through `on_update` (auto-backgrounded cells, long bash tails) (`tool_call.rs:151-215`).
  - Kernel caps result/error text and display payloads (`repl.md:29-40`).
  - Bash capture caps head 512 KiB / tail 1.5 MiB with tail-preserving display (`prime-agent-runtime/src/rlm/bash.py:37-38`, `290-292`); `bash_activity` tail lines capped 1–200 and response capped 16 KiB (`repl.md:27`).
  - Cell wait budget default 60 s (`settings/types.rs:339-411`) auto-backgrounds over-budget cells: foreground result returns early with a detach note, the cell keeps running, completion lands in the inbox or as an inline notice (`crates/pa-core/src/settings/types.rs:406-411`; `system_prompt.rs:340-455`).
- **Error model.** A failing tool is an `Err` whose message is the model-facing text (`tools/tool_definition.rs:59-60`); inside the loop every preparation error becomes an error `AgentToolResult` (`tool_call.rs:22-51`).
- Abort is distinguished from failure (`"Tool execution aborted"`, `tool_call.rs:310-330`). The kernel returns `{ename, evalue, traceback}` with runtime frames stripped and source via `linecache` (`repl.md:36,43`).
- **Busy-wait spin circuit breaker.** A pure detector classifies consecutive small polling cells (no-op `python_repl` probes, inbox `.done()` probes, byte-identical bash re-issues): warns at 4, force-ends the turn at 6 through the same terminate path as `rlm.end_turn()`, non-destructively — background work keeps running (`crates/pa-core/src/tools/busy_wait.rs:1-46`; constants `WARN_STREAK=4`, `END_STREAK=6`). A substantive cell resets the streak; the detector resets on every new non-assistant/non-tool message (`busy_wait.rs:47-90`; `engine.rs:901-915`).

## 5. Persistence, sessions & recovery

- **Session file format.** Append-only JSONL: line 1 is a `SessionHeader` (`version`, `id`, `timestamp`, `cwd`, optional `parentSession`, `rlmDepth`, `git` context; the id is validated as a single filename segment to block path traversal) (`crates/pa-types/src/session.rs:27-67`).
- Following lines are tagged `FileEntry` records: message, custom, compaction, branch_summary, custom_message, tool_started/tool_progress, child_usage_attributed, label, session_info, session_state, git_state, model/thinking/service-tier changes, request_started (`pa-types/src/session.rs:338-400`, wire fixture 912-927). Current format version 3 (`crates/pa-core/src/session/mod.rs:13`).
- **Append semantics.**
  - `SessionManager::append_entry` pushes to memory, persists the line, and rolls the in-memory entry back if the write fails; the TS-parity "retained write" variant keeps the row in live state even if disk fails (`crates/pa-core/src/session/manager/append.rs:12-95`).
  - Each entry is a tree node `{id, parentId (previous leaf), timestamp}` (`append.rs:48-60`), so history is a tree with branches; `leaf_id` tracks the active branch.
  - A `billed_row_sink` notifies on every appended model-billing row (`append.rs:33-38`).
- **Windowed store.** For large sessions a generation-certified active-window store keeps a sidecar snapshot and reverse-reads only the JSONL suffix needed for the active branch; **JSONL remains authoritative** (`crates/pa-core/src/session/window.rs:1-7`).
- Child-usage attribution records are folded back into the parent's assistant message at parse time so replayed sessions see the same usage as live ones (`crates/pa-core/src/session/mod.rs:147-180`).
- **Crash repair.** On open a bounded (last 1 MiB) tail scan detects NUL fills, missing terminating newline, or a truncated final JSON line; if the first line is a valid session header the file is rewritten to a temp file dropping damaged trailing bytes and renamed atomically; clean files are never copied (`crates/pa-core/src/session/manager/repair.rs:10-145`). Ordinary loads skip malformed lines (`session/mod.rs:131-145`).
- **Resume / replay.**
  - Context is rebuilt from entries (`build_session_context`); compaction summary rows replace the summarised span with retained tail rows following, and the harness digest is re-attached (`messages.rs:543-560`; `compact_session.rs:50-60`).
  - CLI: `prime-agent --resume [path|id]`, `prime-agent agents`, `prime-agent attach <agent>` (`README.md:88-95`).
  - The daemon persists worker descriptors so a restarted supervisor adopts live sessions; workers restart with backoff and bounded attempts (`crates/pa-daemon/src/supervisor.rs:1-5`; `AGENTS.md:121`).
- **Kernel namespace checkpoints.**
  - `kernel-state.dill` + `kernel-state.json` manifest hold a dill-serialized user namespace, snapshotted per variable (one unpicklable object is skipped and reported, never aborting the snapshot); default caps 256 MiB total, 16 MiB per variable (`crates/pa-core/src/kernel/state_snapshot.rs:1-57`).
  - Every ok foreground cell refreshes the snapshot (`kernel/manager/mod.rs:916-922`); restore revives names independently and converts pickled file handles into closed non-reopening stubs (`repl.md:64-70`).
  - Compaction triggers an explicit snapshot that also prunes variables over the per-variable cap (`core.md:161`; `state_snapshot.rs:27`).
- **History search / transcript reads.** The model reads its own or nuclear-family transcripts — including rows compacted away — via `rlm.session.messages(start, limit, role)` and `rlm.session.count` with parent/sibling/child selectors (`core.md:165-172`); `agent_observe.recent_messages(target, limit≤50, max_chars 80–2000)` gives a family preview (`core.md:89`). No host-level cross-session full-text search command is surfaced in the prompt contract `[INFERENCE from core.md coverage]`.
- **Durable inbox & queued input.**
  - Machine notices (bash-done, factory-progress, agent-message, child-exited/failed, heartbeat, cell-done) accumulate in per-session `inbox.jsonl` (512 items / 4 MiB caps), replayed on open so a restart keeps unread messages (`crates/pa-core/src/session_engine/inbox.rs:1-34, 33-34`).
  - `rlm.inbox.read` drains with a strict `deny_unknown_fields` filter — a typo fails closed rather than draining everything (`inbox.rs:112-140`).
  - The worker queue has two lanes (`Steering`, `FollowUp`) and three turn policies (`Queued`, `Injected`, `Direct`) with a recovery journal restoring queued actions across worker restarts (`crates/pa-daemon/src/worker/queue.rs:13-65`).

## 6. Orchestration

- **Subagent tree (RLM recursion).** Sessions form a tree rooted at depth 0; each agent up to `rlmMaxDepth` may launch subagents, which are persistent daemon sessions in their own supervised workers (`crates/pa-core/src/prompts/layers/core.md:46-48`; `crates/pa-daemon/src/rlm_children.rs:1-5`).
- The Python API sends typed `rlm.run` host requests; `rlm_host.rs` owns payload validation and splits local decisions from the `RlmSubagentHost` trait (`crates/pa-core/src/session_engine/rlm_host.rs:1-12, 230`), implemented by the daemon's supervisor-backed children (`crates/pa-daemon/src/rlm_children.rs`) and print mode's in-process children (`crates/pa-core/README.md`).
- **Spawn contract.**
  - `rlm.spawn(prompt, name, model?, thinking?, cwd?, kind?)` returns an `RLMSpawnHandle` immediately; results never arrive as a return value, only via `agent_message` (`core.md:50`).
  - `rlm.spawn_many(specs, max_concurrency=8)` fans out preserving input order and fails atomically on any invalid spec (`core.md:51`).
  - `rlm.collect(targets, timeout_ms, wait_any)` returns typed snapshots (status, settled, answer preview/text, error) plus optional telemetry: `tool_uses`, `duration_ms`, `input_tokens`, `output_tokens`, `cost_usd`, `board_posts` (`core.md:57`; `rlm_host.rs:110-150`).
  - `rlm.progress_note` is capped at 512 chars and throttled to ~1 per 10 s (`rlm_host.rs:31-32, 683-686`).
  - Spawn kinds: default subagent, `decision` child served by `decisionModel`, refinement child, and factory children carrying `{runId, specId, stateId}` (`rlm_host.rs:139-180`).
- **Agent-to-agent family messaging.** Each agent addresses only its parent, siblings, and children; `agent_message.send` returns a receipt with `delivered|queued` and supports `delivery_mode: follow_up`; broadcast to the family roster is allowed (`core.md:86`; `crates/pa-core/src/session_engine/agent_messaging.rs:44-105`).
- Limits: 16,384 chars per message, 20 pending per session, per-sender token bucket 3 burst + 1/s refill (`agent_messaging.rs:20-26`). `agent_observe` exposes family listing/status/transcript preview (`core.md:87-89`).
- A tree-scoped durable `rlm.board` provides post/read (seq-ordered), atomic cross-process claims with TTL, and one-vote-per-session tallies (bounded stores) (`core.md:90-93`).
- **Durable inbox fan-in.** Under bursts or large swarms, notices switch from inline steering rows to the pull-mode inbox, announced by one coalesced `[inbox …]` wake row with periodic reminders.
- Thresholds: ≥16 active agents or ≥4 arrivals in 5 s switch auto mode to pull; reminder 10 min; idle debounce 5 s (`crates/pa-core/src/settings/types.rs:343-357`; `inbox.rs:1-34`).
- **Goals.** One active goal per session as a `thread_goal_state` custom row: objective (≤4000 chars), optional token budget, tokens/time/continuations used; `goal.create/get/complete` from the kernel (`crates/pa-core/src/goals.rs:1-100`; `core.md:174-180`).
- Goal continuations are durable `goal_context` rows that drive the loop; a failed no-progress continuation pair is dropped from the live loop context to avoid resending corpses (`crates/pa-core/src/session_engine/compaction_arms.rs:110-150`).
- **Heartbeats & schedules.** `rlm_heartbeat.create/list/update/delete` and `prime-agent schedule`; schedule grammar `in`/`every`/`at`/five-field cron persisted as jobs carrying session identity, prompt, next/last run, run count (`crates/pa-core/src/cron/mod.rs:1-115`; `core.md:182-189`).
- Delivery mode `steer` interrupts a busy turn, `follow_up` waits; heartbeat firing defers while the session is streaming/compacting/retrying/running bash (`cron/mod.rs:113-130`). Daemonless sessions never fire heartbeats, and the prompt says so (`system_prompt.rs:340-360`).
- **Autonomous mode.** `AutonomousDriver` policy seam with `account_message` (usage accounting) and `after_turn` deciding `Inactive | Continue{text} | Stop{reason}` (`crates/pa-core/src/autonomous/driver.rs:15-170`).
- The product driver runs shell quality gates in the session cwd after each settled turn; git worktree snapshots suppress re-running a failing gate over an unchanged workspace, with git probes hardened against config-launched programs (`autonomous/gates.rs:1-120`).
- Defaults: max_continuations 3, max_turns 12, max_tokens 80k, timeout 30 min, gate retries 3, subagent keep-alive 25 min (`autonomous/mod.rs:20-34`). Continuations are durable user rows churned inside one prompt wait; a pass stops the run, reaching a limit does not claim success (`crates/pa-daemon/README.md`; `autonomous/driver.rs:140-170`).
- **Plans/TODOs.** No dedicated todo tool appears in the model contract; the orchestration pattern is **Factory machines** (`pa-factory`): a directory with `machine.toml` (params, typed records, agent/python states, `route`/`next`/`join`/`foreach`, `max_parallel`, `max_children`, `max_transitions`, `failure_policy`) plus prompt/rubric/node files, type-checked ports and emit contracts, compiled to a canonical spec for the Python executor (`crates/pa-factory/README.md:1-65`).
- Child states hand back typed outputs via `rlm.factory.emit` (validated; a wrong value raises `FactoryEmitError`) or via final message (`system_prompt.rs:420-445`).

## 7. Model/provider layer

- **Abstraction.** `Provider` trait: `api()`, `stream()`, `stream_simple()`; a process-wide `RwLock<HashMap<api, Provider>>` registry registers 9 built-in provider APIs (anthropic, openai-completions, openai-responses, azure-openai-responses, google, google-vertex, mistral, bedrock, openai-codex-responses) plus a faux provider for tests (`crates/pa-ai/src/registry.rs:1-160`).
- `pa-ai` depends only on `pa-types`; the session engine adapts it into the loop through a JSON wire round-trip so both sides share camelCase shapes (`crates/pa-core/src/session_engine/provider_adapter.rs:1-15`).
- **Streaming.** A provider returns an `AssistantMessageEventStream`; `stream`/`complete`/`stream_simple`/`complete_simple` are the public facades (`crates/pa-ai/src/lib.rs:32-37`).
- `switchable_stream_fn` reads the live provider target (model, service tier, headers) per call from a shared slot so `set_model` and failover swap mid-session; the live-auth variant re-resolves credentials per request on a blocking thread raced with the turn abort, so a rotated OAuth token reaches the next call and an abort settles immediately (`provider_adapter.rs:99-200`).
- **Retry / backoff / fallback.**
  - Shared quick-retry policy: enabled, 3 retries, base 2 s, server-requested retry delay honored up to 60 s, exponential backoff uncapped by default (`crates/pa-core/src/session_engine/provider_retry.rs:20-50`). Delays carry ±20 % jitter (sanctioned divergence, `provider_retry.rs:233-247`; `provider_failover.rs:1-4`).
  - Permanent failure kinds never retry: `invalid_request` (except 404 routing blips), `refusal`, `permission`, `safety`, `payment_required`; `auth` retries once; empty final replies retry up to 3 (`provider_retry.rs:134-162`). Lifecycle crashes are never retried; context overflow routes to compact-and-retry (`provider_retry.rs:53-100`).
  - Failover: a spent per-provider budget (3 retries, 1 s doubling capped 30 s) re-routes the turn to the next configured provider serving the same model in catalog order; total episode ceiling 8 retries; a set of failed `(provider, model)` routes prevents a mid-turn `set_model` from turning the failing route into its own zero-delay backup (`provider_failover.rs:25-50, 93-200`).
  - Rate limits/quota: a `rate_limit` failure with a provider-reported reset beyond the quick-retry wait parks the session durably (`provider_quota_park` entry + one-shot `quota-resume` cron job) until reset + 30 s grace, capped at 1 week, max 8 parks per episode; a quota failure without a reset aborts rather than blindly parking (`provider_park.rs:1-60, 95-124, 151-200`).
- **Failure classification.** `StreamFailureKind` = refusal, safety, payment_required, overloaded, rate_limit, server_error, auth, permission, invalid_request, malformed_response, stream_drop, unknown, carried on the assistant message as a `provider_stream_failure` diagnostic with provider error type, status, request id, `retryAfterMs`, and truncated raw payload (`crates/pa-ai/src/utils_inner/stream_failure.rs:17-60`).
- Context overflow is detected by a 40+-pattern table plus structured 413 and silent-overflow heuristics (usage.input > window, length-stop with zero output), with throttling/rate-limit exclusions (`crates/pa-ai/src/utils_inner/overflow.rs:1-100`).
- **Token/cost accounting.** `Usage` carries input/output/cache-read/cache-write/total and dollar cost (`crates/pa-agent/src/types.rs:155-190`); Anthropic cache-write cost is blended from 5 m/1 h creation tokens (`cache_pricing.rs:5-70`); child usage is attributed into parent assistant rows (`session/mod.rs:147-180`); billed rows feed a usage store (`crates/pa-core/src/session_engine/billed_row.rs`, `usage_store.rs`); per-child telemetry exposes `input_tokens/output_tokens/cost_usd` (`rlm_host.rs:110-150`). Requests are budgeted pre-send against the model window via the usage-anchored estimate (`stream.rs:102-144`).

## 8. Safety & governance

- **Explicit non-sandbox posture.** Model-generated Python and project commands execute with the user's permissions; worker/kernel process isolation is for lifecycle and recovery only, explicitly not a security sandbox; untrusted code should run externally (`README.md:81`).
- **Kernel-state snapshot authentication (strongest real guard).**
  - Loading `kernel-state.dill` is untrusted-input code execution the moment a session bundle leaves the machine, so every payload is MAC'd with HMAC-SHA256 using a per-installation owner-only key stored outside session artifacts (`<agent_dir>/snapshot-mac.key`, 32 bytes from system entropy), domain-separated, length-framed over (tag, format version, session id, payload bytes); a missing/mismatched MAC fails closed — the session boots without the namespace (`crates/pa-core/src/kernel/snapshot_mac.rs:1-110`).
  - A partial key file is replaced; a symlinked, foreign-owner or group-accessible key stays a hard error (`snapshot_mac.rs:70-90`).
- **Edit safety.** Python `file_guard` installs a `sys.addaudithook('open')` observer so `edit.run` refuses to modify an existing file never read in this REPL session or whose `(mtime_ns, size)` changed on disk since the last read/edit; stdlib/site-packages/pyc paths are ignored (`prime-agent-runtime/src/rlm/file_guard.py:1-120`).
- **Process hygiene.**
  - Orphan-process journal records each `bash()` process group with kernel pid and start-time identity; the host reaps groups a killed kernel cannot clean up (`crates/pa-core/src/kernel/orphan_journal.rs:1-70`).
  - The kernel env strips ambient Python import roots/user site (`kernel/mod.rs:43-49`).
  - Persistent shells survive restart by design and are documented as an escape hatch to use only when a server must outlive a restart (`core.md:10`).
- **Governance by contract/limits rather than gates.**
  - `AGENTS.md` encodes merge/review governance: zero-warning clippy, file-size guidance, changelog fragments, adoption telemetry schema that may never carry prompt/session/file content (`AGENTS.md:76-78`), branding scrub exceptions for wire compatibility.
  - Runtime governance is limits: spin detector, message/inbox rate limits, file-mode privacy, tool-output caps, and model allowlists.
  - There is **no built-in approval prompt, command policy classifier, or secret-redaction pass** in the harness `[INFERENCE from exhaustive grep for approval/permission/redact in pa-core, pa-daemon, pa-tui]`. (Cosmo has all three; see §12.)
- **Telemetry.** Adoption telemetry is fire-and-forget from a detached process-wide worker (debounce 1 s, min interval 60 s, bounded controllers, consent-generation fail-closed); the prompt path never awaits delivery (`crates/pa-core/src/agent_traces/continuous.rs:1-80`; `AGENTS.md:76-78`).

## 9. Extensibility

- **Skills (Markdown + executable Python).**
  - User/project/explicit skill dirs; Python skills expose a package with an import name and optional console script (`rlm.skill.cli()` runs `<skill>.run` via tyro) (`crates/pa-core/src/skills/loader.rs:48-160`; `crates/pa-core/src/skills/mod.rs:65-110`; `prime-agent-runtime/src/rlm/skill.py:14-37`).
  - Prompt inventory XML lists them (`skills/mod.rs:209-247`); Python skills are imported into the kernel bootstrap and callable directly (`core.md:214-216`).
- **Custom commands / prompt templates.** Markdown prompt templates with argument parsing and `{{name}}` substitution, loaded from configured directories (`crates/pa-core/src/skills/prompt_templates.rs:14, 175-300`); slash-command parsing shared via `pa-types` (`skills/mod.rs:19`).
- **Hooks.** `AgentLoopConfig` hook seams (`mod.rs:20-98`); event subscription with awaited delivery in subscription order (`agent.rs:923`; `mod.rs:15-18`); a `MessageEndTransformFn` seam lets the session engine rewrite a row just before it lands in state and persistence (`agent.rs:277-285, 1091`).
- **MCP.**
  - Protocol runs on the Python side; the host gates built-in integrations by auth and serves `mcp.*` host requests, OAuth (RFC 9728 discovery, dynamic registration, PKCE, callback port, token refresh), and a `mcpServers` settings seam with per-server `enabled/disabledTools`, startup/call timeouts, bearer-token env, OAuth flags (`crates/pa-core/src/mcp/mod.rs:1-140`; `crates/pa-core/README.md` scope).
  - The model calls MCP programmatically via `mcp.list_tools/call_tool` plus catalog browsing/search (`core.md:200-210`).
- **Packages & resources.** Package manager (git/npm sources) resolves skills, prompts, themes and provenance, with a resource-config seam and update path (`crates/pa-core/src/packages/`; `resources/resolution.rs:1-140`).
- **Config layering.**
  - Settings documents deep-merge (overrides win; arrays/scalars replace; `null` never overwrites), with migrations for legacy keys; parsing is lenient per field (wrong-typed known fields load as unset; unknown keys preserved in `extra`) (`crates/pa-core/src/settings/merge.rs:1-110`; `settings/load.rs:1-90`).
  - Model-prompt TOML ships built-in rules plus `<agent_dir>/model-prompts.toml`; path traversal is rejected and any rule error disables all additions for the session with a reported diagnostic, never blocking (`model_prompts.rs:1-50`).
- **Continual harness refinement.** `/refine`, `refine.run()`, and auto-refine gates (default turn interval 25, compaction trigger, 20-min cooldown) run a planner → re-read → apply → persist flow with rollback and audit history; a background child proposes edits, the parent applies them, and the result lands as a durable notice (`crates/pa-core/src/session_engine/refine.rs:1-120`, `23-60`; `core.md:95-157`). Auto-compaction also schedules a gated auto-refine review (`crates/pa-daemon/README.md`).
- **Protocol surfaces.** ACP (Agent Client Protocol JSON-RPC over a daemon session incl. steering `_session/steering`), A2A, RPC/print/headless modes, and a session HTML exporter (`crates/pa-daemon/README.md`; `crates/pa-core/README.md`).

## 10. Unique logic & design patterns worth capturing

1. **Prompt-as-a-variable / one model tool (RLM).**
   - Anchors: `crates/pa-core/src/prompts/layers/core.md:3,46-58`; `AGENTS.md:90`; `crates/pa-core/src/kernel/mod.rs:1-5`; `prime-agent-runtime/src/rlm/repl.md:60-62`.
   - How it works: `python_repl` is the only model tool; every capability is a Python function or module and subagents are function calls; a persistent kernel speaks a typed JSON protocol and bridges effects back through host requests.
   - Why it makes a better agent: the model composes tools in code, loops/awaits/backgrounds programmatically, and state persists across turns and compactions.
   - Portability to Cosmo: expose a confined code-cell tool (`cosmo_executor`) with a host-request vocabulary, keeping the Rust turn kernel authoritative; Cosmo's `Tools` map is a natural Python-side facade target.
2. **Cache-stable layered prompt with byte-exact prefix auditing.**
   - Anchors: `crates/pa-core/src/prompts/system_prompt.rs:134-267`; `prompts/layers.rs:1-18`.
   - How it works: static layer files plus an explicit `cached_prefix_len` with tests asserting prefix byte-identity across differing dynamic inputs.
   - Why it makes a better agent: provider prompt-cache hits and cheap diagnostics (`prime-agent prompt` layer breakdown).
   - Portability to Cosmo: Cosmo renders one string (`cosmo_host/lib/cosmo_host/agent/provider/prompt.ex:58-110`); splitting a static system/soul block from dynamic tool/memory/transcript blocks with a pinned boundary would let caching bridges and tests reason about drift.
3. **Per-model prompt add-ons via TOML rule map with fail-closed error handling.**
   - Anchors: `crates/pa-core/src/prompts/layers/model_prompts.toml:1-13`; `model_prompts.rs:1-50`.
   - How it works: glob rules map model selectors to markdown files; a broken rule disables all additions for the session with a diagnostic instead of half-applying.
   - Why it makes a better agent: model-family tuning without code changes; failures are surfaced, never blocking.
   - Portability to Cosmo: add a rules table to the provider/config layer alongside `Soul`.
4. **Usage-anchored request budgeting + multi-arm compaction triggers.**
   - Anchors: `crates/pa-ai/src/stream.rs:102-144`; `crates/pa-core/src/session_engine/messages.rs:43-60`; `compaction.rs:169-199`.
   - How it works: budget anchors on the last settled assistant reply's usage and adds only the unsent trailing estimate; compaction arms cover threshold, overflow, empty reply, requested; threshold has a retention floor and combined-output headroom.
   - Why it makes a better agent: avoids over-compaction and provider 400s, and recovers from silent overflow and empty replies.
   - Portability to Cosmo: Cosmo's byte-cap compaction (`cosmo_host/lib/cosmo_host/agent/compaction.ex:1-110`) could add usage anchors and overflow/empty-reply arms; `Provider.transcript_budget` already provides the seam.
5. **Split-turn two-pass summarization with a recent-state anchor.**
   - Anchors: `crates/pa-core/src/session_engine/compaction_exec.rs:44-120`; `compaction.rs:470`.
   - How it works: a cut inside a turn is summarized twice (history + turn prefix) and merged; the newest retained assistant text rides as an anchor so the summary cannot lag the kept tail.
   - Why it makes a better agent: preserves both why-we-got-here and what-we-are-doing-now without losing the live tail.
   - Portability to Cosmo: Cosmo's cut never splits a call from its result (`cosmo_host/lib/cosmo_host/agent/compaction.ex:87-125`) but has no prefix pass; adding one for oversized turns is portable.
6. **Continuation / steering / follow-up lanes with awaited hooks.**
   - Anchors: `crates/pa-agent/src/agent_loop/run.rs:169-251`; `mod.rs:50-78`; `run.rs:185-194`.
   - How it works: three message sources drain at defined boundaries (mid-run steering, post-turn follow-up, natural-end continuation) under explicit ordering rules ("steering drained by this poll owns the turn boundary").
   - Why it makes a better agent: interrupts and queued human input never collide with tool results; continuation is a policy seam, not hard-coded.
   - Portability to Cosmo: Cosmo has lanes (`cosmo_host/lib/cosmo_host/agent.ex:27`; `session.ex:58` waiting lanes); the explicit "drained steering owns the boundary" rule is directly portable.
7. **Kernel namespace snapshot with fail-closed MAC and per-variable pruning.**
   - Anchors: `crates/pa-core/src/kernel/state_snapshot.rs:1-57`; `snapshot_mac.rs:1-110`; `core.md:161`.
   - How it works: per-variable dill snapshot with caps; every payload is HMAC'd with a detached installation key bound to session id and bytes; oversized variables are pruned at compaction and reported.
   - Why it makes a better agent: REPL state survives restarts and compactions, while hostile bundles cannot trigger unpickle code execution.
   - Portability to Cosmo: any persisted serialized code state should use the same detached-key MAC pattern; Cosmo's journal CRC framing covers integrity, not authenticity.
8. **Durable inbox with coalesced wake rows and pull-mode thresholds.**
   - Anchors: `crates/pa-core/src/session_engine/inbox.rs:1-140`; `crates/pa-core/src/settings/types.rs:343-357`.
   - How it works: machine notices accumulate in a durable journal; at low volume they deliver inline, at burst/swarm volume they downgrade to pull with one wake row; strict filter fields fail closed.
   - Why it makes a better agent: machine chatter never floods the transcript, and a busy swarm still gets one attributable wake.
   - Portability to Cosmo: Cosmo's journal + scheduler could add an inbox journal for job/scheduler/delegation notices instead of injecting rows directly.
9. **A2A family-scoped messaging with rate limits and a shared board.**
   - Anchors: `core.md:84-93`; `crates/pa-core/src/session_engine/agent_messaging.rs:20-26`; `rlm_host.rs:31-32`.
   - How it works: recursive agents message only nuclear family with token-bucket rate limits and bounded pending queues; the tree board provides seq-ordered posts, TTL claims and bounded votes.
   - Why it makes a better agent: child agents coordinate and avoid duplicate work without routing through the user or a central lock file.
   - Portability to Cosmo: Cosmo's child sessions (`cosmo_host/lib/cosmo_host/agent.ex:33-36`) and workpool could gain a durable board and family-scoped messaging.
10. **Quota park with durable one-shot wake.**
    - Anchors: `crates/pa-core/src/session_engine/provider_park.rs:1-60, 95-124`.
    - How it works: a quota failure with a known reset parks the session durably and schedules a wake job; unknown reset aborts instead of guessing.
    - Why it makes a better agent: long provider outages stop burning retries and resume when the window rolls over.
    - Portability to Cosmo: Cosmo's provider reasons (`cosmo_host/lib/cosmo_host/agent/provider.ex:155-190`) already separate capacity from failure; journal a park record and schedule a wake.
11. **Spin circuit breaker.**
    - Anchors: `crates/pa-core/src/tools/busy_wait.rs:1-46`.
    - How it works: deterministic polling classifier warns at 4 consecutive polling cells and force-ends the turn at 6 without touching background work.
    - Why it makes a better agent: burns zero extra model round trips on idle polling loops.
    - Portability to Cosmo: a pure module in `cosmo_host/lib/cosmo_host/agent/guards/` (the guard composition already supports stop hooks, `hooks.ex:78-100`).
12. **Autonomous gates with worktree snapshot suppression and hardened probes.**
    - Anchors: `crates/pa-core/src/autonomous/gates.rs:1-120`; `autonomous/driver.rs:15-170`.
    - How it works: gate commands run with timeouts and output caps; a failing gate is re-run only if the git worktree snapshot changed; git probes carry overrides blocking fsmonitor/hooks/promisors; budgets bound continuations/tokens/time.
    - Why it makes a better agent: continuation is evidence-driven and bounded, and a pass stops the run without claiming success on limit.
    - Portability to Cosmo: a bounded continuation driver over Cosmo's verifier/learning loop with quality gates.
13. **Factory state machine with typed ports and emit contracts.**
    - Anchors: `crates/pa-factory/README.md:1-65`; `system_prompt.rs:420-445`.
    - How it works: declarative directory format; loader/type-checker/validator/compiler; agent states emit typed outputs checked against declared contracts; budgets and parallelism declared per machine.
    - Why it makes a better agent: multi-agent workflows are reviewable artifacts, validated at load and at every emit.
    - Portability to Cosmo: Cosmo's `continuum` phase machine already models transitions; a typed port/emit layer on top would make multi-agent plans verifiable.

## 11. Weaknesses, footguns, anti-patterns observed

- **Security is explicitly out of scope.** The kernel runs arbitrary Python and `bash()` with user permissions; "not a security sandbox" (`README.md:81`). File read-before-edit guards, env scrubbing and orphan reaping improve hygiene, not isolation. A prompt-injected destructive or exfiltrating step has no harness gate. `[INFERENCE: containment depends entirely on the operator's external sandbox.]`
- **Secrets leak into tool output unredacted in the harness.** No output redaction module exists in `pa-core`/`pa-daemon`; only provider safety filters and token-level redacted thinking markers (`pa-agent/types.rs:93-110`). Compare Cosmo `Redact` (`cosmo_host/lib/cosmo_host/agent/redact.ex:1-50`).
- **Single-threaded kernel.** Blocking Python in a background cell holds the only loop thread and stalls all other cells; the prompt must warn the model to prefer `asyncio.sleep` over `time.sleep` (`system_prompt.rs:340-455`; `repl.md:49-54`; `repl.py:129-140`). The auto-background timeout does not preempt synchronous bytecode.
- **Wire-parity coupling to a legacy TS implementation.** Many subsystems exist to byte-match the TypeScript daemon/session format (`serde_json` `preserve_order` rationale `Cargo.toml:27-37`; session header field order `pa-types/session.rs:27-33`; TS-named divergence comments in `provider_retry.rs`/`provider_failover.rs`/`messages.rs`). This imports legacy complexity (~744k lines of Rust/Python, 4658 PRs in commit log) and makes refactors risky. `[INFERENCE]`
- **Compaction estimation drift.** Chars/4 overestimates multi-byte text and ignores reasoning overhead except where usage anchors exist; the threshold carries floors and caps to avoid re-summarization loops (`compaction.rs:64-70, 169-194`). The safety valve is the provider-side budget anchor, which only applies after the first settled reply on that model (`stream.rs:102-144`).
- **Prompt-cache fragility.** Cache stability depends on `layers.rs` discipline and a guard test; any session-specific string inserted into a static layer (or a per-session skills list placed in the prefix) silently breaks provider caching (`layers.rs:1-2`; `system_prompt.rs:56-64`). The static prompt is large (`core.md` 22.9 KB), so misses are costly. `[INFERENCE]`
- **Notices/inbox delivery is time-dependent.** Inline vs pull mode depends on swarm agent count and burst windows (`settings/types.rs:343-357`); `rlm.inbox.read` drains destructively (`core.md:29`), so a model that drains before assigning messages loses them unless it copied fields. `[INFERENCE]`
- **File-size rule not held.** `AGENTS.md` asks files under 2,000 lines as a soft signal, yet `supervisor/clients.rs` is 3273, `acp/daemon.rs` 5695, `worker/queue.rs` 1604, `provider_adapter.rs` 2020, `rlm_host.rs` 2009. The rule is documented and routinely exceeded. `[INFERENCE from wc census]`
- **Platform divergence risks.** Windows interrupt/kill paths differ (no `pthread_kill`; `taskkill /T`; `_thread.interrupt_main` only sets a flag so blocking calls interrupt late) (`repl.md:49-54`; `core.md:18`; `prime-agent-runtime/src/rlm/_winjob.py`). Persistent shells' orphan semantics differ by platform (`core.md:10`).
- **Security review surface is hidden behind imports.** The tiny model-facing tool schema is stable, but review must cover the full Python runtime (`bash.py`, `mcp.py`, `factory.py`) and every skill package (`prime-agent-runtime/src/rlm/`), not a bounded tool list. `[INFERENCE]`
- **No structured error taxonomy at the kernel boundary.** Tool failures collapse into error text (`tool_definition.rs:59-60`); recovery logic string-matches provider/overflow text (`overflow.rs:10-50`), which is deliberate but brittle across provider copy changes.

## 12. Contrast with Cosmo

Read for context: `cosmo_host/AGENTS.md` (Phoenix/Elixir project guidelines, not an agent-runtime spec), `docs/architecture.md` (host/native split, module map, provider relationship), and `cosmo_host/lib/cosmo_host/agent/{session.ex,agent.ex,supervisor.ex}`, `agent/provider.ex`, `agent/tools.ex`, `agent/tools/builtin.ex`, `agent/tools/shell.ex`, `agent/journal/file.ex`, `agent/{policy.ex,redact.ex,memory.ex,compaction.ex,hooks.ex,guards/plan_mode.ex,graph.ex}`.

- **Runtime topology.**
  - Cosmo: OTP application; the turn is decided by a **proved turn kernel** running in a separate Rust port (`cosmo_kernel` `cosmo_turn_port`/`cosmo_verify_port` over framed JSON), while a temporary GenServer per session carries out the kernel's effects in order and feeds results back (`cosmo_host/lib/cosmo_host/agent/session.ex:1-31`; `docs/architecture.md:20-40`).
  - Prime: the turn loop is a pure Rust crate in-process (`pa-agent`) with a Python REPL subprocess for tools and an OS-process daemon supervisor per session (`crates/pa-agent/src/agent_loop/run.rs:21-262`; `crates/pa-daemon/src/supervisor.rs:1-5`).
  - Cosmo lacks Prime's Python programmatic tool plane; Cosmo has a formally checked turn kernel and `Verifier` verdicts on every call (`session.ex:16-18`; `agent/tools.ex:79-97`) that Prime has no analogue of.
- **Process model & supervision.**
  - Prime spawns one worker OS process per active session under a daemon supervisor with restart backoff and descriptor adoption (`AGENTS.md:121`; `crates/pa-daemon/src/supervisor.rs:1-5`).
  - Cosmo runs sessions as `DynamicSupervisor` children (`restart: :temporary`) inside the Phoenix host with a registry (`session.ex:31`; `agent/supervisor.ex:1-75`), plus a separate `BetweenTurnsKeeper` tree for learning/goals/scheduler/curator/alerts (`agent/supervisor.ex:40-70`).
  - Cosmo lacks process-level worker isolation and daemon detach/attach/reattach; Prime lacks Cosmo's single-host OTP supervision simplicity and continuum-graph turn nodes.
- **Tools & sandbox.**
  - Cosmo defines tools as rich maps with `class` (read/write/execute/external), `decision` (allow/ask/deny), `interruptible`, `ends_turn`, schema, timeout and a run closure, validated up front and executed in a supervised task bounded by timeout/owner death (`cosmo_host/lib/cosmo_host/agent/tools.ex:20-130`), with a large preset catalog (`tools.ex:47-60`). Shell/job tools exist only with a bwrap jail or configured guests and run with no network and workspace-only writes (`tools/shell.ex:1-75`).
  - Prime exposes one `python_repl` tool with no sandbox and no approval (`README.md:81`; `core.md:3`).
  - Cosmo lacks Prime's programmatic tool calling and persistent kernel state; Prime lacks Cosmo's confinement (bwrap/guests), tool classes, and required-argument validation (`tools.ex:119-130`).
- **Approvals & policy.**
  - Cosmo has first-class Ask/Deny/Allow: built-in Policy denies root deletion/device writes/fork bombs, denies writes under `.git/`/`.env*`, asks for `.github/` (`cosmo_host/lib/cosmo_host/agent/policy.ex:1-120`); `decision: "ask"` flows produce `approval`/`approval_answer` journal records and a pending approval is re-asked under the same id after process restart (`session.ex:20-28`, `375-400`, `986-1062`); operators answer via `answer_approval` (operator-only) (`agent.ex:105-115`); `Guards.PlanMode` makes plan mode read-only (`guards/plan_mode.ex:1-17`); hooks compose `before_model`/`before_tool`/`stop` checks with deny-wins (`hooks.ex:1-80`).
  - Prime has hook seams in the loop (`pa-agent/src/agent_loop/mod.rs:80-98`) but no built-in ask/deny/approval or plan mode.
  - Cosmo has Y, Prime lacks X — this is the clearest gap on Prime's side; conversely Prime has no operator approval choke point to hang policy on, whereas Cosmo does.
- **Prompt boundary & prompt-injection defense.**
  - Cosmo renders the entire provider request into **one text prompt capped at 65,536 bytes** with deterministic sections (`SYSTEM`, `TOOLS`, `OUTPUT CONTRACT`, `TRANSCRIPT`) and a strict JSON reply contract parsed by the provider; a random per-request tag prefixes every transcript message so tool output cannot impersonate a section (`cosmo_host/lib/cosmo_host/agent/provider/prompt.ex:1-120`); drop-oldest trimming keeps the latest user and latest non-runtime input with omission markers.
  - Prime sends structured multi-message contexts to native provider APIs with a layered prompt, per-model extras and provider cache control (`prompts/system_prompt.rs:134-267`; `providers/anthropic/convert.rs:257-330`).
  - Cosmo lacks multi-provider structured tool-calling/streaming, prompt caching, and per-model prompt layers; Prime lacks Cosmo's hard prompt byte ceiling and per-request unforgeable delimiter tags (Prime's `core.md:5` relies on `<harness_notice>` convention rather than per-request tags).
- **Compaction.**
  - Cosmo: byte threshold 40,000 at turn end, pure `Compaction.plan`/`record` producing a journal `summary` record with `through` seq, max 8,000-byte summary assembled from ≤2,000-byte clipped pieces; latest operator input pinned/carried; summarised records stay searchable (`cosmo_host/lib/cosmo_host/agent/compaction.ex:1-125`).
  - Prime: token thresholds derived from model window/usage with retention floor and output headroom, two-pass split-turn summarization with recent-state anchor, compaction arms (threshold/overflow/empty-reply/requested), harness-digest attachment, kernel-state pruning (`session_engine/compaction.rs:12-18, 169-199`; `compaction_exec.rs:44-120`).
  - Cosmo lacks usage-anchored thresholds, overflow/empty-reply recovery arms, and retained-tail cut points; Prime lacks Cosmo's compact deterministic byte-bounded summary and journal-replayable `through` marker semantics (Prime restores tail messages rather than replaying a summary chain from the journal).
- **Persistence integrity.**
  - Cosmo: one append is one CRC-32-framed JSON array, durable before return, single-writer lease lock, torn last frame preserved to `journal.log.torn` (bounded 32 MiB), any other damage raises unless the operator runs `repair`; path/symlink validation on session ids and log files (`cosmo_host/lib/cosmo_host/agent/journal/file.ex:1-60`, `401-410`).
  - Prime: append-only JSONL, best-effort tail repair at open (temp file + rename), windowed sidecar cache, tree entries with parent ids, richer event kinds (`tool_started`, `tool_progress`, `child_usage_attributed`, snapshots) (`session/manager/repair.rs:10-145`; `pa-types/session.rs:338-400`).
  - Cosmo lacks Prime's tree-structured branches, entry event richness, windowed reads, and kernel-state snapshots; Prime lacks Cosmo's CRC framing, single-writer lease, and fail-loud corruption policy (Prime silently drops malformed lines on ordinary loads, `session/mod.rs:131-145`).
- **Safety hygiene.**
  - Cosmo has Rust-NIF secret redaction over tool output with key-name masking (`cosmo_host/lib/cosmo_host/agent/redact.ex:1-50`), memory stores that refuse secrets and prompt-injection patterns and cap bytes (`agent/memory.ex:1-80`), file modes 0600/0700 and journal path safety (`journal/file.ex:1-45`).
  - Prime has kernel snapshot HMAC fail-closed (`crates/pa-core/src/kernel/snapshot_mac.rs:1-110`), file read-before-edit audit hook (`file_guard.py:1-8`), orphan-process journal (`orphan_journal.rs:1-70`).
  - Cosmo lacks snapshot MAC + orphan reaping + read-before-edit guard; Prime lacks output redaction, injection-filtered memory, and approval records.
- **Orchestration.**
  - Cosmo sessions carry `kind`/`depth`/`parent` for child sessions (`cosmo_host/lib/cosmo_host/agent.ex:33-36`), a `Graph` of turn nodes (active/gated/held/landed) (`agent/graph.ex:1-25`), goals/scheduler/learning services between turns (`agent/supervisor.ex:40-70`), and a structured-output `Dispatch` envelope (`docs/architecture.md` structured output).
  - Prime has `rlm.spawn/spawn_many/collect` with real supervised child workers, family-scoped a2a + shared board, durable inbox, autonomous gates with worktree snapshots, heartbeat/cron, and Factory state machines (`core.md:46-93`; `autonomous/driver.rs:15-170`; `pa-factory/README.md:1-65`).
  - Cosmo lacks programmatic recursive subagents, agent-to-agent messaging, autonomous quality-gate loops, and declarative typed workflows; Prime lacks Cosmo's continuum-graph turn gates, verifier-checked effects, and between-turns learning/curator services.
- **Provider layer.**
  - Cosmo's `Provider` behaviour is a small callback pair plus optional `transcript_budget`/`cancel_dispatch`, with a request digest for idempotent resubmission and a reason taxonomy (`:capacity`, `:timeout`, `:unavailable`, `{:submit_failed, ...}`) driving backoff windows (`cosmo_host/lib/cosmo_host/agent/provider.ex:1-190`); usage is provider-reported or bytes/4 estimated (`provider.ex:215-240`); Muse is the default provider, GrokBot the alternate ("Provider-in-Reverse"; `docs/architecture.md`).
  - Prime has 9 provider APIs, streamed deltas, per-request live auth, prompt caching/cache pricing, multi-provider failover with an episode ceiling, quota park with durable wake, and stream-failure classification (`crates/pa-ai/src/registry.rs:1-160`; `provider_failover.rs:25-50`; `provider_park.rs:1-60`).
  - Cosmo lacks cross-provider failover, cost-aware cache accounting, and fine-grained failure taxonomy/retry policies; Cosmo has idempotent dispatch digests that Prime approximates through session/queue recovery rather than provider-level deduplication.
