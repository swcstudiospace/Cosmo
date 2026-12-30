# Hermes Agent (Nous Research) — Forensic Code Review

**Scope.** Read-only source review of `/home/administrator/src/repos/hermes-agent` at commit
`110042b2e12d77f5cc069a0c19311c8105ae614d` (2026-12-25), contrasted against this Cosmo repository
(`/home/administrator/src/repos/Cosmo`, HEAD `9a3a07cb8cd2c79d48c112a192df15d56e13b662`).
All Hermes paths below are relative to the Hermes checkout; Cosmo paths are relative to the Cosmo
repo root. No code was executed; every claim is grounded in source read for this report. Items
marked `[INFERENCE]` are reasoned from code, not directly asserted by comments or tests.

---

## 1. Snapshot & architecture

- **Language/stack.** Python 3.11+ core (`AGENTS.md:107` requires 3.11 import compatibility),
  SQLite persistence (`persistence/sqlite/`), TypeScript TUI/desktop (`ui-tui/`, `apps/desktop/`),
  optional native pieces behind `hermes_platform/`. Console scripts:
  `hermes = "hermes_cli.main:main"`, `hermes-agent = "agent.legacy_cli:main"`,
  `hermes-acp = "acp_adapter.entry:main"` (`pyproject.toml:614-617`).
- **One core, many surfaces.** "One core serves CLI, TUI, Desktop, web, ACP and messaging. Extend
  via plugins and skills" (`AGENTS.md:10`). Load-bearing entry points at `AGENTS.md:77-86`:
  `run_agent.py` (AIAgent facade), `cli.py` (REPL + slash dispatch), `persistence/` (storage
  interface + SQLite backend), `hermes_constants.py` (profile-aware paths), `scripts/` (CI/health),
  `evals/` (live-model probes).
- **Facade/mixin split.** `AIAgent` is assembled from mixins (`agent/turn_facade.py`,
  `client_lifecycle.py`, `stream_delivery.py`, `session_persistence.py`, `compression_facade.py`)
  (`agent/AGENTS.md:7-11`). Construction runs `agent/agent_init.py::init_agent`; a turn is
  `agent/conversation_loop.py::run_conversation`, forwarded from `AIAgent.run_conversation` after
  taking the session turn lease (`agent/AGENTS.md:9-11`; `agent/conversation_loop.py:1805-1888`).
  `max_iterations` defaults to 500 and is shared with subagents (`agent/AGENTS.md:15`).
- **Turn phases as siblings.** ~40 `agent/turn_*.py` modules each own a phase (`turn_preflight`,
  `turn_iteration_prep`, `turn_request_assembly`, `turn_api_call`, `turn_api_error`,
  `turn_response_intake/check`, `turn_tool_round`, `turn_overflow`, `turn_context_compaction`,
  `turn_recovery*`, `turn_stop_gates`, `turn_liveness`, `turn_usage`, `turn_final_response`,
  `turn_finalizer`, ...) (`agent/AGENTS.md:38-46`). The orchestrator binds them at import so a
  source-tree swap cannot load a skewed phase mid-turn (`agent/conversation_loop.py:45-62`).
  Size ratchet: new functions CC ≤ 20, ≤ 300 lines, files ≤ 2,000 lines (`AGENTS.md:105-106`);
  legacy files exceed it (`agent/agent_init.py` 113 KB, `agent/turn_context.py` 104 KB), so the
  rule is go-forward.
- **Process model.** CLI is a single Python process; the gateway (`gateway/run.py`, 253 KB facade +
  ~80 `run_*.py` phases) is one process serving many platform adapters and optionally many
  **profiles** ("One process serves many profiles", `AGENTS.md:124`) with per-activity `Scope`
  ContextVars (`hermes_scope.py:1-24`). Cron ticks inside the gateway every 60 s under a per-home
  file lock (`cron/scheduler.py:1-4`; `cron/AGENTS.md:43-44`). A durable cross-process **turn
  lease** serializes one session shared between Desktop, CLI resume, gateway and background
  delivery (`agent/turn_facade_lease.py:1-9`, `29-30`).
- **Directories.** `agent/` (loop, prompt, compression, providers/transports, subagents, memory,
  redaction, checkpoints, LSP, monitoring), `tools/` (registry + builtins + MCP client + connectors
  + deferral), `approval/` (~13k lines detection/smart-gate/prompting), `persistence/` (Protocol
  repos + SQLite), `providers/` (ProviderProfile registry), `plugins/`, `skills/` +
  `optional-skills/`, `cron/`, `gateway/`, `hermes_cli/` (~758 modules), `batch_runner.py`,
  `ui-tui/`.
- **Docs as contract.** Root + per-area `AGENTS.md` with a routing table (`AGENTS.md:149-169`) state
  invariants explicitly: prompt caching is sacred (`AGENTS.md:18-21`), and a stock prompt/`tools[]`
  change fails `tests/ci/test_prompt_surface.py` until a snapshot is committed (`AGENTS.md:26-28`).

---

## 2. Core agent loop

**Turn lifecycle (multi-phase state machine).** `agent/conversation_loop.py:1650-1801` is
`_run_conversation_turn`:

- `while _prelude_action != "break" and allows_another_model_call(agent, s.api_call_count):` at
  `agent/conversation_loop.py:1748`. `allows_another_model_call` is
  `api_call_count < max_iterations and iteration_budget.remaining > 0`, or the one-shot
  `_budget_grace_call` (`agent/iteration_budget.py:60-64`).
- Each iteration runs: `begin_iteration`, `prepare_iteration`, `route_change_offload`,
  `assemble_api_request`, `run_preflight_gate` (can `continue`/`break`/`return`), the API retry
  loop (`_run_api_retry_loop`, `agent/conversation_loop.py:1763-1769`), `apply_retry_restarts`
  (fallback/provider switch restarts with rebuilt messages), `normalize_model_response`, then
  `run_tool_round` (if tool calls) or `finish_text_response` (`agent/conversation_loop.py:1745-1794`).
  Phase verdict objects use `action ∈ {"continue","break","return"}` (e.g. `ToolRoundVerdict` at
  `agent/turn_tool_round.py:29-46`; `ApiErrorVerdict` at `agent/turn_api_error.py:35-53`).
- `run_conversation` wraps the turn with turn-scoped receipts, native image scope, steering setup;
  every exit computes `fence_result_reply`, `settle_held_final`, exports the current-turn boundary
  and `user_intervened`, and closes a durable failed-turn boundary
  (`agent/conversation_loop.py:1805-1888`, `1934-1986`).
- `IterationBudget` is a thread-safe consume/refund counter; `execute_code` refunds iterations
  (`agent/iteration_budget.py:26-47`).

**Message schema.** OpenAI-style `{"role": "system|user|assistant|tool", ...}`; reasoning content
is `assistant_msg["reasoning"]` (`agent/AGENTS.md:48-49`). Provider sidecars
(`anthropic_content_blocks`, `bedrock_content_blocks`, Codex reasoning items) ride
`assistant_message.provider_data` for byte-faithful native replay, while tool calls are normalized
deterministically (`agent/tool_call_batches.py:39-53`, `67-101`).

**Streaming.** Streaming is preferred for liveness even without display consumers; process
providers opt in; ACP and explicit disables stay non-streaming (`agent/turn_api_call.py:49-70`).
Delivery is single-writer: `stream_delivery.py` owns delta/reasoning fan-out and interim dedup
(`agent/stream_delivery.py:1-5`); `HandoffStreamHold` withholds text that may be an echoed
compaction frame until the completed reply classifies it (`agent/stream_delivery.py:25-48`,
`66-80`). Gateway stream-as-message adapters follow four invariants: prefix-stable frames,
consumer-declared final, interim metadata flag, reconcile-by-edit (`gateway/AGENTS.md:29-53`).

**Multi-step tool iteration.** `run_tool_round` (`agent/turn_tool_round.py:56-220`):

1. `validate_tool_calls` handles unknown names (auto-repair + 3-strike partial exit) and malformed
   JSON (retry, then recovery tool results) (`agent/turn_tool_round.py:87-95`;
   `agent/turn_tool_validation.py:1-8`, `98-118`).
2. Local bridge batches are split into individual calls before persistence/execution
   (`agent/tool_call_batches.py:14-64`; `agent/turn_tool_round.py:97-111`).
3. Guardrails dedupe calls and cap `delegate_task` fan-out; native replay blocks of dropped calls
   are pruned (`agent/turn_tool_round.py:103-111`; `agent/tool_call_batches.py:104-120`).
4. **Persist-before-execute**: the assistant tool-call turn is flushed to the session DB before
   any side effect; a failed append ends the turn (`agent/turn_tool_round.py:63-66`, `141-167`).
5. `agent._execute_tool_calls(...)`; guardrail halts or persistence failures end the turn with an
   explanatory row (`agent/turn_tool_round.py:186-217`).

**Stop conditions.** Text responses pass five **stop gates** that may append the answer as interim
plus a user-role nudge and continue: late language-server verdicts, owed finite-turn background
completions, verify-on-stop, a `pre_verify` hook after edits, and a kanban terminal-tool guard
(`agent/turn_stop_gates.py:3-11`, `99-118`, `135-178`, `180-200`). The candidate is kept only as a
budget-exhaustion fallback (`agent/turn_stop_gates.py:146-161`). Other stops: interrupts
(`is_interrupt_requested`), compression timeout (`agent/conversation_loop.py:212-219`, `1796-1801`),
overflow exhaustion, retry exhaustion, kernel/persistence failure.

**Parallel tool calls.** A path-aware planner splits each batch into ordered
`("parallel"|"sequential", calls)` segments (`agent/tool_dispatch_helpers.py:390-461`):

- Barriers: `_NEVER_PARALLEL_TOOLS` (interactive tools e.g. `clarify`), unparseable args,
  context-engine tools, extended-deadline tools, unknown-scope path tools, non-parallel-safe
  tools/MCP opt-out, with trace codes (`agent/tool_dispatch_helpers.py:321-387`).
- Path-scoped tools reserve canonical realpaths; reader↔reader overlap stays parallel; any writer
  overlap closes the run so the conflicting call starts a new run after it lands
  (`agent/tool_dispatch_helpers.py:442-453`; `_paths_overlap` `512-519`). Runs shorter than 2
  demote to sequential (`426-433`).
- Limits: 8 workers/batch, 420 s default batch deadline, 120 s start-order gate, approval-lock
  bounded by `approvals.timeout` ceiling (`agent/tool_executor.py:149-181`); image-gen has its own
  parallel cap (`245-269`).

**Interrupts / cancel / steering.** Interrupt state distinguishes user Stop (`explicit stop`, new
message, user interrupt) from system producers (watchdog, lease loss, shutdown), recording issuer
+ phase (`not_started` vs `in_flight`) for cancellation metadata
(`agent/interrupt_control.py:18-50`, `91-115`). A "steer" is delivered as a standalone user row
after a tool result — never mutated onto a persisted tool row, which would diverge append-only
persistence from the live request (`agent/AGENTS.md:64-68`). Undispatched steer rows are detached
before compression and reattached (`agent/turn_preflight.py:191-195`). A user Stop drops an
acknowledged steer; other interrupts drain it (`agent/interrupt_control.py:62-75`). Outer-loop
exceptions go to `handle_outer_loop_error`; `break` finalizes
(`agent/conversation_loop.py:1792-1794`).

---

## 3. Context & prompt engineering

**System prompt assembly.** Three ordered cache tiers joined by `\n\n`: `stable` (identity/SOUL,
guidance, coding brief, env hints, platform hints) → `context` (caller `system_message`, workspace
snapshot, context files) → `volatile` (skills index, MEMORY.md, USER.md, external memory provider
block, profile line, timestamp, runtime env hints) (`agent/system_prompt.py:1-9`, `850-913`).
Built once per session and reused; only compression triggers a rebuild
(`agent/system_prompt.py:916-930`; `invalidate_system_prompt` at `933-951` re-reads memory and
clears frozen plugin sections). The prompt is **byte-stable for the conversation** except
compression; mid-conversation content rides a user message or tool result, never the system prompt
(`agent/AGENTS.md:57-68`). Pinned `-s` skills live in stable; the runtime-mutable skills index
leads the volatile band so an unchanged index stays in the reused prefix
(`agent/system_prompt.py:875-876`, `896-899`).

**Prompt caching.** Default is 4 `cache_control` breakpoints: static system prefix, end of system
prompt, and the last 2 non-system messages (or last 3 without a static prefix), one shared TTL
(5m/1h) (`agent/prompt_caching.py:1-5`). Builders register exact static scaffold boundaries
(`register_stable_prefix`) and the planner places a breakpoint there instead of re-parsing markers
(`agent/prompt_cache_boundary.py:1-58`; e.g. `agent/skill_commands.py:13`, `351`). One-shot
requests already carrying markers are not re-decorated (`agent/prompt_caching.py:37-46`). Cache
warming ends on every turn exit (`agent/conversation_loop.py:1870-1872`).

**Instructions / context files / skills.**

- Context files (`AGENTS.md`, `CLAUDE.md`, `SOUL.md`, `.cursorrules`, `.hermes.md`) load from CWD
  at startup only, capped at `CONTEXT_FILE_MAX_CHARS = 20_000` with a dynamic window-scaled cap
  (`agent/prompt_builder.py:1091-1112`), and are injection-scanned: `context`-scope hits **block**
  the file (user-authored `HERMES_HOME/SOUL.md` warns and loads)
  (`agent/prompt_builder.py:99-135`). Subdirectory hints append to tool results, capped at 32,000
  chars, rejecting paths outside the working dir (`agent/AGENTS.md:69-72`).
- Skills are directories (`SKILL.md` + `references/`, `templates/`, `scripts/`, `assets/`) with
  progressive disclosure: `skills_list` returns name/description only, `skill_view` returns full
  content and linked files (`tools/skills_tool.py:1-5`). Bundled in `skills/`; heavy/niche in
  `optional-skills/` via `OptionalSkillSource` (`skills/AGENTS.md:8-12`). Authoring standard
  enforces description ≤ 60 chars and native-tool naming (`skills/AGENTS.md:24-58`).
- Slash skill commands inject as a **user message** with a registered stable prefix
  (`agent/AGENTS.md:60-61`; `agent/skill_commands.py:1-14`), preserving role alternation and cache.

**Compaction / summarisation / truncation.**

- Two layers: gateway session hygiene at 85% and the agent `ContextCompressor` (50%, configurable
  per model, failure cooldown after provider-proven overflow) (`agent/AGENTS.md:83-92`).
  Compression is the one sanctioned cache break (`AGENTS.md:18-21`).
- Algorithm: prune old tool results first (no LLM call), pick boundaries, then a structured summary
  via the `auxiliary` compression model (`agent/AGENTS.md:84-86`; `agent/context_compressor.py:1-3`);
  head/tail protection, token-budget tail, iterative summaries, scaled budgets
  (`agent/context_compressor.py:1-3`).
- **Prepare-ahead compaction** (`compression.prepare_ahead`, default on): within
  `PREPARE_BAND_RATIO = 0.12` of trigger, one background pass plans the window and summarises a
  copy (max 2 passes); live transcript/compressor untouched so cache is too. At automatic
  compaction the summary is spliced only if covered structure matches by durable `message_uid`,
  else it is discarded and compaction summarises inline (`agent/prepared_compaction.py:1-51`,
  `72-79`). A running pass is awaited rather than duplicated; stale passes on rewind are dropped
  (`agent/prepared_compaction.py:27-44`).
- **Pre-API preflight gate** measures request pressure each call, grows a managed llama.cpp window
  first (last resort), compresses when over threshold (deferring on noisy estimates, cooldown,
  review-fork pending, paused guard), and refunds the API-call/budget if no provider request was
  made (`agent/turn_preflight.py:1-8`, `89-147`, `150-220`). Native Responses/Codex compaction
  paths are provider-specific (`agent/AGENTS.md:87-88`).
- Summary stalls: a detached stalled worker stays on the pool; the single-retry route pin is a
  `ContextVar` so it reaches the retry's sync chain and cannot leak into the stalled attempt
  (`agent/context_compressor.py:93-115`).
- **Tool output.** Per-result default 100,000 chars, per-turn 200,000, preview 1,500, MCP 50,000;
  `read_file`/`skill_view` pinned to `inf` (`tools/results.py:56-71`). One truncation algorithm:
  40% head / 60% tail around a single marker (`tools/results.py:12-17`). Large outputs spill to
  `$HERMES_HOME/cache/spillover/{id}.txt` with preview + path (`tools/results.py:19-24`); budget
  scales with context window (`agent/tool_executor.py:133-147`).
- **Token budgeting.** Iteration budget + per-turn wall-clock `run_budget_seconds` (80% wrap-up
  notice appended cache-safely to the newest mutable tool row,
  `agent/conversation_loop.py:88-93`, `137-169`), plus window-scaled compression/result budgets.
- **Memory files.** `MEMORY.md`/`USER.md` enter the prompt as a **frozen snapshot at session
  start**; mid-session writes hit disk but never change the prompt (`tools/memory_tool.py:1-5`).
  Writes are approval-gated when required (`tools/memory_tool.py:85-103`). Provider plugins
  (`MemoryProvider` ABC + `MemoryManager`) fan out prefetch/sync_turn/pre-compress/session-end with
  egress scrubbing; only one external provider may be active (`agent/memory_manager.py:1-5`,
  `94-141`, `368`, `660`, `730`).

---

## 4. Tool system

**Registration and schema.** `tools/registry.py` imports every tool module listed in
`_TOOL_MODULES` in fixed order; each calls `registry.register()` at import
(`tools/registry.py:83-148`), and `scripts/check_tool_discovery.py` fails when a registering
module is unlisted (`tools/registry.py:85-86`). `ToolEntry` holds toolset, schema, handler,
`check_fn`, `requires_env`, async flag, `max_result_size_chars`, dynamic schema overrides,
execution timeout, `compat_args`, `self_checked_args`, `deadline_floor`, platform defaults,
`search_hint`, strict-args, validator (`tools/registry.py:151-185`). `check_fn` availability probes
are TTL-cached 30 s with a 60 s last-good grace window (a flapping Docker probe must not strip a
toolset mid-turn; 512 entries) (`tools/registry.py:202-220`). `tools/schemas.py` triggers
discovery; toolset membership is in `tools/toolsets.py` (`tools/AGENTS.md:7-22`, `73-80`).
Handlers return a JSON string; the sole exception is a multimodal envelope
(`tools/AGENTS.md:18-22`). Agent-level tools (`todo_list`, `memory`, `session_search`,
`delegate_task`) are intercepted by `INLINE_TOOL_EXECUTORS` before registry dispatch
(`tools/calls.py:70-71`; `agent/inline_tool_executors.py:1-8`, `380`, `447-472`).

**Dispatch path (`handle_function_call`).** `tools/calls.py:515-656`:

1. Coerce args, normalize legacy aliases, refuse hosted/blocked tools, run tool-request middleware
   (fail closed on `SdkMiddlewareError`) (`tools/calls.py:533-546`, `600-605`).
2. Tool Search bridge: `tool_search`/`tool_describe` inline; `tool_call` unwraps to the real tool
   and re-enters dispatch so every hook sees the real name; underlying call is validated against
   the deferred tool's concrete schema and session-scoped catalog (`tools/calls.py:188-241`,
   `554-587`; `tools/deferral.py:297-312`, `394-397`).
3. Pre-dispatch guards: effect fence for resumed children, `pre_tool_call` plugin hooks (modify args
   or block), ACP edit approval for `write_file`/`patch` (fails closed if guard fails)
   (`tools/calls.py:259-301`).
4. Approval snapshot frozen after approval clears; `on_tool_start` observer fires post-authorization
   (`tools/calls.py:611-623`).
5. `_execute_tool` runs `approvals.tools` policy innermost on coerced args, connector dispatch or
   MCP parked-tool revival or registry dispatch, wrapped by tool-execution middleware, under a
   per-call `_ToolGrant` bounding nested plugin tool calls (`tools/calls.py:323-358`, `397-488`).
6. `post_tool_call` observer then `transform_tool_result` hooks (first string wins, fail-open)
   (`tools/calls.py:491-508`, `648-649`). Exception bodies bounded at 2,048 chars
   (`tools/registry.py:49-80`; `tools/calls.py:651-656`). Interrupts carry issuer/phase/started
   metadata (`tools/calls.py:98-143`; `agent/interrupt_control.py:91-115`).

**Permissions / approval gates.** `approval/` is the policy engine: `approval/gate.py` owns session
state, per-session approvals, per-profile permanent allowlists, session YOLO, gateway approval
queues, and a consecutive-denial breaker (default 3) that appends a hard-stop line to deny text
without touching history (`approval/gate.py:1-12`, `66-88`, `91-133`). `HERMES_YOLO_MODE` is frozen
at import so an in-process skill cannot flip it (`approval/gate.py:61-63`). Detection
(`approval/detection/`, ~10k lines) covers patterns, wrappers, heredocs, quoted args, env split,
fetch-exec, sudo-stdin, applescript, remote VCS writes, self-repo guard. **Smart approvals** run an
LLM guardian (inspired by Codex Smart Approvals) with `APPROVE|DENY|ESCALATE`, operator
`smart_policy`, untrusted-input clauses (`approval/smart.py:8`, `30-36`, `172-233`). Terminal
guards are invoked via `_run_approval_guards` → `_check_all_guards`/`_check_preconfirmed_guards`
(`tools/terminal_tool.py:1300-1312`). Memory/skill writes have their own approval gates
(`tools/memory_tool.py:85-103`; `agent/curator.py:6-7`). Unattended surfaces fail closed.

**Sandboxing.** Terminal backends are a dispatch table: local, Docker (79 KB, egress + mount
guards), SSH, Modal (managed/direct), Daytona, Vercel Sandbox, plus plugin backends
(`terminal_backends/backends.py:1-24`, `57-82`; `tools/AGENTS.md:103-112`). All spawns go through
`environments/local.py::build_subprocess_env` / `served_profile_child_env`, stripping
launch-profile env and overlaying only target-profile secrets (`tools/AGENTS.md:122-136`).
Background teardown signals the parent first, snapshots descendants, waits grace, then
SIGTERM/SIGKILL survivors (`tools/AGENTS.md:138-147`).

**Output truncation / streaming.** Head/tail truncation, spillover persistence, per-turn budget
(`tools/results.py:1-26`, `94-120`). Results > 1,000,000 chars are flagged at commit and trimmed
once the batch unwinds (`agent/tool_executor.py:82-85`). Tool progress is flushed to the session
DB before any UI sees it (`agent/tool_executor.py:215-242`).

**Error model.** Tool errors are JSON strings bounded at the dispatch boundary; raising handlers
are sanitized/bounded (`tools/registry.py:56-80`; `tools/calls.py:651-656`). Unknown names get
per-call tool-role error results + repair with a 3-strike partial exit; malformed JSON gives
explicit retry guidance (`agent/turn_tool_validation.py:1-8`, `65-70`). System-caused cancels are
never booked as user actions (`agent/interrupt_control.py:98-115`). Session-scoped deferred
catalogs prevent bridge escape from restricted sessions (`tools/calls.py:203-235`).

---

## 5. Persistence, sessions & recovery

- **Store.** One SQLite `state.db` accessed only through `persistence_assembly.py`; Protocol repos
  in `persistence/core` + capability folders, SQLite implementation, and an in-memory reference
  implementation for contract tests (`persistence/AGENTS.md:8-12`). Lint
  `scripts/check --only backend-imports` fails outside code importing `persistence.sqlite` or
  issuing raw SQL (`persistence/AGENTS.md:50-57`).
- **Schema (v35).** `persistence/sqlite/_schema_ddl.py:127`. `sessions` (`192-262`): id, source,
  routing keys, model, `model_config`, `system_prompt`+hash, parent lineage, input/output/
  cache-read/write/reasoning token counters, cost status/source/pricing, handoff state,
  compression cooldown/fallback/ineffective counters, transport/profile, archive/pin/hide,
  `transcript_revision`, `prompt_cache_clock`. `messages` (`264-295`): role, content,
  tool_call_id, tool_calls JSON, effect_disposition, tokens, finish_reason, reasoning/codex
  variants, `observed`, `_compressed_summary`, `active`, `compacted`, `api_content` sidecar (exact
  wire bytes when different), display fields, `message_uid`/`absorbed_message_uids`/
  `tool_call_uids`. `session_model_usage` (`304-324`) aggregates tokens+cost per model/billing/task;
  `tool_attempts` (`297-302`) dedupes attempts.
- **Durable admission queue.** `session_admissions` (`331-350`): `UNIQUE (principal_id,
  target_session_id, request_id)`, `intent ∈ (queue, steer, redirect)`, `status ∈ (queued, started,
  unknown, terminal)`, `owner_epoch`/`generation` fencing, `transcript_mark` high-water mark.
  Canonical CLI/TUI/Desktop sessions admit human input and internal completion/watch events into
  this durable FIFO (`gateway/AGENTS.md:73-75`); an interrupted started turn stays `unknown` and
  pauses followers (`74-75`).
- **Leases/locks.** `compression_locks` (`453-458`), `session_turn_leases` (`460-465`),
  `runtime_epoch` (`326-330`), `worker_executions`/`worker_receipts` for cron/child/compute/kanban
  workers (`361-381`), `async_delegations` (`467-497`), `resumable_subagents` (`499-512`).
  `DurableTurnLease` refreshes every 60 s (TTL 300 s, waits 1800 s) and runs a turn-liveness
  watchdog because renewal is not progress (`agent/turn_facade_lease.py:29-30`, `71-104`).
- **History search.** FTS5 (`messages_fts`) + trigram index; tool rows are indexed by a bounded
  8,192-char prefix only and searchable separately via LIKE
  (`persistence/sqlite/_schema_ddl.py:143-159`, `816`, `936`). `session_search` has five inferred
  modes — discovery, scroll, search-in-session, read, browse — returning actual DB messages, no
  LLM calls (`tools/session_search_tool.py:1-10`). Subagent/kanban/tool sessions are hidden; cron
  is searchable but demoted below interactive to avoid BM25 "recall blindness" (`36-47`);
  per-message read/scroll caps prevent a single archived tool result blowing context (`49-61`).
- **Resume / replay.** A stopped session is reported from its journal and not revived by a read;
  `hermes --resume <id>` opens the latest compression continuation in the lineage
  (`tools/session_search_tool.py:62-65`). Turn boundary `{turn_id, current_turn_user_idx}` is
  stamped on every result beside the exact messages list it addresses
  (`agent/conversation_loop.py:1823-1829`). `resume_unanswered_history` adopts a bare/prunable user
  suffix on retry and runs `repair_message_sequence` (`agent/session_persistence.py:172-196`).
  `gateway_heartbeats` stops startup orphan sweeps reaping rows owned by a live idle backend
  (`persistence/sqlite/_schema_ddl.py:436-451`).
- **Checkpoints.** File tools call `agent._checkpoint_mgr.ensure_checkpoint(...)` before mutating a
  host path, resolved the way the file tool resolves it (container paths skipped)
  (`agent/tool_executor.py:111-130`); impl `agent/checkpoints/manager.py` (82 KB; compat shim
  `tools/checkpoint_manager.py:2-17`).
- **Crash recovery / idempotency.** Persist-before-execute (`agent/turn_tool_round.py:141-167`);
  idempotent failed-turn boundary writer that skips context-pressure/content-policy classes and
  force-redacts display metadata (`agent/conversation_loop.py:1934-1986`, `1902-1931`);
  `session_rescue.py` diverts pending messages to JSONL when the store was replaced under a live
  process (`session_rescue.py:10-23`).
- **Effect fence.** A child stopped with an unrecorded mutation is reconciled via declared readback
  adapters; unresolved mutations fence identical tool+canonical-args replay (reads and different
  calls run) until readback proves absence or the owner approves; the record stores only a 24-hex
  digest, never raw args (`agent/subagents/effect_fence.py:1-13`, `27-38`, `67-70`; refusal sites
  `tools/calls.py:267-269`, `444-445`).
- **Cron at-most-once.** `tick()` advances `next_run_at` before dispatch and stamps `pending_slot`
  in the same save; a dead owner's stamp restores once and the executions ledger blocks a second
  fire (`cron/AGENTS.md:38-42`). Interrupts before any assistant text still leave the accepted user
  row durable; the failed-turn boundary closes it so the next message does not merge
  (`agent/conversation_loop.py:1938-1956`).

---

## 6. Orchestration

- **Subagents / `delegate_task`.** Spawns child `AIAgent`s with fresh conversation, own `task_id`,
  parent toolsets minus blocked tools, focused system prompt; parent sees only the call and summary
  (`agent/subagents/spawn.py:1-12`). Single (`goal` + optional `context`, `toolsets`) or batch
  (`tasks[...]`, concurrency `max_concurrent_children` default 10) (`tools/AGENTS.md:151-155`).
  Roles: `leaf` (no `delegate_task`, `clarify`, `memory`, `send_message`, `cronjob`; keeps
  `execute_code`) and `orchestrator` (gated, `max_spawn_depth` default 1) (`tools/AGENTS.md:162-167`).
  Routing via delegation backend plugins; fails closed on unusable backend/unroutable task
  (`167-174`). Child store handle is a dedicated reference on the parent's profile store; lineage
  reserved under parent owner (`agent/subagents/spawn.py:118-140`). Child kernels keyed
  `<parent-owner>::child::<child-session-id>` and disposed on cleanup (`tools/AGENTS.md:178-179`).
  Background delegation is process-local; durable work requires cron (`179-180`). Turn stops reach
  only `_active_children`; background units survive until explicit `/stop` or session close
  (`181-187`).
- **Async delegation / parallelism.** Module-level daemon `ThreadPoolExecutor`; completion is
  pushed onto the shared `process_registry.completion_queue` so it surfaces as a NEW turn (never
  mid-turn), inheriting dedup and crash recovery (`agent/subagents/background.py:1-8`). Lanes keyed
  by `slot_key` (one call's units share a slot); pool growth bounded by submitted futures (`53-60`);
  default max async children 3 (`78`). Heartbeats use one daemon timer for all sessions
  (`tools/AGENTS.md:180`).
- **Plans / TODOs.** `todo` is an inline agent tool (`agent/AGENTS.md:51-53`; `tools/todo_tool.py`
  is the pattern) whose snapshot participates in compaction salvage
  (`agent/context_compressor.py:462-476`). No core plan-mode engine.
- **Loops / goals.** Core has iteration budget + one grace call. No general goal-judge loop in
  core; scheduled automation is cron, long-running work is background subagents or background
  terminal jobs whose `notify_on_complete` arms a watcher on the gateway loop
  (`gateway/AGENTS.md:64-71`). Finite turns track owed background completions and nudge
  (`agent/turn_stop_gates.py:180-194`).
- **Scheduling (cron + kanban).** Cron ticks every 60 s in the gateway (`cron/scheduler.py:1-4`);
  schedules are duration, "every" phrase, 5-field cron, or ISO one-shot. Per-job fields: skills,
  model/provider, pre-run script (file under `HERMES_HOME/scripts/` only), `context_from` chaining,
  `workdir`, IANA `timezone`, `grace_minutes`, multi-platform delivery (`cron/AGENTS.md:8-18`).
  Invariants: 600 s idle watchdog hard-interrupts stalled jobs; catch-up window = half period
  clamped 120 s–2 h or `grace_minutes`; pinned timezone owns the whole path; at-most-once occurrence
  accounting; per-home tick lock; headless ticks refuse rather than spawn unmanaged daemons
  (`20-50`). Tick binds served profile scope; one ticker iterates profiles sequentially (`51-63`);
  inflight state keyed `(home key, job id)` (`64-75`). Cron sessions pass `skip_memory=True` and
  run in their own session (`117-121`). **Kanban** is a durable SQLite multi-agent queue with a
  dedicated `kanban_*` toolset whose schema footprint is zero outside a task (`127-140`).
- **Batch runner.** `batch_runner.py` runs the agent over a JSONL dataset with a
  `multiprocessing.Pool`, per-batch `batch_N.jsonl`, `--resume` checkpointing, from/value
  trajectories, tool-usage stats, and toolset distribution sampling (`batch_runner.py:1-7`, `24`,
  `431`; imports `toolset_distributions` at `36-40`).

---

## 7. Model/provider layer

- **Provider abstraction.** `ProviderProfile` is a declarative dataclass for auth, endpoints, model
  capabilities, request quirks; profiles are plugins under `plugins/model-providers/<name>/`
  (bundled) and `$HERMES_HOME/plugins/model-providers/<name>/` (user override), lazily discovered
  (`providers/README.md:5-25`; `providers/base.py:1-10`). Hooks: `get_hostname`,
  `prepare_messages`, `build_extra_body`, `build_api_kwargs_extras`, `supported_reasoning_efforts`,
  `fetch_models` (`providers/README.md:66-75`). Profiles do not own client construction, credential
  rotation, or streaming (`providers/base.py:7-9`).
- **Transports / API modes.** `api_mode` selects `chat_completions`, `codex_responses`, etc.
  (`agent/AGENTS.md:14-15`); adapters live in `agent/transports/` plus provider message converters
  (`anthropic_adapter.py`, `anthropic_message_convert.py`, `codex_responses_adapter.py`); native
  Anthropic/Bedrock replay uses captured content blocks (`agent/tool_call_batches.py:94-121`).
- **Auxiliary model routing.** Curator, vision, embedding, title, session_search, compression route
  through `agent/auxiliary_client.py::_resolve_auto_route`; each task can pin
  provider/model/base_url/reasoning_effort under `auxiliary:` in config. Every physical aux attempt
  funnels through `_relay_sync_completion`/`_relay_async_completion`/`_relay_sync_stream` emitting
  `pre/post_auxiliary_call` hooks that never fire main-loop `pre/post_api_request`
  (`agent/AGENTS.md:99-105`).
- **Fallback chain.** Config-driven fallback chain with alias normalization, same-backend dedupe,
  per-entry `api_key`/`key_env` resolved through secret scope, and one shared runtime-kwargs shape
  used by CLI/gateway/TUI/cron/readiness (`hermes_cli/fallback_config.py:20-76`). Fallback
  activation rebuilds messages and re-runs preflight against the fallback window
  (`agent/turn_api_error.py:64-66`). Provider overflow preflight bypasses cooldown and fails closed
  because llama.cpp may silently truncate (`agent/turn_preflight.py:101-103`).
- **Retries / backoff / rate limits.** `FailoverReason` enum (`rate_limit`, `upstream_rate_limit`,
  `overloaded`, auth, timeout, ...) with `TRANSIENT_REASONS` and `POLICY_REFUSAL_REASONS`
  (`agent/error_classifier.py:41-84`). `handle_api_error` runs pre-classification recovery,
  interrupt/shutdown abandon, classified routing, overflow recovery, non-retryable exit, max-retries
  exhaustion (primary rebuild → fallback → terminal), and interruptible backoff
  (`agent/turn_api_error.py:1-7`, `56-120`). A bounded post-exhaustion **auto-recovery ladder** parks
  the turn with a visible countdown and re-enters retry while the provider is only temporarily away
  and no answer text reached the user: cycles default 5 with 15/30/60/60/60 s jitter, provider
  `Retry-After` up to 120 s, charged to a chat-durable outage budget (1 hour from first cycle)
  shared across turns and restarts; non-retryable classes never enter; interrupt cancels the wait
  (`agent/turn_recovery_autorecover.py:1-26`, `45-48`, `61-74`). A connect-class failure whose
  first hop refuses TCP waits for the hop (5/10/15 s ±20%, shared check, no budget spent,
  `agent.offline_wait_minutes` default 360) (`19-26`). Nous Portal rate limits are session-sticky so
  other sessions skip the attempt (`agent/turn_api_call.py:1-2`).
- **Credential pools.** Per-agent pool with same-entry 401 refresh tallies capped
  (`agent/conversation_loop.py:1726-1735`); `recover_with_pool_unless_declined` at
  `agent/turn_api_error.py:484`. Pools/fallback must be E2E'd against a temp `HERMES_HOME`
  (`agent/AGENTS.md:106-107`).
- **Token / cost accounting.** Per-session token/cache/reasoning counters + estimated/actual cost
  (`persistence/sqlite/_schema_ddl.py:216-232`), per-model per-task usage rows (`304-324`);
  `record_response_usage` (`agent/turn_api_call.py:24`); account-usage providers with declarative
  `AccountUsagePolicy` (`providers/base.py:73-101`).

---

## 8. Safety & governance

- **Approval policy.** Unattended surfaces fail closed; denial breaker escalates guardian denials without history mutation (`approval/gate.py:81-133`); permanent allowlist per profile home with a write lock (`69-79`); YOLO env frozen at import (`61-63`); gateway approval cards restricted to deny outside real paired DMs (`234-249`); cron/headless = refuse (`cron/AGENTS.md:45-50`).
- **Secret redaction.** ON by default via import-time snapshot (`HERMES_REDACT_SECRETS` ← `security.redact_secrets`) so runtime env mutation cannot disable it; routed profiles follow their own policy (`agent/redact.py:68-86`). Covers vendor token prefixes, connection strings, headers, cookies, DB URL query passwords, credential-store lines, partial private keys, vault/secret-source values, sensitive query params (`agent/redact.py:16-66`); walk depth bounded at 320 (`50-54`). Failed-turn display metadata force-redacted (`agent/conversation_loop.py:1902-1931`); context files/skills injection-scanned (`agent/prompt_builder.py:99-135`; `tools/skills_tool_plugin.py:17-20`); memory-provider egress scrub fails closed (`agent/memory_manager.py:94-99`). Gateway logs must not carry user content at INFO+ (`gateway/AGENTS.md:58-62`).
- **Path guards.** Env-file basenames blocked in shared file-safety/redaction list (`agent/redact.py:16-18`); subdirectory hints reject paths outside the working dir (`agent/AGENTS.md:71-72`); install-tree `AGENTS.md` never loaded (`71`); NT-namespace paths refused before checkpoint stat (`agent/tool_executor.py:122-126`); browser URL policy; self-repo guard `approval/detection/self_repo_guard.py`.
- **Command policy.** `approval/detection/` shell parser/wrapper analysis feeds `detect_dangerous_command`/`detect_hardline_command` (`approval/gate.py:43-46`); hardline floors cannot be skipped by `force` (`approval/floors.py`); allowlists are shell-operator aware; user deny rules; sudo-stdin guards (`approval/gate.py:49-52`). `approval/threat_patterns.py:196-256` scans content for injection with negation masking.
- **Isolation levels.** Per-call `_ToolGrant` bounds nested plugin tools (`tools/calls.py:334-395`); subagent toolsets are parent's minus blocked (`agent/subagents/spawn.py:1-8`); Kanban workers get a dedicated toolset (`cron/AGENTS.md:130-131`); plugins may run in a per-profile host process with framed JSON and typed ABC reconstruction (`plugins/AGENTS.md:118-147`); multiplex profile secrets fail closed rather than reading launch-profile env (`gateway/AGENTS.md:156-172`; `hermes_scope.py:17-24`); toolsets are session properties, not process env (`tools/AGENTS.md:196-200`).

---

## 9. Extensibility

- **Plugins.** Kinds: general (`register(ctx)` hooks `pre_tool_call`, `post_tool_call`, `pre_llm_call`, `post_llm_call`, `on_session_start`, `on_session_end`, tools, CLI subcommands, locales), memory provider, model provider, context engine, image-gen, delegation, cron providers, platform adapters (`plugins/AGENTS.md:84-92`). `discover_plugins()` runs as a side effect of importing `tools/schemas.py`; mid-run load paths force a sweep + activation summary (`94-104`). Plugins never import core internals; a boundary lint fails on new core↔plugin crossings (`AGENTS.md:138-140`; `plugins/AGENTS.md:7-15`). Catalog `plugin-catalog/*.yaml` with mandatory 40-hex SHA pin and kill list (`65-82`). `plugins.isolation: host` runs non-bundled plugins out of process with `RemotePluginContext`; `HOST_UNSUPPORTED_CTX_METHODS` is the single table for runtime refusal and static audit (`118-147`).
- **MCP.** Full client in `tools/mcp/` (models, manager, connection, transport, handlers, policy, schema, errors, elicitation, auth, events, runtime). Per-profile trust keyed by home; secondary profiles never adopt launch-profile trust (`tools/AGENTS.md:133-136`). Parked MCP tools are listable and revived lazily on call with scope re-validation (`tools/calls.py:159-185`, `457-473`). MCP results get a tighter 50k spillover threshold (`tools/results.py:66-91`).
- **Skills.** User-authorable and self-improving: `skill_manage` creates/patches skills in `~/.hermes/skills/` (`tools/skill_manager_tool.py:1-8`) with guards (pinned, background review, curator consolidation, path redirect) (`41-52`). **Curator** auto-transitions agent-created skills active→stale→archived by usage, optionally forks an auxiliary AIAgent to pin/archive/consolidate/patch; only `created_by:"agent"` skills are touched, never deleted (archive only), pinned bypasses all auto-transitions and LLM review, and the fork never touches the main session's prompt cache (`agent/curator.py:1-7`, `42-46`; `skills/AGENTS.md:64-81`).
- **Hooks, commands, config.** Lifecycle plugin hooks + tool middleware (`tool_request`, `tool_execution`), `pre_verify`, `transform_tool_result`, `on_tool_start`, observers (`tools/calls.py:98-143`, `244-256`; `agent/turn_stop_gates.py:54-78`); observers fail open, pre-dispatch guards block/modify args. Plugin CLI commands via `ctx.register_cli_command`; slash registry in `hermes_cli/` mixins with `_IDLE_COMMANDS`/`_PLAIN_COMMANDS` tables (`plugins/AGENTS.md:88`; `gateway/AGENTS.md:15-17`). `ConfigLayer` (user raw, effective, managed overlays, defaults + `${VAR}` + model keys) (`hermes_cli/config_store.py:45-55`); `config.yaml` for non-secret settings, `.env` secrets only; one atomic writer with comment preservation and fail-closed unreadable guards (`hermes_cli/AGENTS.md:78-107`).
- **Evals.** `evals/` holds live-model probe harnesses (compaction, prompt caching sibling, provider fallback/wire, tool search, token accounting, plugin isolation, ...).

---

## 10. Unique logic & design patterns worth capturing

1. **Persist-before-execute tool rounds** (`agent/turn_tool_round.py:63-66`, `141-167`). Flush the assistant tool-call row before any side effect; failed append ends the turn. Why: restart can never resume a session missing a mutation that happened, nor execute twice from stale state. Portability: Cosmo journals `outcome` after verification (`session.ex:2788-2798`), `approval` before asking (`session.ex:1867-1871`), and `started` (`1722-1725`); making pre-execution ordering an explicit invariant for every round closes the remaining window.
2. **Path-reservation parallel batch planner** (`agent/tool_dispatch_helpers.py:321-387`, `390-461`, `472-519`). Classify each call, reserve canonical paths, keep reader↔reader concurrent, close on writer overlap, demote singletons; trace codes debug serialization without leaking args/paths. Portability: maps cleanly onto Elixir segments before `Task.Supervisor.async_nolink`; Cosmo currently supervises each call independently (`session.ex:2672-2679`, `2701-2734`) with no overlap planner.
3. **Compression is the only sanction cache break, with cheap boundary verification** (`AGENTS.md:18-21`, `agent/AGENTS.md:57-68`, `agent/prompt_cache_boundary.py:1-58`, `agent/prompt_caching.py:1-5`, `agent/prepared_compaction.py:10-25`). Stable prompt, volatile tail, registered scaffold prefixes, `message_uid`-vouched splices, nothing else mutated mid-conversation. Portability: Cosmo renders one prompt per request (`provider/prompt.ex:51-75`) so breakpoints would be provider-level; prepare-ahead fits Cosmo's journal because compaction already chooses a `through` seq (`compaction.ex:5-14`, `66-77`).
4. **Effect fence for uncertain side effects** (`agent/subagents/effect_fence.py:1-13`, `27-38`, `67-70`; refusal sites `tools/calls.py:267-269`, `444-445`). Readback adapters reconcile unrecorded mutations; unresolved ones refuse only identical tool+canonical-args digest; durable record holds only the digest. Portability: Cosmo already records unknown outcomes (`session.ex:1783-1787`) and journal records; a digest fence on `started`+`outcome` pairs is directly feasible.
5. **Durable turn lease + liveness watchdog; renewal is not progress** (`agent/turn_facade_lease.py:1-9`, `29-30`, `41-66`, `71-104`, `106-114`; schema `persistence/sqlite/_schema_ddl.py:460-465`). One process load→run→flush per shared session; a separate watchdog hard-interrupts a silent stall. Portability: Cosmo serializes via GenServer + `:global.trans` per session (`agent.ex:655`, `warden.ex:37-39`); a cross-node lease row extends this to multi-node hosts.
6. **Denial circuit breaker on LLM smart approvals** (`approval/smart.py:172-233`, `approval/gate.py:81-133`). LLM guardian `APPROVE|DENY|ESCALATE`; after N consecutive denials the deny text escalates to a hard-stop as tool-result text — no history mutation/cache break, no interrupt storm. Portability: sits in a Cosmo `before_tool` guard (`hooks.ex:18-28`) without kernel changes.
7. **Stop gates before ending a text turn** (`agent/turn_stop_gates.py:3-11`, `99-118`, `135-200`). Late LSP verdicts, owed completions, verify-on-stop, `pre_verify`, kanban terminal guard can convert a "final" into interim+nudge while keeping the candidate as fallback. Portability: Cosmo's `stop` hook (`hook.ex:36-37`, `session.ex:1614-1633`) is the natural host; Cosmo's verify port already evaluates edits.
8. **Prepare-ahead compaction with structural splice validation** (`agent/prepared_compaction.py:1-51`, `72-79`; `context_compressor.py:93-115`). Background pass on copies; commit only if covered structure matches durable UIDs; await a running pass; drop stale on rewind. Portability: Cosmo compacts one model request at turn end (`session.ex:2318-2396`, `compaction.ex:66-77`); journal seq/`through` makes structural matching trivial.
9. **Outage ladder with durable per-chat budget and offline-hop wait** (`agent/turn_recovery_autorecover.py:1-26`, `45-48`, `61-74`). Park + visible countdown; cycles charged to a shared one-hour durable budget across turns/restarts; first-hop TCP probe distinguishes own-network loss from provider outage without spending retry budget. Portability: Cosmo has capacity/outage windows and `park` holding the kernel node (`session.ex:2502-2556`, `2598-2626`); a durable per-chat budget and first-hop probe are incremental.
10. **Per-profile scope ContextVar with fail-closed secrets** (`hermes_scope.py:1-24`; `AGENTS.md:124-128`, `gateway/AGENTS.md:156-172`, `agent/AGENTS.md:136-141`). One `ScopeState` carries home+secrets+terminal scope; children inherit via context copy; missing scope raises instead of reading `os.environ`. Portability: Elixir process context could carry an immutable scope for multi-workspace/profile nodes; Cosmo currently passes an explicit context map (`agent/tools.ex:12-22`).

---

## 11. Weaknesses, footguns, anti-patterns observed

- **Legacy monoliths vs the size ratchet.** Despite `AGENTS.md:105-106`, `agent/agent_init.py` (113 KB), `agent/agent_runtime_helpers.py` (172 KB), `agent/turn_context.py` (104 KB), `agent/conversation_compression.py` (4,118 lines), `agent/context_compressor.py` (4,930 lines), `gateway/run.py` (253 KB) remain; package moves leave compat shims (`tools/approval.py:1-34`, `tools/checkpoint_manager.py:1-34`) that add indirection.
- **Version-compat seams and runtime fallbacks.** Many `hasattr`/`getattr` and `importlib.import_module` fallbacks for older cached processes (`agent/tool_executor.py:77-80`, `tools/calls.py:35-50`, `agent/curator.py:30-38`). Each is documented, but the aggregate complicates static reasoning and risks silent version skew; gateway carries `code_skew` checks.
- **Prompt-cache invariant enforced by review, not types.** `agent/AGENTS.md:57-63` requires every mid-conversation injection ride a user row or tool result; new contributors touching the system prompt or tool list can invalidate the prefix cache for every user (`AGENTS.md:18-21`), caught only for stock surfaces by the prompt snapshot test (`26-28`).
- **Runtime-patchable resolution as a public contract.** `agent/conversation_loop.py:3-6` states callers patch symbols on `run_agent`; phase helpers resolve lazily (`agent/turn_preflight.py:104-108`; `agent/turn_tool_round.py:67`). This couples tests/monkey-patching to internal resolution and makes moves risky.
- **Observer failures are silent by default.** Many `try/except: pass` or `logger.debug(exc_info=True)` on hook/middleware paths (`tools/calls.py:111-112`, `141-142`, `297-298`, `506-508`, `630-631`); keeps the loop alive, but a misconfigured plugin can silently stop observing/modifying.
- **Heuristic approval engine is inherently bypassable or noisy.** `approval/detection/patterns.py` (1,915 lines) + parsers analyze shell quoting/wrappers/env splits; unusual constructs can evade or false-positive. Docs record live incident classes (gateway stream duplicates `gateway/AGENTS.md:31-56`; cron timezone/owner bugs `cron/AGENTS.md:20-44`). Default posture asks only on matches/rules/smart approval, so safety depends on configuration.
- **Process-local orchestration durability gaps.** Background delegation/subagents are process-local; only cron or persisted terminal background jobs survive restart (`tools/AGENTS.md:179-180`; `cron/AGENTS.md:124-125`). Resumable subagents/effect fences exist but are complex (46 modules under `agent/subagents/`).
- **Global state guarded by convention.** `_last_resolved_tool_names` is a process-global saved/restored around child runs (`agent/AGENTS.md:73-75`; `tools/AGENTS.md:68-69`); several caches/registries are module-level with locks on documented paths — a missed save/restore under concurrency can mis-scope a child.
- **GIL-bound tool concurrency.** `concurrent.futures` thread workers (`agent/tool_executor.py:11-12`, `149`) help I/O-bound tools but serialize CPU-heavy tool work, unlike Cosmo's isolated executor/process model.
- **Surface sprawl.** ~758 `hermes_cli/` modules, ~80 `gateway/run_*.py`, bilingual/verbose doc references; onboarding cost is high even with per-area `AGENTS.md`.

---

## 12. Contrast with Cosmo

Read for this section: `cosmo_host/AGENTS.md:1-177`, `docs/architecture.md:1-79`, `cosmo_host/lib/cosmo_host/agent.ex`, `cosmo_host/lib/cosmo_host/agent/session.ex`, `cosmo_host/lib/cosmo_host/agent/supervisor.ex`, `provider/`, `tools/`, `journal/`, `policy.ex`, `policy/rules.ex`, `compaction.ex`, `memory.ex`, `learning.ex`, `goals.ex`, `curator.ex`, `skills.ex`, `verifier.ex`, `workspace.ex`.

**What Cosmo is.** Elixir/OTP Phoenix host where the turn is decided by a **proved turn kernel** running as a separate OS process over framed JSON (`docs/architecture.md:20-29`; `session.ex:1-29`), with Rust NIFs (`cosmo_native`, `fs_*`, redaction) and a `cosmo_executor` confinement crate (`docs/architecture.md:20-33`). Each session is a `GenServer` (`session.ex:1-29`, `31`) holding a journal and a FIFO action queue; every tool call passes the kernel gate, a byte-level verifier (`verifier.ex:1-11`), and the workspace jail. `Supervisor` builds a `rest_for_one` tree with sessions under a `DynamicSupervisor` and between-turn workers behind a separate `TreeKeeper` restart budget (`supervisor.ex:16-78`) — stronger crash isolation than Hermes's single Python process.

**Concrete gaps (Cosmo lacks X / has Y):**

1. **Multi-provider profiles, fallback chain, aux routing, cost accounting.** Cosmo has a `Provider` behaviour with capacity/outage semantics and idempotent digest (`provider.ex:1-38`, `122-144`) and two concrete providers plus scripted (`provider.ex:99-115`). There is no config-driven provider profile registry (Hermes: `providers/README.md:5-25`, hooks `66-75`), no fallback chain with credential readiness (Hermes: `hermes_cli/fallback_config.py:20-76`), no auxiliary-model routing for summarisation/titles/etc. (Hermes: `agent/AGENTS.md:99-105`), and no credential pool. Cosmo usage is input/output tokens only (`session.ex:2470-2482`); Hermes tracks cache read/write, reasoning tokens, estimated/actual USD cost, and per-model per-task rows (`persistence/sqlite/_schema_ddl.py:216-232`, `304-324`). Cosmo has `set_provider` operator switch across restarts (`agent.ex:165-183`, `session.ex:254-263`) and journals the dispatch for resume (`session.ex:474-481`) — Hermes has no journaled dispatch-resume; Cosmo should keep that model and add a profile/fallback layer rather than adopt Hermes's process-local credential stack.
2. **Layered context management: pruning, spillover, prepare-ahead, pressure gates.** Cosmo compaction is one summary request triggered by a **byte** threshold (default 40,000 bytes, `compaction.ex:3-5`, `17`), chunked with a `summary` record carrying `through` seq (`compaction.ex:5-14`, `66-77`, `90-130`), executed beside the turn (`session.ex:2318-2396`). It has no tool-result pruning pass, no spillover-to-disk with preview path (Hermes: `tools/results.py:19-24`, `56-71`), no pre-API preflight gate (Hermes: `agent/turn_preflight.py:89-147`), no prepare-ahead background pass with structural validation (`agent/prepared_compaction.py:1-51`), and no provider-reported token accounting driving thresholds. Prompt caching: Cosmo renders a full prompt per request (`provider/prompt.ex:51-75`) with a random header tag (a strength against spoofing, `15-18`, `90-97`) and no breakpoints; Hermes engineers 4 breakpoints, byte-stable system prompt, volatile-tail order, and registered scaffold boundaries (`agent/prompt_caching.py:1-5`, `prompt_cache_boundary.py:1-58`). Cosmo's 65,536-byte ceiling with oldest-drop and pinned latest user input (`provider/prompt.ex:7-11`, `23-29`) is a clean analogue of Hermes's budgeted transcripts.
3. **Path-aware parallel tool batch planning.** Cosmo launches every tool call as an independent supervised task (`session.ex:2672-2679`, `2701-2734`) after per-call gate/verifier (`2672-2694`); the kernel launches a list (`session.ex:1336-1337`). There is no planner reserving paths or serializing writer overlaps, and no head/tail truncation+spillover policy beyond `Frame.cap_result` and workspace caps (`workspace.ex:44-60`). Hermes's planner (`agent/tool_dispatch_helpers.py:390-461`) and results layer (`tools/results.py:1-26`) are the clearest concrete gaps. Cosmo's `ToolStream` (`tool_stream.ex:1-21`) is ahead of Hermes on streaming masking of secrets split across chunks (Hermes redacts at result time).
4. **MCP and plugin extensibility.** Cosmo carries skills as **data** with manifest sha256 verification (`skills.ex:1-24`, `30-47`), a deferred kept-tool bridge (`tools/bridge.ex:1-11`, `34-64`), and composable guard hooks at three points (`hook.ex:1-40`; `hooks.ex:12-28`). It has no MCP client, no plugin loader/ABC system, no out-of-process plugin host, no plugin catalog. Hermes's `tools/mcp/` and `plugins/` are the biggest extensibility contrast. Conversely Cosmo skills are immutable carried data verified byte-for-byte; Hermes lets the agent create and patch its own skills (`tools/skill_manager_tool.py:1-8`) with a background curator (`agent/curator.py:1-7`) — Hermes is more self-improving at runtime, Cosmo is more auditable. Cosmo's `Learning` review every 10 turns (`learning.ex:8-16`, `31-45`) is similar in spirit but targets memory/lessons.
5. **Safety/governance differences.** Cosmo's policy is compact and fail-closed: builtin regex deny list for shell root delete/format/raw device/fork bomb and `.git`/`.env` write denies (`policy.ex:77-133`); operator rules by tool name, with unreadable/malformed/workspace-resident rules denying all tools for the turn (`policy/rules.ex:1-14`, `33-57`, `78-101`); approval durable before the operator sees it and re-asked under the same id after restart (`session.ex:1650-1654`, `1867-1871`); shell exists only with a workspace and working `bwrap` or guests (`tools/shell.ex:24-35`) and defaults to ask (`60-69`); the verifier enforces byte-for-byte tool descriptors and gate checks fail closed (`verifier.ex:1-11`, `36-42`, `55-66`); workspace edits compare-and-swap on read hashes and only on shown lines (`workspace.ex:1-16`); secrets are byte-masked by a Rust NIF before verification/output caps (`redact.ex:1-13`; `session.ex:2740-2745`) and streaming chunks mask split secrets (`tool_stream.ex:12-17`). Hermes has a far broader *heuristic* command/detection engine (~10k lines under `approval/detection/`), smart LLM guardian + denial breaker (`approval/smart.py:172-233`; `approval/gate.py:81-133`), per-profile permanent allowlists, context-file/skill injection scanning (`agent/prompt_builder.py:99-135`), and egress secret redaction with profile policy (`agent/redact.py:68-86`; `agent/memory_manager.py:94-141`). Cosmo lacks: LLM smart pre-approval, a denial breaker, injection scanning for manifest-carried skills (memory does scan at `memory.ex:21-32`, `61-77`), and external-memory egress scrubbing. Cosmo is ahead on verifier-enforced call/result integrity and bwrap confinement.
6. **Session persistence/recovery model.** Cosmo journals append-only CRC-32 framed JSON arrays, one durable file per session with OS lease and torn-tail cut (`journal/file.ex:1-27`, `39-43`, `44-60`), plus an optional continuum-ledger journal whose receipt ids are zero-padded sequence numbers so retries overwrite (`journal/ledger.ex:1-6`, `18-38`, `57-60`), `history_search` across journals (`journal/file.ex:78-87`), and `Warden` `:global.trans` serialization of stopped-session writes (`warden.ex:1-12`, `37-39`, `52-89`). Idempotent input keys exist (`agent.ex:69-71`; `session.ex:153-166`, `1911-1916`). Hermes uses a central SQLite store with durable admissions, FTS5 search, lineage markers, turn leases, compression locks, worker receipts, and a JSONL rescue path (`persistence/sqlite/_schema_ddl.py:331-350`, `453-512`; `session_rescue.py:10-23`). Cosmo has stronger per-session crash framing/write atomicity; Hermes has cross-session querying (FTS5, lineage trees, demotion) and durable multi-process admission/leases. Cosmo's `history_search` is a linear scan across journals (`journal/file.ex:80-87`) — no index; an ETS/SQLite index over journals or receipts would close that gap without changing the write format.
7. **Streaming and turn concurrency model.** Cosmo's provider call returns one complete response (`provider.ex:5-6`, `72-77`) polled by a supervised task (`provider/muse.ex:1-24`, `80-110`); streaming exists only for shell output (`tool_stream.ex:1-21`). Hermes streams model deltas with single-writer delivery and handoff holds (`agent/turn_api_call.py:49-70`; `agent/stream_delivery.py:1-5`). Cosmo's between-turn workers are supervised GenServers (`supervisor.ex:16-78`); Hermes uses in-process threads + module globals with locks (`agent/subagents/background.py:47-60`, `agent/turn_facade_lease.py:41-66`). Cosmo's supervision is cleaner for long-lived tasks; Hermes is lower-latency for interactive token streaming. Portability: Cosmo can add chunked provider callbacks while keeping the journaled `dispatch` record authoritative for idempotency.
8. **Hooks / guard composition.** Cosmo's `Hook` guards at `before_model`/`before_tool`/`stop` with first-deny-wins, any-ask, sequential rewrites, and fail semantics (crash in `before_tool` denies; crash in model/stop is ignored) (`hook.ex:1-40`; `hooks.ex:44-68`). Hermes has a larger hook surface (pre/post tool, middleware, transform, lifecycle, pre_verify, auxiliary) via `hermes_cli/lifecycle.py` and `plugins/` (`tools/calls.py:98-143`, `244-301`; `agent/turn_stop_gates.py:54-78`). Cosmo's typed guards are a compact design worth keeping; Hermes's middleware-with-arg-rewrite and transform_result stages are worth borrowing.
9. **Goals and scheduled work.** Cosmo has first-class `Goals` judged per completed turn with no tools; verdicts `done/blocked/needs_user/continue/wait`, default 20 turns (max 100), 3 unreadable verdicts pauses, failures retried with growing delay (`goals.ex:1-14`, `25-37`), and `attention/1` surfaces waiting sessions (`agent.ex:278-338`). Hermes implements autonomous loops outside core via cron + background subagents + kanban workers (`cron/AGENTS.md:127-140`), with strong at-most-once/timezone/idle-watchdog invariants (`cron/AGENTS.md:20-50`). Cosmo's `Scheduler` persists keyed records via ledger or atomic file (`scheduler.ex:1-23`, `49-77`) but lacks Hermes's cron-expression/catch-up/timezone machinery. Complementary: Cosmo has in-session goal judging; Hermes has robust calendar semantics.
10. **Documentation of invariants.** `cosmo_host/AGENTS.md:1-177` is generic Phoenix/Elixir boilerplate (no agent-engine invariants, file map, or verification commands beyond `mix precommit`). Hermes's root and per-area `AGENTS.md` encode design rules, message-flow invariants, caching rules, test rules and module maps (`AGENTS.md:8-169`; `agent/AGENTS.md:1-151`; `persistence/AGENTS.md:1-57`). Adding an agent-engine invariants section to Cosmo docs is low-cost and would encode invariants currently only in module docstrings (`session.ex:5-28`, `workspace.ex:5-26`).

**Summary contrast.** Cosmo is structurally stronger in deterministic turn control (proved kernel + verifier + workspace CAS + bwrap jail + CRC-framed journal + supervised tree); Hermes is structurally stronger in breadth and adaptive context economics (provider plugins/fallback/aux routing, prompt caching and prepare-ahead compaction, path-aware parallel tools, MCP/plugin ecosystem, self-improving skills curator, rich approval/smart-guardian engine, FTS session search). Highest-leverage transfers for Cosmo: (a) prepared/structural compaction ahead of the turn, (b) path-reservation parallel tool planning, (c) an effect fence + readback for unknown outcomes, (d) durable goal/outage budgets. Keep from Cosmo in any hybrid: kernel-verified tool gate, byte-exact skill manifest verification, and the NIF redactor/stream masking.
