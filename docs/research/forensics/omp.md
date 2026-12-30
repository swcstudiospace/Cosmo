# Forensic Analysis: Omp (Oh My Pi lineage / Continuum fork)

Reviewed project: `/data/administrator/src/repos/superintelligence`
Reviewed on: 2026-12-30/31 (Cosmo repo snapshot `9a3a07cb` read for contrast).
All paths below are relative to `/data/administrator/src/repos/superintelligence` unless prefixed `cosmo_host/` or `docs/...` for the Cosmo repository.

---

## 1. Snapshot & architecture

**Snapshot**

- Repository identity: `origin = https://github.com/swcstudiospace/continuum.git`, `upstream = https://github.com/can1357/oh-my-pi.git` (verified via `git remote -v`). README attributes the lineage: Oh My Pi by Can Bölük/Stencil Labs, itself a fork of Pi by @mariozechner (`README.md:23`, `README.md:102`). Continuum is described as "the Oh My Pi agent harness rebuilt on the Graph Phase Continuum" (`README.md:30-37`).
- Commit: `96092401ef7d9c32ae4045c7d063261038bdce37` on `main`, `2026-12-31 06:38:12 +1100`, merge of PR #57 `feat/continuum-composer`.
- Working tree was dirty during review: modified `packages/coding-agent/src/continuum/settings.ts`, `packages/coding-agent/src/modes/default-changes.ts`, `packages/coding-agent/test/continuum/appearance.test.ts`; untracked `.gsd/`, `.swarm/`. This snapshot is not pristine.
- Package version `19.8.15` across agent/ai/catalog/coding-agent/continuum/mnemopi/schema/snapcompact (`packages/coding-agent/package.json:3`); installed CLI reports `omp/19.9.0` (`/home/administrator/.local/bin/omp --version`). The package bin is named `continuum` (`packages/coding-agent/package.json:30-31`), though compatibility shims still remap `__omp_worker_` to `__continuum_worker_` (`packages/coding-agent/src/cli.ts:546-550`).
- License: AGPL-3.0-only with preserved MIT notices for upstream authors (`packages/coding-agent/package.json:17-25`, `packages/coding-agent/README.md:55-57`).

**Stack & layout**

- TypeScript on Bun; native code in Rust (`crates/`, `packages/natives`), plus Python/JS embedded eval kernels. README claims "60+ providers · 31 built-in tools · 14 lsp ops · 28 dap ops · ~80k lines of Rust core" (`README.md:25`). `natives` are NIF/addon-backed modules plus Rust tasks (e.g. snapcompact PNG rendering via `renderSnapcompactPng` from `@swcstudio/continuum-natives`, `packages/snapcompact/src/snapcompact.ts:54`).
- Workspace packages (`packages/`): `agent` (loop core), `ai` (provider/model layer), `coding-agent` (CLI + session + tools + TUI), `continuum` (`@swcstudio/continuum-kernel`, loop-free iteration/step driver), `snapcompact` (bitmap compaction), `mnemopi` (memory backend), `metaharness` (benchmarks), `catalog`, `natives`, `schema`, `wire`, `tui`, `stats`, `utils`, plus `browser-relay`, `collab-web`, `typescript-edit-benchmark`.
- `coding-agent/src` module map (`packages/coding-agent/DEVELOPMENT.md:93-119`): `cli/`, `commands/`, `modes/` (interactive TUI, print, RPC, ACP), `session/` (AgentSession, JSONL session tree), `config/` + `registry/`, `secrets/`, `tools/`, `exec/`, `eval/`, `lsp/`, `dap/`, `task/`, `irc/`, `goals/`, `plan-mode/`, `web/`, `mcp/`, `extensibility/`, `capability/`, `diagnostics/discovery`, `advisor/`, `autolearn/`, `memories/`, `memory-backend/`, `mnemopi/`, `hindsight/`, `internal-urls/`, `collab/`, `continuum/`.

**Entry points & process model**

- `cli.ts` → `runCli(argv)` (`packages/coding-agent/src/cli.ts:546`); `cli.ts` is also a worker host: multiple hidden worker selectors (`__continuum_worker_tiny_inference`, `_stats_sync`, `_tab`, `_js_eval`, `_stt`, `_tts`, `session_lease`, `subagent`, `transcript_index`, `mnemopi`, `daemon`, etc., `packages/coding-agent/src/cli.ts:234-254`) and `declareWorkerHostEntry()` (`cli.ts:35,629`).
- `main.ts runRootCommand` (`packages/coding-agent/src/main.ts:1804`) wires theme/settings/models and calls `sdk.ts createAgentSession` (`packages/coding-agent/src/sdk.ts:2203`), which constructs `AgentSession` (`packages/coding-agent/src/session/agent-session.ts:1501`). Boot flow documented at `packages/coding-agent/DEVELOPMENT.md:67-91`: `InteractiveMode`, `runPrintMode`, `runRpcMode`.
- Process model: one Bun CLI process hosting many worker threads/subprocesses and native bindings; subagents spawn as worker-thread/subprocess-capable task runs (`packages/coding-agent/src/task/executor.ts:5554`; `packages/coding-agent/src/cli.ts:245-252`), and the kernel drives phases instead of recursive loops (`packages/agent/src/agent-loop.ts:1748`, `packages/continuum/src/drive.ts:1-38`).

---

## 2. Core agent loop

**Entry points.** `agentLoop` adds prompts and runs (`packages/agent/src/agent-loop.ts:805-833`); `agentLoopContinue` resumes context whose tail is a user/toolResult or an unpaired tool-call assistant (`agent-loop.ts:889-958`); `unpairedToolCallTail` defines resumable shapes (`agent-loop.ts:849-864`). `runLoop` wraps an OTEL invoke-agent span (`agent-loop.ts:1327-1373`); `runLoopBody` is the loop (`agent-loop.ts:1490`).

**Turn lifecycle.**

- A deadline is armed in bounded timer slices to avoid 32-bit timeout overflow (`agent-loop.ts:1503-1523`).
- The loop is a continuum of three phases — `turn` (model request), `tools` (settle reply + select next input), `followUp` (stop boundary) — driven by `drive<TurnPhase, void>` (`agent-loop.ts:1745-1765`, `2180-2200`).
- Steering/asides/follow-ups are separate queues: `getSteeringMessages` at start/turn-end/follow-up (`agent-loop.ts:1560-1567`, `2145-2164`, `2215-2240`), asides resolved lazily via thunks (`resolveAsides`, `agent-loop.ts:1420-1436`), follow-ups drained at `followUp` (`agent-loop.ts:2216-2248`).
- `afterTurn` chooses `TURN` while `hasMoreToolCalls` or pending steering, else `FOLLOW_UP` (`agent-loop.ts:1749-1752`).

**Message schema.** Provider messages are in `packages/ai/src/types.ts`: `UserMessage` (`:1775`), `AssistantMessage` (`:1926`, with content blocks Text/Thinking/RedactedThinking/ToolCall/Image etc., `usage`, `stopReason`, `stopDetails`, `errorId`, `errorStatus`, provider metadata), `ToolResultMessage` (`:2054`), `Message` union (`:2101`). Loop-level `AgentMessage` adds context/summary roles (`packages/agent/src/types.ts`). Agent events are a discriminated union (`packages/agent/src/types.ts:1342-1371`): `agent_start/end`, `turn_start/end`, `message_start/update/end`, `tool_execution_start/update/end`, `tool_stream_update`.

**Streaming.** `streamAssistantResponse` (`agent-loop.ts:2481-2600+`) prepares provider call, resolves API key per service tier, passes `signal`, `toolChoice`, `reasoning`, `apiKey`, `metadata`, `liveSteering`, and wraps the stream in `wrapInbandToolStream` when the model uses an owned/in-band tool dialect (`agent-loop.ts:2662-2680`). Partial assistant state is cloned incrementally per event (`snapshotAssistantMessageIncremental`, `agent-loop.ts:610`; event snapshots at `658`). Tool argument deltas open `AgentToolArgStream`s (`agent-loop.ts:2686-2700`) and tool calls can be speculatively launched from partial streams (`SpeculativeOperationCoordinator`, `agent-loop.ts:2688-2700`; policy in `packages/coding-agent/src/task/speculative-launch.ts`).

**Multi-step tool iteration & stop conditions.**

- A turn is runnable when `stopReason` is `toolUse` or `stop` and it contains tool calls (`runnableStop`, `agent-loop.ts:1973`); `length`-truncated turns must NOT execute trailing tool calls — they are paired with placeholder results and optionally re-prompted (`agent-loop.ts:1953-1967`, `2058-2107`).
- Caps: `MAX_PAUSED_TURN_CONTINUATIONS = 8` (`agent-loop.ts:176-180`), `MAX_CUT_TOOL_CALL_CONTINUATIONS = 3` (`agent-loop.ts:182-190`), `MAX_SOFT_TOOL_ESCALATIONS = 3` (`agent-loop.ts:192-199`).
- Soft tool requirements (e.g. "must call yield") inject reminders, skip detour side effects with `skipped` results, then escalate to forced `tool_choice` (`agent-loop.ts:1975-2030`); a terminal tool result abort (`TERMINAL_TOOL_RESULT_ABORT_REASON`, `agent-loop.ts:256-263`) stops before the next provider call (`agent-loop.ts:2116-2120`) and is treated as graceful in `emitTurnEnd` (`agent-loop.ts:963-982`).
- Harmony leak mitigation aborts/retries or truncates-and-resumes GPT-5 leaked tool calls with escalating caps (`agent-loop.ts:1848-1900`).
- `error`/`aborted` replies synthesize placeholder tool results for pairing (`agent-loop.ts:1890-1945`).

**Parallel tool calls.**

- `executeToolCalls` (`agent-loop.ts:3748-3765`) launches **every call at once**; ordering constraints are exposed as `ctx.toolCall.earlierSettled(matches)` (`agent-loop.ts:3871-3893`, `4176`). Effects are resolved per call (`resolveToolEffect`, `agent-loop.ts:141-155`; unknown tool treated as `read` and runs nothing), so read-only calls proceed concurrently while later writes/execs wait on earlier effects only when a tool asks.
- Result messages are held until all earlier calls have results so history always pairs in assistant call order, while `tool_execution_end` fires as each settles (`agent-loop.ts:3740-3747`, `3960-3990` `flushResultMessages`).
- Two signal classes: interruptible waits (wait/vibe) see external + steering + IRC aborts; side-effecting foreground tools see only the external signal plus a cooperative `steeringSignal` they may honor (auto-background) (`agent-loop.ts:3793-3815`). A pre-existing steering interrupt skips not-yet-started interruptible tools except interrupt handlers (`agent-loop.ts:4039-4053`).
- Tool `beforeToolCall` can block, add passive context, or revise args; revised args are re-validated and baked into the message before any snapshot (`prepareToolCallDispatch`, `agent-loop.ts:3583-3690`); `afterToolCall` can rewrite results (`agent-loop.ts:4230-4250`).

**Interrupts / cancel / pause.**

- Native `AbortSignal` propagates into provider calls and tools; a process-wide pause gate parks at turn boundaries and before tools without aborting (`packages/agent/src/pause.ts`; `agent-loop.ts:1774-1777`, `4058-4072`).
- Session surface: `agent.session.steer()` queues a steer (`packages/coding-agent/src/session/agent-session.ts:13845-13883`), `followUp()` queues after the run would stop (`agent-session.ts:13911-13962`), `abort()` cancels controllers, detaches auto-backgroundable tools, waits for idle, and persists tool results that ended while disconnected (`agent-session.ts:16342-16430`). `resume()` converts an interrupted turn into a manual-continue directive (`agent-session.ts:12155-12176`).

---

## 3. Context & prompt engineering

**System prompt assembly.** `buildSystemPrompt` (`packages/coding-agent/src/system-prompt.ts:772-1300`) renders a template engine document with `{% if %}`, `{% for %}`, blocks and slots. Bundled template: `packages/coding-agent/src/prompts/system/system-prompt.md` (284 lines) with conditional UI/format guidance (`:1-52`), personality (`:54`), `<skills>` / always-apply rules / domain rules (`:60-89`), internal URL listing (`:91-103`), tool inventory or compact name list (`:87-98`), tool commands (`:100-107`), scratchpad (`:110-114`), tool policy (`:116+`), delegation tiers (`:183-199`), verification (`:214-220`), and LSP rules.

- Preparation runs in parallel with a 5-second deadline (`SYSTEM_PROMPT_PREP_TIMEOUT_MS`, `system-prompt.ts:206`; `withDeadline`, `:885-912`): custom/append prompt, `SYSTEM.md`, context files, skills, workspace tree, active repo context, personality. Timed-out or failed steps fall back to defaults and log warnings (`:1000-1030`).
- Prompt sources are tracked by ranges (`SystemPromptSource`, `trackedSources`, `system-prompt.ts:700-760`) so later claims can attribute blocks to files or skills.
- Instruction files are discovered with depth ordering (farther first, closer last for prominence) and containment dedupe (`loadProjectContextFiles`, `system-prompt.ts:414-450`); code fences left open are closed before formatting (`:1148-1152`).
- `modelInstructions` can insert text at named template anchors or append fallback (`:1218-1224`); custom prompts/templates precedence: explicit custom > discovered `SYSTEM.md`/`SYSTEM_TEMPLATE.md` > `systemPromptTemplates` model-matched file > bundled (`:816-870`, `:1140-1160`).
- Cache-aware layout: dynamic working-directory content (context files with paths, workspace tree, active repo) and session appends go into a single trailing `<project-context>` block (`project-prompt.md`), so sessions in different directories share the static prefix and the Anthropic head cache breakpoint lands before it (`system-prompt.ts:1260-1282`).
- Tool catalog rendering supports inline full catalog, Harmony-style functions namespace, or compact name list depending on native tools/inline descriptors (`system-prompt.ts:950-990`; template `system-prompt.md:87-98`).

**Compaction / summarisation / truncation.** Multiple strategies registered through `compaction.methodOrder` (`packages/coding-agent/src/session/context-settings.ts:160`, description at `:387`):
1. LLM summary/handoff compaction with configurable reserve/threshold tokens (`packages/agent/src/compaction/compaction.ts:217-275`; `findCutPoint` preserves call/result pairs, `:589`). Native provider compaction (OpenAI Responses) is requested through `compaction-v2-streaming.ts` (`:62-68`, retained budget 64k tokens, 300s timeout, 2 retries).
2. `shake`: pure, layered, relevance-ordered reduction — dead-weight elision, structural compaction of low-relevance tool results, low-relevance region elision, pair collapse; newest user message and latest assistant reply stay intact (`packages/agent/src/compaction/shake.ts:1-42`).
3. `pruning`: supersede old reads and elide useless results (`compaction/pruning.ts:136-162`).
4. `snapcompact`: archives discarded history as dense bitmap PNG frames rendered locally via native code, with provider-specific shape geometry and image-token budgeting; frames persist in the compaction entry's `preserveData` (`packages/snapcompact/src/snapcompact.ts:1-58`, `SHAPE_VARIANTS` `:131`, `SHAPES` `:310`).
- Triggers: manual `/compact`, overflow recovery, `stopReason === "length"` recovery, post-turn threshold, mid-turn threshold before next request, idle compaction (`docs/compaction.md:96-120`; implementation `packages/coding-agent/src/session/session-maintenance.ts:952`, `runIdleCompaction` `:2988`, mid-turn flags `:3183+`).
- Compaction entries are first-class session tree entries (`packages/coding-agent/src/session/session-entries.ts` entry union `:596-616`; `CompactionEntry` per `docs/compaction.md:34-47`) and rebuilt into messages by `buildSessionContext` (`session/session-manager.ts:5570-5585`).

**Token budgeting/caching.** Context usage decomposes system prompt, tool schemas, messages, cache boundaries (`session/context-usage.ts`). Tool schema token estimates are memoized (`context-usage.ts:222-380`). `calculateContextTokens` subtracts provider-side orchestration tokens (`packages/agent/src/compaction/compaction.ts:310-340`). Prompt-cache lifetime comes from catalog metadata (`promptCacheTtlMs`, `session/cache-warmer.ts:192-205`); the cache warmer rents the cache entry while streaming using a ski-rental rule, then compacts or lets it expire (`cache-warmer.ts:1-37`, decision points `:683`, `:784-789`).

**Memory files.** Three mutually exclusive backends selected by `memory.backend`: `off` (default), `local` (rollout summarisation writing `memory_summary.md`), and `hindsight` (remote retain/recall/reflect server) (`packages/coding-agent/README.md:44-57`). Additional memory surfaces: `memories/`, `memory-backend/`, `mnemopi/` (SQLite-backed memory with tier/trust weights, `packages/mnemopi/src/config.ts:8-97`), `autolearn/`, memory tools `retain/recall/reflect/memory_edit/learn` (`tools/registry.ts:675-679`), and session `context_notes` tool (`tools/context-notes.ts`). System prompt advertises `<skills>` and always-apply rules, not memory contents directly (memory is appended via prompt parts / backend instructions: `composeAppendPrompt`, `system-prompt.ts:760-771`; prompt files `mnemopi-instructions.md`, `hindsight-instructions.md`).

---

## 4. Tool system

**Registration & schema.**

- Canonical names: `BUILTIN_TOOL_NAMES` (`read`, `bash`, `edit`, `ast_grep`, `ast_edit`, `ask`, `debug`, `eval`, `github`, `gitlab`, `glob`, `grep`, `find`, `lsp`, `checkpoint`, `rewind`, `context_notes`, `new_context`, `security_scan`, `task`, `wait`, `todo`, `web_search`, `write`, `memory_edit`, `retain`, `recall`, `reflect`, `learn`, `manage_skill`) (`packages/coding-agent/src/tools/builtin-names.ts:3-31`); hidden tools `yield`, `goal`, `think`, `video_read` (`:76`); CLI help metadata and default states (`:37-74`); Claude Code aliases mapped to equivalents (`:96-115`).
- `BUILTIN_TOOLS: Record<BuiltinToolName, ToolFactory>` maps each name to a per-session constructor (`tools/registry.ts:643-694`); `HIDDEN_TOOLS` holds think/yield/goal/video (`:682-687`). `createTools(session, toolNames)` builds a plan from live settings, instantiates tools in parallel, wraps each with an output-meta notice, keeps a per-session `toolRegistry`, mounts mountable built-ins as bash tool commands when `tools.commands` is on, and adds special tool commands (`tools/registry.ts:971-1054`).
- Schemas are first-class typed (ArkType `type(...)` e.g. `tools/checkpoint.ts:30`, `tools/todo.ts:66`, `goals/tools/goal-tool.ts:20`) or JSON Schema; every tool carries `name`, `description`, `parameters`, `approval`, optional `effect`, `interruptible`, `handlesToolInterrupt`, `intent`, `strict`, `loadMode`, `speculation`, `examples`.
- Intent tracing: `normalizeTools` injects an `i` ("concise intent") field into every tool schema by default (require/optional/omit modes; `agent-loop.ts:1180-1250`), memoized per schema via `stamp` (`:1130-1178`); `extractIntent` strips and trims it before the tool runs (`agent-loop.ts:1270-1295`); calls whose schema lacks it can be flagged via `lacksInjectedIntent` (`:1300-1325`). This gives the loop a cheap, uniform action-intent signal.

**Dispatch path.**

1. Pre-dispatch: `prepareToolCallDispatch` repairs/dedups call IDs (minting process-unique IDs, `agent-loop.ts:3430-3575`), resolves aliases/fallback names, extracts intent, validates args against the tool schema, and awaits `beforeToolCall` (block / rewrite args / add context) (`agent-loop.ts:3583-3690`).
2. Batch execution: all calls launched; `tool.execute(toolCallId, args, signal, onPartial, toolContext)` with `toolContext` exposing `batchId`, `index`, `total`, `toolCalls`, `earlierSettled`, `steeringSignal`, `detachSignal`, `providerMetadata`, `addAdditionalContext` (`agent-loop.ts:4165-4195`).
3. Result normalization: `coerceToolResult` guards malformed extension output (`agent-loop.ts:709-800`), transforms apply, `afterToolCall` runs (`agent-loop.ts:4230-4250`), streamed partial results emit `tool_execution_update` (`agent-loop.ts:4170-4180`).
4. Loop consumes `ToolResultMessage`s and pairs them into history in call order (`agent-loop.ts:3740-3747`, `3960-3990`).

**Permissions / approval gates.**

- Each tool declares an approval tier (`read`/`write`/`exec`) or a function of args (e.g. `TaskTool approval = "exec"`, `task/index.ts:852`; `BashTool.approval` dynamic, `tools/bash.ts:916`; `MCPTool approval = "write"`, `mcp/tool-bridge.ts:924`; `GoalTool.approval` args-dependent, `goals/tools/goal-tool.ts:59-61`).
- Four modes: `always-ask`, `always-ask-cached`, `write`, `yolo` (`tools/approval.ts:56-60`) mapped to max auto-approved tier (`:209-214`). Resolution order: tool decision → user per-tool override (`tools.approval.<tool>`) → mode tier (or cached grant matching all targets) → `tools.restrictedFolders` overriding to per-call prompt (`approval.ts:398-446`). Missing context/settings is fail-closed `always-ask`, while a schema default remains `yolo` (`approval.ts:106-120`).
- Cached grants are keyed by tier + target path, and folder grants cover immediate children only (`coveringFolderKey` / `coveringGrantKeys`, `approval.ts:226-247`). Restricted folders outrank every mode/policy/grant and are non-rememberable (`approval.ts:428-445`).
- Hooks and extensions can intercept `tool_call` (`HookRunner.emitToolCall`, `extensibility/hooks/runner.ts:388`) and `tool_result`. ACP mode adds its own permission gate (`session/acp-permission-gate.ts`, `session/acp-tool-approvals.ts`).

**Sandboxing / isolation.** There is no single OS sandbox in the loop; isolation is achieved by: (a) per-tool approval tiers and arg-aware policies (`tools/bash-approval-policy.ts`, 25KB), (b) optional isolated subagent workspaces — ovnfs checkouts or native worktree clones, patches merged or returned (`task/structured-subagent.ts:1050-1064`, `task/isolation-runner.ts`, `task/worktree.ts`, `task/ovnfs.ts`), (c) `tools.restrictedFolders`, (d) tool commands executed inside the process' own shell, (e) metaharness container runs where auth is stripped from containers and routed via a host gateway (`packages/metaharness/README.md`). [INFERENCE] Bash itself is a custom in-process/adapted shell per README (`README.md:147`), not a container.

**Output limits / truncation.** Bash results are shaped and fitted to output caps with truncation notices (`tools/bash.ts:1572-1660`); large persisted content is truncated at `MAX_PERSIST_CHARS = 500_000` with `[Session persistence truncated large content]` (`session/session-persistence.ts:21-23`) and images/audio above 1024 chars externalized to a content-addressed blob store (`:24-33`, `:126-140`). Tool stream output (`tool_stream_update`) and background job output are separate live channels (`tools/bash.ts`, `session/async-job-views.ts`).

**Error model.** Tool throws become error results with `isError: true` and text message; `ToolCallBlockedError` marks approval blocks (`agent-loop.ts:4150-4165`); validation failures produce per-call error results at their slot (`agent-loop.ts:4080-4095`); a throwing `beforeToolCall` surfaces as a tool-error result without aborting the batch (`agent-loop.ts:3650-3660`); malformed tool output is coerced (`:709`); skipped calls record telemetry via `recordSkippedTool` (`:1948-1955`).

---

## 5. Persistence, sessions & recovery

**Storage format.** Sessions are JSONL under `~/.continuum/agent/sessions/<encoded-cwd>/<timestamp>_<sessionId>.jsonl`, with blobs at `~/.continuum/agent/blobs/<sha256>` and terminal breadcrumbs (`docs/session.md:31-48`). Files physically begin with a fixed-width 256-byte `type: "title"` slot, then a `session` header and `SessionEntry` lines (`docs/session.md:58-67`; `CURRENT_SESSION_VERSION = 3`, `packages/coding-agent/src/session/session-entries.ts:29`; `SessionHeader` `:87`).

**Entry model & tree.** Every non-header entry carries `type`, `id`, `parentId`, `timestamp`, optional `activeLeafId` (`docs/session.md:116-140`; union at `session-entries.ts:596-616`). Entry kinds include `message`, `model_usage`, `compaction`, `branch_summary`, `custom`, `custom_message`, `label`, `title_change`, `ttsr_injection`, `session_init`, `mode_change`, `credential_pin`, `reset_boundary` (`session-entries.ts:596-616`). The session is a tree: appends attach to the current leaf; `getBranch()` walks parent links (`session/session-manager.ts:5536-5538`); `appendMessage` attaches a message entry (`:5019-5031`); `appendMessageToBranch` writes off-branch with captured `activeLeafId` so replay never adopts it (`:5035-5068`); `buildSessionContext` reconstructs model messages or full transcript from the current leaf path (`:5570-5585`). Header records lineage: `parentSession`, `forkTrigger`, `forkedAt`, `branchOf`, prompt-cache keys (`docs/session.md:69-112`).

**SessionManager & durability.** `SessionManager` (`session/session-manager.ts:1479+`) owns entries, a single append writer, atomic rewrite fencing, deferred sync publish, cold-entry stowing, blob externalization, collab tap, durability notifications, and a disk tail serializing async flushes (`:1540-1620`). Appends can go incrementally; rewrites are serialized behind fences (`:1580-1598`). Persistence truncates oversized payloads and externalizes images (`session/session-persistence.ts`). Massive mutable state is persisted so a restart can rebuild.

**History search & index.** Prompt history lives in SQLite with FTS5 (`history_fts`, `session/history-storage.ts:386-413`) and `HistoryStorage.search` (`:407-429`); session index holds titles/recaps (`session/session-index.ts`); transcript render surfaces (`session/transcript/`) support export and replay markers.

**Resume/replay/checkpoints.**

- Resume: `agentLoopContinue` resumes unanswered tails by executing unpaired tool calls before the next model request (`agent-loop.ts:849-864`, `1606-1640`); compaction entries and branch summaries are replayed into messages (`docs/compaction.md:49-72`). Session loading runs migrations (`session/session-migrations.ts`) and sanitizes provider replay metadata (`session-manager.ts:5595-5608`).
- Checkpoints: `checkpoint`/`rewind` tools store a message count + session entry ID; rewind restores state and keeps a `report` (`tools/checkpoint.ts:14-27, 59-98`).
- Crash recovery: `session/turn-recovery.ts`, `session/recovery` mechanisms, `exit-diagnostics.ts`, and persistence of pending tools/interrupted-turn diagnostics are present (`session/` listing includes `turn-recovery.ts`, `exit-diagnostics.ts`). Persisted session messages are written with per-message keys and deduplicated on reload (`agent-session.ts:6088-6160`).
- Idempotency of queued inputs: steering/follow-up inputs are queued via the agent's queue with per-message identity; the session tracks prompt generations and `#promptGeneration`, rejects stale persistence (agent-session.ts:6051-6073), cancels/settles post-prompt tasks, and on abort returns live-taken steering to the queue instead of dropping (`agent-loop.ts:2130-2145`). [INFERENCE] `prompt()` submission carries a client-ownership claim with an epoch to serialize admission (`agent-session.ts:12210-12240`).

---

## 6. Orchestration

**Task/subagent tool.** `TaskTool` (`task/index.ts:850-1054`) exposes name `task`, approval `exec`, a dynamic schema depending on settings (batch, effort, eval tools, structured output, per-call model, steps, isolation, plan mode) (`:990-1005`), a dynamic description rendered from discovered agents and policy (`:1007-1040`), and one semaphore per session bounding concurrent subagents from `task.maxConcurrency` (`:928-940`). It supports speculative start of batch items as they stream in (`speculation` open at `:946-980`, `SpeculativeLaunch`).

**Structured subagent pipeline.** `runStructuredSubagent` (`task/structured-subagent.ts:1065+`): resolves effective policy (`resolveEffectiveSubagentPolicy`, `:502`), runs `beforeSubagentSpawn` hooks (`applySpawnHook`, `:658`), leases artifacts (`:714`), reserves an agent ID, refreshes autoload skills, joins a prompt-cache fanout group, optionally prepares isolated workspace (`prepareIsolationContext`, `:1140`), then runs the child via `runSubprocess` (`task/executor.ts:5554`, 6,899 lines). Output may be schema enforced with `yield` tool validation; `structuredOutput` metadata distinguishes `valid` / unavailable / failure paths (`structured-subagent.ts:1000-1040`).

**Workpools.** `WorkPool` (`task/workpool.ts:114-230`) keeps items, keep-alive agents and batches; pushes start dispatch on the first push (`:160-172`); dispatches to least-loaded idle agent or spawns up to `task.maxConcurrency` (`#dispatch`, `#leastLoadedIdle`, `#spawn`, `:270-330`); each batch runs a `runStructuredSubagent` with a strict output schema built per item (`#startTurn`, `:360-450`; `buildWorkPoolOutputSchema`, `task/workpool-yield.ts`), with per-turn follow-up on revival (`runSubagentFollowUpTurn`). `WorkPoolRegistry` tracks named pools (`:667`).

**Yield contract.** Subagents submit via hidden `yield` tool: `{data,error,type?}` with JSON-schema validation, retry hints, incremental section types, workpool item completion (`tools/yield.ts:1-120`, `task/yield-sections.ts`); terminal yields use `TERMINAL_TOOL_RESULT_ABORT_REASON` to stop before a next model call.

**Plans / TODOs / goals / modes.** `todo` tool persists hierarchical phases/tasks (`op: init|start|done|rm|drop|append|view`) in session entries and offers branch-aware commit (`tools/todo.ts:66-90`, `committedTodoPhases`); `goal` tool creates/gets/completes/pauses/resumes/drops token-budgeted goals (`goals/tools/goal-tool.ts:20-110`, `goals/runtime.ts`); plan mode state, plan files and approval live in `plan-mode/` and `tools/resolve.ts` (special tool commands); `SessionMaintenance` schedules agent-continue prompts (`session/agent-session.ts:7572+`).

**Advisors, background jobs, peers.** A second-model advisor runs with its own context/model: `advisor/advise-tool.ts` (`AdviseTool` `:206`, delivery channels aside/steer/preserve `:77-150`), `advisor/runtime.ts` (87KB), `advisor/watchdog.ts`, review modes `turn|agent-end` (`advisor/advisor-config-types.ts:5-15`). Background jobs register with `AsyncJobManager` and surface via `wait` tool, async jobs and notifications (`session/async-job-delivery.ts`, `session/async-notify.ts`). Peer agents communicate by IRC bus (`irc/bus.ts`, 23KB; `irc/messaging.ts:1-60`, broadcast restricted to main agent, depth policy).

---

## 7. Model/provider layer

**Abstraction.** `packages/ai/src/types.ts` defines `Model`, `Api`, `Provider`, request/response/content and `StreamOptions`. `stream()` (`packages/ai/src/stream.ts:555-559`) wraps `streamUnguarded` → `streamWire` → `withProviderInFlightLimit` → `streamDispatch` (`:579-794`), adding thinking-loop guard, resolved headers, tool-markup defusal, glyph codecs, provider hooks (`provider-hooks.ts`), custom API registry, per-provider `prepareModel`/`prepareRequest`, and API-family adapters. 108 files under `packages/ai/src/providers/` implement Anthropic, OpenAI completions/responses/codex, Google/Vertex, Bedrock, Ollama, Cursor, Kiro, Devin, etc.; per-family tool-call conversion lives under `docs/toolconv/` (anthropic, deepseek, gemini, gemma, glm-4.5, harmony, hermes, kimi-k2, minimax, pi-native, qwen3, xml — `DEVELOPMENT.md:143-145`).

**Streaming.** Provider streams emit `AssistantMessageEvent` deltas; model-specific behaviors live in adapters (e.g. Anthropic caching headers, thinking signatures, OpenAI Responses replay). `streamSimple`/`completeSimple` (`stream.ts:924`, `1339`) are the stable high-level entry; streaming partials feed `message_update` snapshots and tool argument streams.

**Retries / backoff / fallbacks.**

- Main agent loop: transient failures resolve as `AssistantMessage` with `stopReason: "error"` and are owned by session `TurnRecovery` (it "must refuse to replay once tool calls or visible text have streamed"), while **oneshot** completions retry (`packages/ai/src/oneshot-retry.ts:10-35`). Oneshot retry defaults: 3 attempts, 500ms base doubling with 75–100% jitter and 8s ceiling, max single wait 30s; honors `retry-after`/`x-ratelimit-reset` headers, provider text hints and `retry-after-ms=` suffix; refusing retries on content-blocked, context overflow, payload rejected and deterministic llama.cpp parse errors (`oneshot-retry.ts:38-130, 190-259`).
- Provider clients also retry transient HTTP (408/409/429/5xx or `x-should-retry`) honoring retry-after with exponential backoff cap 8s (`providers/anthropic-client.ts:18-24, 104-117`).
- Auth failures rotate credentials/accounts via `auth-retry.ts` (657 lines: key state, `resolveNextAuthRetryKey`, service-tier features) and session `claude-auto-reset.ts` / `codex-auto-reset.ts` handle quota windows. Auth broker/gateway infrastructure exists (`providers/auth-broker`, `auth-gateway`).
- Subagent retry fallback chains are installed per subagent role/model (`task/executor.ts:391-470`, `installSubagentRetryFallbackChain`).
- Concurrency: provider in-flight limits with slot broker (`stream.ts:147-219`, `withProviderInFlightLimit`); `providers/concurrency` in coding-agent.

**Rate limits & cost accounting.** Normalized usage windows include `RETRY_AFTER_WINDOW_ID` for limits inferred from retry-after refusals (`packages/ai/src/usage.ts:33-35`); cost-gate can stop on spend (`session/cost-gate.ts`); usage/cost aggregated into session entries and `ModelUsageEntry` (`session/session-entries.ts` entry union; `session/usage*`, `session/context-usage.ts`). Cache-hit/miss accounting derives from provider `usage.cache_creation` (TTL tiers, `cache-warmer.ts:198-205, 260-270`). Failures carry structured `errorId`/`errorStatus` (`ai/types.ts:1926-2010`) used by retry and metrics.

---

## 8. Safety & governance

**Approval policy.** Tool-tier approval plus modes and per-tool overrides (`tools/approval.ts:56-120, 186-214, 398-446`), cached path/folder grants (`:226-275`), `tools.restrictedFolders` absolute override (`:416-445`), approval target listing and folder answers (`approval.ts` prompt templates `prompts/tools/approval*.md`), ACP permission gates (`session/acp-tool-approvals.ts`), and `ask` tool for user questions. Approval outcomes are recorded in tool approval records (`tools/approval.ts:24-30`).

**Secrets & redaction.** `SecretObfuscator` (`packages/coding-agent/src/secrets/obfuscator.ts`, 103KB) replaces known secret values/regexes with deterministic placeholders before requests/persistence and restores them on the wire; placeholder scanning avoids double-replacement and tracks registry revisions (`secrets/placeholder-scan.ts`, `secrets/registry-revision.ts`, `secrets/replacement.ts`). `SessionSecrets` scopes authorized values to the active transcript branch and the local vault (`secrets/session-secrets.ts:12-90`, store at `secrets/store.ts`). Streaming output is redacted incrementally with a growth threshold so re-redacting the growing prefix costs O(n log n) (`secrets/provider-stream.ts:47-50`), and raw SSE frames can be masked for diagnostics (`provider-stream.ts:80-100`). Logging uses sanitization (`@swcstudio/continuum-utils` `sanitizeText`), and session continuations record secret ids in rich text (`session-secrets.ts`).

**Path guards & workspace.** Path resolution helpers normalize and resolve against cwd (`tools/path-utils.ts`); restricted folders, approval cache folder covering (`approval.ts:226-247`), workspace roots/multi-root context, and worktree isolation (`task/isolation-runner.ts`, `task/worktree.ts`) bound writes. Subagent isolation can clone worktrees or ovnfs checkouts and merge/apply patches with conflict markers (`task/ovnfs.ts`).

**Command policy.** `tools/bash-approval-policy.ts` (25KB, comment at `tools/bash.ts:149`: "Kept intentionally tight: outside yolo, built-in critical patterns force a...") evaluates command clauses for approval, with `canToolAllowAvoidPrompt`; bash approval is argument-aware (`tools/bash.ts:916-1155`). `bash` supports sessions, background jobs, timeout ceilings from settings (`tools/bash.ts:1180-1200`). Bash tool commands support structured stdin/args.

**Isolation levels.** Read/write/exec tiers (approval), tool-level `effect` classification (`resolveToolEffect`, `agent-loop.ts:141-155`), subagent isolation workspaces, and external container benchmarks (metaharness). Continuum fork adds Wanda governance rules (`continuum.rules`, `continuum.plan`, `continuum.tools`: `packages/coding-agent/src/continuum/settings.ts:11-53`), computing an `Effect` (read/write/execute/external, MCP external unless read-only) and a verdict `allow|ask|deny` (`continuum/policy.ts:1-45`), then recording each call's Cosmo phase transitions (ACTIVATE → GATE → LAND/HOLD/BLOCK) into session custom entries (`continuum/tool-call.ts:1-110`, `continuum/journal.ts:1-66`).

---

## 9. Extensibility

**Capability provider system.** `capability/index.ts` is a central registry of capabilities and providers ("Defining capabilities (what we're looking for), Registering providers (where to find it), Loading items for a capability across all providers", `:1-12`), with settings binding, provider switches (`disabledProviders`) and caches (`:20-100`). Capabilities include context files, rules, instructions, skills, system prompts, hooks, MCP servers, extensions and slash commands (`capability/*.ts`).

**Hooks.** `HookRunner` (`extensibility/hooks/runner.ts:54`) executes registered handlers across 29+ event types declared in `types.ts:378-405`: session lifecycle (`session_start`, `session_before_switch/branch/tree/compact`, `session_compact`, `session_shutdown`, …), agent (`before_agent_start`, `agent_start/end`, `turn_start/end`), `context` message rewrite (`runner.ts:433`), `tool_call` interception (`runner.ts:388`), `tool_result` overrides (field merge in `runner.ts:345+`), compaction/auto-retry/ttsr events. Hooks get a constrained UI context (`hooks/types.ts:60-90`: no editor ownership) and can `sendMessage`, `appendEntry`, create/branch sessions (`runner.ts:70-130`).

**Extensions / custom tools / commands / plugins.** TypeScript/JS extensions load from capability roots (`extensibility/extensions/loader.ts`, `backend-runner.ts:142KB`, `types.ts:127KB`, `wrapper.ts:34KB`); custom tools are wrapped as `AgentTool` (`extensibility/custom-tools/tool-wrapper.ts`) and custom commands/slash commands expand prompt templates (`extensibility/custom-commands/`, `slash-commands/`). Plugins/marketplace manage installable bundles with git/local/AI links and legacy pi compatibility (`extensibility/plugins/loader.ts`, `legacy-pi-compat.ts:121KB`, `marketplace/`).

**Skills.** `loadSkills` discovers skill dirs, namespaces, `skill://<name>` resources and `/skill:<name>` commands; hidden skills remain reachable; skill roots are path-guarded (`extensibility/skills.ts:57-86, 357-405`). Prompt guidance requires reading `skill://<name>` before applying a matching skill (`prompts/system/system-prompt.md:60-66`).

**Custom system prompts.** `SYSTEM.md` / `SYSTEM_TEMPLATE.md` override discovery with project precedence over user (`system-prompt.ts:280-360, 454-468`), `appendSystemPrompt`, `systemPromptTemplates` with model matching, and `modelInstructions` anchors (see §3).

**Config layering.** Layered settings store: global config, project config, `--config` overlays, runtime and environment (`config/settings.ts:1-10`); provenance values `env|runtime|overlay|project|global|default` (`settings.ts:93-101`); precedence and project merge rules (`config/registry.ts:565, 658-661`; `settings.ts:377-394`). Project trust gates project config (`isProjectTrusted` usage in config loading).

**MCP.** `MCPManager` (`mcp/manager.ts:423`) loads server configs through the capability system (`mcp/config.ts:1-60`, `loadAllMCPConfigs:161`) including user/project/extension roots, enabled/disabled lists, allow-lists, Exa/browser filters, transforms, OAuth refresh, hosted/link modes, resources/prompts/templates, subscriptions, and MCP tool bridging (`mcp/tool-bridge.ts:907`, approval `write` `:924`, MCP progress and failure formatting). MCP tools are namespace-minted; internal scheme `mcp://` exposes resources; tool access can be restricted by `mcpServers`/tool scopes (`mcp/manager.ts:148-222`). `mcp/settings.ts` controls namespace thresholds and approvals.

**Native compatibility with other tools.** Discovery reads repo-native configurations (AGENTS.md/CLAUDE.md/.claude skills/commands/MCP, Codex config/skills, OpenCode, .agents) and never reads another tool's home config (`README.md:173-176`); foreign session stores (`session/claude-session-store.ts`, `codex-session-store.ts`, `agy-session-store.ts`) and session JSONL import exist (`session/foreign-session-jsonl.ts`). Internal URL schemes (`agent://`, `continuum://` legacy `omp://`, `rule://`, `skill://`, `pr://`, `issue://`, …) are described by `InternalUrlRouter.instance()` (`system-prompt.ts:1168-1169`).

---

## 10. Unique logic & design patterns worth capturing

1. **Phase-driven agent loop via `drive`**
   - Anchors: `packages/continuum/src/drive.ts:1-38`; `packages/agent/src/agent-loop.ts:1745-1765`.
   - How: one handler per phase (`turn`, `tools`, `followUp`), each returns `{next}` or `{land}`; `drive` runs an `unfoldAsync` until land, with an `observe(from,to)` hook. All loop control (retry, wait, tool iteration) is explicit state.
   - Why better: state is explicit and replayable/observable instead of living on a call stack; caps and phase transitions are auditable.
   - Portability to Cosmo: Cosmo already has a Rust turn kernel/phase machine; a small Elixir/Rust `drive` façade over the kernel's effect protocol maps directly.

2. **No loop statements + mechanical upstream codemod**
   - Anchors: `docs/continuum.md:5-9, 27-45, 49-93`; `packages/continuum/src/unfold.ts:1-90`; `scripts/continuum/check-no-loops.ts`; `scripts/continuum/upstream-merge.ts`; Rust crate `crates/continuum/src/lib.rs` (described `docs/continuum.md:21-23`).
   - How: recursive `unfold` (8 steps/frame, logarithmic stack), `first/each/iterate/drive`; CI gate compares counts against a baseline; upstream merges run codemod on both sides before 3-way merge.
   - Why better: shallow stacks, uniform step semantics, and fork maintenance stays automated rather than drifting.
   - Portability: port `unfold`/`drive` to Elixir/Rust; Cosmo already has Rust crates and a turn kernel, so adding a loop-count gate is incremental.

3. **Effect-ordered concurrent tool dispatch**
   - Anchors: `packages/agent/src/agent-loop.ts:141-155, 3871-3893, 4039-4053, 4165-4200`.
   - How: every tool call starts simultaneously; each tool may await `ctx.toolCall.earlierSettled(matches)` to depend on earlier calls; results emit in call order while execution is concurrent; interruptible waits have a separate abort signal from side-effecting calls.
   - Why better: max parallelism for reads/independent work without reordering history, while long writes are not killed by a steer.
   - Portability: implement as `Task.Supervisor.async_stream` plus per-call effect metadata + `earlierSettled` monitors in Cosmo's tool runner; Cosmo's kernel already tracks calls/results.

4. **Intent field (`i`) injected into every tool schema**
  - Anchors: `packages/agent/src/agent-loop.ts:1130-1310`; `packages/coding-agent/src/prompts/system/system-prompt.md:124`.
   - How: normalizeTools adds a concise intent field (required/optional/omit per tool), extracts and strips it before execution, records it on messages and tool spans.
   - Why better: uniform, cheap intent traces in telemetry, approvals and audit without bespoke per-tool fields.
   - Portability: Cosmo's tool schema maps can add the same injected `i` field at prompt render and strip it in the kernel/runner adapter.

5. **Snapcompact: history as bitmap image frames**
   - Anchors: `packages/snapcompact/src/snapcompact.ts:1-58, 100-131, 268-310`; native render at `:50-54`.
   - How: serialize discarded history to text, render into PNG frames at provider-specific cell/pitch/ink with local native rasterizer, attach as images on every context rebuild; frame shape picked from model lineage and tokenization rules; blob-externalized persistence with budget caps.
   - Why better: uses vision models' large image token budget to compress huge histories deterministically without LLM calls; provider-aware pricing avoids bad shapes.
   - Portability: a Rust rasterizer crate + provider shape table can be added to Cosmo's compaction path; Cosmo's compaction is currently LLM-summary only (`cosmo_host/lib/cosmo_host/agent/compaction.ex:1-78`).

6. **Cache warmer with ski-rental economics**
   - Anchors: `packages/coding-agent/src/session/cache-warmer.ts:1-37, 192-205, 683-789`.
   - How: schedule a refresh at 90% of prompt-cache lifetime with a ten-second floor; while streaming rent the cache entry while cumulative refresh cost stays under the cheapest buy-out (re-writing prefix or compacting); idle warming uses fixed continuation probability and a 30-minute window; honors provider `cache_touch` keepalive.
   - Why better: explicitly maximizes cache hit value under cost uncertainty instead of naive fixed TTL pings.
   - Portability: Cosmo has no prompt-cache layer today; the decision rule (cost model + TTL metadata) is language-neutral and can live in a Rust/Elixir provider adapter.

7. **Structured subagent yield + workpool as an execution scheduler**
   - Anchors: `packages/coding-agent/src/tools/yield.ts:1-120`; `task/structured-subagent.ts:1065-1200`; `task/workpool.ts:114-230, 300-450`; `task/workpool-yield.ts`.
   - How: subagents terminate through schema-validated `yield` (terminal stops the loop before next model call); workpool batches items into strict per-batch output schemas, keeps agents alive across turns, dispatches to least-loaded idle agents within `task.maxConcurrency`, and validates each item's output.
   - Why better: typed results, bounded parallelism, reuse of agent context across batches, no prose parsing by parent.
   - Portability: Cosmo already has `workpool.ex` and delegate tools; lifting schema-validated terminal `yield` + keep-alive batches into the Elixir task layer is straightforward.

8. **Speculative tool launch from streaming arguments**
   - Anchors: `packages/coding-agent/src/task/index.ts:946-980`; `task/speculative-launch.ts`; `packages/agent/src/speculative-execution.ts`; `agent-loop.ts:2688-2700`.
   - How: batch task items open a speculative launch session as their JSON streams in; adoption/discard coordinated by a per-message coordinator; aborted/unadopted speculation is cleaned up.
   - Why better: hides latency for expensive subagent startup without changing final semantics.
   - Portability: with single-message transport (Cosmo Muse prompts) latency is different, but the adopt/discard coordinator pattern can be reused for speculative tool prep.

9. **Continuum/Wanda/Cosmo as a phase-gated tool journal**
   - Anchors: `packages/coding-agent/src/continuum/policy.ts:1-45`; `continuum/tool-call.ts:1-110`; `continuum/journal.ts:1-66`; `packages/continuum/src/cosmo/cosmo.ts:1-85`; `packages/continuum/src/wanda/effects.ts:1-22`.
   - How: each tool call becomes a Cosmo node; Wanda computes `Effect` from tier/MCP readOnly and applies `allow/ask/deny` rules; transitions are recorded to session custom entries and advanced only through an xstate phase machine (proposed/active/gated/held/landed), with receipts hashing args and results.
   - Why better: policy and audit are first-class, replayable graph records not side logs; gating state is explicit.
   - Portability: Cosmo is itself this idea in Elixir/Rust; Omp's receipt hashing (`digest(args)`, `digest(result)`) is a concrete pattern to port into Cosmo's tool-call records.

10. **Internal-URL file system abstraction**
    - Anchors: `packages/coding-agent/src/internal-urls/` and prompt listing (`prompts/system/system-prompt.md:90-103`); `README.md:180-184`.
    - How: read/grep tools resolve `pr://`, `issue://`, `agent://`, `skill://`, `rule://`, `mcp://`, `ssh://`, etc. through one router; subpaths extract fields from subagent outputs; PR diffs are walked like directories.
    - Why better: one tool contract for many resources; less tool-catalog drift and fewer schema-specific tools.
    - Portability: Cosmo's bridge/kept tools can adopt a scheme router (it already exposes `agent://`-like concepts in prompts); centralizing in one Elixir module avoids per-tool adapters.

11. **Hook/extension event bus with field-wise result merging**
    - Anchors: `extensibility/hooks/runner.ts:285-475`; `extensibility/hooks/types.ts:378-405`; `extensibility/extensions/runner.ts`.
    - How: 29+ lifecycle events; handlers run in registration order; `session_before_*` can cancel; `tool_result` overrides merge per field with later defined fields winning; hooks receive narrowed UI context.
    - Why better: predictable composition and least-privilege UI access for plugins.
    - Portability: Cosmo has `hooks.ex`; adding typed causal events and field-merge semantics around its kernel effects would cover extension needs.

12. **Layered agent/operator/session definitions via capability providers**
    - Anchors: `capability/index.ts:1-100`; `capability/skill.ts`, `capability/mcp.ts`, `capability/rule.ts`, `capability/system-prompt.ts`; `config/settings.ts:1-101`.
    - How: every configurable artifact is a capability loaded across providers (built-in, project dirs, user dir, extensions) with source metadata and trust; settings are layered global/project/overlay/runtime/env with provenance.
    - Why better: consistent discovery/override/precedence across features, inspectable source attribution.
    - Portability: Cosmo's `skills.ex` + manifest could be generalized to a capability registry with provenance, which Cosmo currently lacks.

13. **Session JSONL tree with title slot + atomic rewrite fences + cold storage**
    - Anchors: `session/session-entries.ts:29, 87, 596-616`; `session/session-manager.ts:1479-1620, 5019-5068, 5536-5585`; `session/session-persistence.ts:21-33`; `docs/session.md:31-140`.
    - How: append-only tree entries with captured active leaf, 256-byte title slot for in-place title updates, cold-entry stowing, blob externalization, fenced atomic rewrites and epoch guards for queued writes.
    - Why better: crash-safe, branchable history with cheap renames and bounded file sizes.
    - Portability: Cosmo's journal uses per-session CRC frames and seq dedupe; its tree branching/fork lineage is lighter, so the leaf-capture and blob externalization ideas are useful.

14. **Benchmark metaharness with auth isolation**
    - Anchors: `packages/metaharness/README.md`; `packages/metaharness/src/runner.ts:1-70`; `packages/metaharness/src/server.ts`.
    - How: one experiment→run→trace model over Harbor/edit/snapcompact benchmarks; containers run the working tree mounted read-only; auth never enters containers (host auth gateway / loopback forwarder); resume reuses completed trials by `result.json`.
    - Why better: reproducible measurements against a single store and evaluable variants.
    - Portability: low direct relevance to Cosmo's production host, but the "secrets never enter sandbox" gateway pattern matches Cosmo's connections discipline.

---

## 11. Weaknesses, footguns, anti-patterns observed

- **Extreme file sizes / god modules.** `session/agent-session.ts` is 21,948 lines / ~915KB; `session/session-maintenance.ts` 9,069 lines; `task/executor.ts` 6,899 lines; `task/index.ts` 2,224 lines; `system-prompt.ts` 1,300 lines; `extensibility/extensions/runner.ts` 142KB; `secrets/obfuscator.ts` 103KB. This makes review, testing and safe decompilation costly, and increases regression surface in a single agent-session class.
- **Loop-to-core coupling.** `packages/agent/src/agent-loop.ts` directly imports provider/wire/telemetry/Cursor/Harmony/speculative/telemetry concerns (imports `:1-136`), and its 4,653 lines encode many provider-specific fixes (Harmony leak, Cursor exec, in-band dialect, telemetry). The generic core is not as thin as it appears.
- **Repeated hand-written walk budgets (`64`) as a safety valve.** Service code uses cap-guarded `unfold` walks (e.g. session-entry leaf walk `session/session-entries.ts:620-640`, workpool round-robin `task/workpool.ts:323-337`, config package walk `config.ts:28-45`). These caps prevent runaway walks but can silently stop early on large data; no alert on exhaustion is visible.
- **Approval default tension.** The schema default mode is documented as `yolo` while missing context defaults to `always-ask` (`tools/approval.ts:106-120`). Operators relying on defaults may assume the stricter behavior. Cached folder grants cover immediate children only (`approval.ts:226-247`), so a granted folder is broad but its semantics are non-obvious.
- **Prompt template surface is huge and UI-coupled.** The default prompt embeds UI rendering instructions (mermaid/svg/blocks/reactions), delegation bias, eval preludes, tool commands, personality, etc. (`prompts/system/system-prompt.md:1-199`); prompt preparation has a 5s timeout and falls back to minimal context silently except logs (`system-prompt.ts:885-1030`). A slow workspace scan or skills load can produce a degraded prompt without a visible signal.
- **Snapcompact fragility.** Its compression depends on installed fonts/rasterizer/native PNG (`snapcompact.ts:1-58`); output quality is provider/font/scale-sensitive and harder to unit-test than text summaries. Vendor cost tables/scores are embedded in code comments (`snapcompact.ts:16-38`) and must be maintained.
- **Many overlapping memory systems.** local summaries, Hindsight, Mnemopi, memories, autolearn, context_notes, curriculum-like skills and `learn` tool coexist (`packages/coding-agent/README.md:44-57`, tools registry `:675-679`), raising state-duplication and privacy-scope hazards. At minimum an operator has several places where "memory" resides.
- **Provider-layer sprawl.** 108 files under `packages/ai/src/providers/` and `provider-stream`/`toolconv` dialects make cross-provider invariants expensive; many model-specific special cases (harmony, cursor, glyph, cache keepalive, thinking probe) leak into `stream.ts` (`stream.ts:555-794`) and `agent-loop.ts`.
- **Bun coupling reduces portability.** Use of `Bun.env`, `Bun.file`, Bun compile paths, worker `__continuum_worker_*` argv selectors, and per-platform native binaries (`cli.ts:546-633`, `system-prompt.ts:775`) ties deployment to Bun/native builds; Cosmo's BEAM/Rust target cannot reuse JS logic directly.
- **Session format versioning/compat burden.** Title slot, legacy loader modes, migrations, foreign session stores, multiple header lineage fields (`docs/session.md:44-112`) accumulate compatibility code (millions of bytes in `session-manager.ts`), increasing the chance of subtle resume/fork bugs.
- **Dirty reviewed snapshot and version skew.** Package declares 19.8.15 while installed binary is 19.9.0; working tree has uncommitted changes. Conclusions about "current" behavior must pin a commit.
- **Benchmark/marketing artifacts co-located in prompts.** README performance claims and prompt UI guidance ship with the harness, and system-prompt wording changes are codemod/test-gated but not semantically versioned; prompts are mutable product behavior.

---

## 12. Contrast with Cosmo

Cosmo files read directly: `docs/architecture.md` (79 lines), `cosmo_host/AGENTS.md` (Phoenix project guidelines only), `SOUL.md`, `cosmo_host/lib/cosmo_host/agent/supervisor.ex`, `agent/session.ex` (3,242 lines), `agent/provider.ex`, `agent/provider/muse.ex`, `agent/provider/prompt.ex`, `agent/tools.ex`, `agent/tools/builtin.ex`, `agent/policy.ex`, `agent/compaction.ex`, `agent/journal/*.ex`, plus `agent/tools/{delegate,superpose,read...}` directory listing. Note: the assignment mentions `agent/agent.ex` and `agent/journal/`; **`agent.ex` does not exist** — per-session behavior is `CosmoHost.Agent.Session` (`agent/session.ex`), and `journal/` is a directory (`journal/{file,tee,memory,lease,ledger,audit}.ex`).

- **Runtime & process model.** Omp is a Bun/TypeScript CLI monolith with worker threads and Rust NIFs; Cosmo is an OTP application (Phoenix/LiveView + Bandit) whose native layer is five Rust crates and whose agent engine is supervised (`docs/architecture.md:3-38`; `agent/supervisor.ex:1-79`: Registry, Provider.Slots, TaskSupervisor, Verifier, Journal/Graph memory, DynamicSupervisor of per-session processes, Recovery, Reviver). **Cosmo has stronger OTP supervision/recovery; Omp has far more single-process feature density and in-process native performance.**
- **Turn execution.** Omp runs the agent loop in TypeScript with `drive` phases and streaming provider calls (`agent-loop.ts:1490-2250`). Cosmo's session GenServer opens a node in the graph (`session.ex:1207-1237`), opens the Rust kernel port, and reacts to kernel effects `model.request`, `tool.execute`, `approval.request`, `journal.append` (`session.ex:1239+`, `:1518-1599`). So **Cosmo has a genuinely separate turn kernel (Rust) and explicit effect protocol; Omp's kernel is TS code in-process**, and Omp cannot swap the loop implementation without replacing core TS.
- **Predictability & interruption.** Omp streams tokens/deltas and speculative tool calls; steering interrupts interruptible waits mid-batch, with cooperative detach for bash (`agent-loop.ts:3793-3815`). Cosmo's provider is request/reply via bridge dispatch polling (`provider/muse.ex:1-57, 160-200`), the prompt is parsed only after completion (`provider/prompt.ex:119-135`), and cancellation is recorded before acknowledgement (`session.ex:414-422`). **Cosmo lacks token streaming / mid-stream steering; it compensates with durable, replayable effect logs and cancellation idempotency.**
- **Provider abstraction.** Omp has 60+ providers/108 provider files with streaming SSE, retries/backoff, auth rotation, in-flight limits, prompt caching, fallback chains (`packages/ai/src/stream.ts:555-794`, `oneshot-retry.ts`, `auth-retry.ts`). Cosmo's `Provider` behaviour is a single callback `request(request, reply_to, ref)` plus optional `transcript_budget`/`cancel_dispatch`; built-ins are Muse and GrokBot (`provider.ex:70-115`), and Muse uses 5s polling over 30-minute windows (`provider/muse.ex:39-43, 160-200`). **Cosmo lacks multi-provider streaming adapters, provider-native prompt caching, and credential account pools; it routes intelligence through the Session Provider seam instead.**
- **Prompt construction.** Omp composes tracked multi-block prompts from template + skills + always-apply rules + context files + workspace tree + personality + tool inventory, with a trailing project-context block aligned to an Anthropic cache breakpoint (`system-prompt.ts:772-1300`, `prompts/system/system-prompt.md:1-199`). Cosmo renders one text prompt capped at 65,536 bytes: SOUL + mode + tool catalog + memory + JSON output contract + transcript with per-request random header tag, dropping oldest messages with an omission marker (`provider/prompt.ex:1-118, 188-270`). **Omp has richer context/instruction composition and cache-aware layout; Cosmo has prompt-injection-resistant tagging and a deterministic byte budget.**
- **Compaction.** Omp runs a multi-method maintenance pipeline (remote/native, handoff, soft, snapcompact images, shake, prune, idle, mid-turn; `context-settings.ts:160`, `compaction.ts`, `snapcompact.ts`). Cosmo has one model-summary compaction at 40,000 bytes recorded as a `summary` journal record with `through` and pinned operator input (`compaction.ex:1-78`). **Cosmo lacks method selection, pruning/shake, snapshot/replay-safe native compaction, and bitmap history; Omp lacks Cosmo's single-journal `through` cursor guarantee.**
- **Persistence & history.** Omp: JSONL tree with parent IDs, activeLeafId, title slot, blobs, migrations, FTS5 history DB, branch/checkpoint/rewind, fork lineage (`session-entries.ts`, `session-manager.ts`, `history-storage.ts:386-429`). Cosmo: one append-only CRC-32 framed JSON array per session under `~/.omega-host/journal`, seq-keyed idempotent replacement, exclusive lease, torn-frame truncation to `.torn`, ledger copy/audit (`journal/file.ex:1-27`, `journal.ex:1-19`, `tee.ex:1-25`). **Cosmo has stronger single-file append/durability and ledger auditing; Omp has a richer branching/queryable session model and blob handling.**
- **Tools & permissions.** Omp: per-session tool factories, 30 built-ins + 4 hidden, intent field, schema validation, hooks, MCP tool bridge, approval modes/tiers/cache/restricted folders, shell isolation via approvals/worktrees (`tools/registry.ts:649-694, 971-1054`; `approval.ts`). Cosmo: tools are plain validated maps with `class` in `read|write|execute|external`, `decision`, `interruptible`, `ends_turn`, `required`, JSON schema, timeout, `verify` (`agent/tools.ex:20-120`), built-ins wrap host KeptTools (`tools/builtin.ex:1-24, 405-470`), policy combines built-in dangerous-command checks, operator rules and bridged `tool_call` inner checks (`policy.ex:1-110`), and approvals are asked via kernel/graph gate with one gate at a time (`session.ex:375-401`). **Cosmo lacks Omp's MCP client/tool bridge, extensions/hooks/plugins ecosystem, per-path approval cache, and multistep speculative tooling; Cosmo has stronger declarative class/decision policy and operator principal checks.**
- **Secret handling.** Omp ships an elaborate placeholder obfuscator with session-scoped vault and streaming redaction (`secrets/obfuscator.ts`, `session-secrets.ts`, `provider-stream.ts:47-50`). Cosmo's `agent/redact.ex` is 1.6KB and there is no secret placeholder registry in the agent tree; prompt/`Dispatch` envelope mentions redaction but no comparable mechanism was found in the agent runtime. **Cosmo lacks Omp's secret-detection/placeholder/rehydration pipeline; Omp lacks Cosmo's separation of the operator's identity and capabilities from the model prompt (`tools/builtin.ex:428-458`).**
- **Orchestration.** Omp has first-class `task` with batch, steps, per-call models, isolated workspaces, workpools with keep-alive agents and strict output schemas, advisor second model, IRC peer messaging, goals/plan/todo (`task/index.ts:850-1054`, `workpool.ts`, `advisor/`, `irc/`). Cosmo has delegate/superpose/plan/session-search tools (`agent/tools/`), a `CosmoHost.Workpool` module (`docs/architecture.md:60`), and a scheduling/learning between-turns tree (`supervisor.ex:45-69`); its kernel coordinates calls/results and approvals. **Cosmo lacks Omp's depth-limited spawn policy, isolation worktrees, per-subagent retained artifacts and structured-subagent schema pipeline in comparable breadth, while Cosmo's supervisor tree and persistent goals/scheduler are more integrated with OTP.**
- **Extensibility.** Omp: capability registry, hooks (~29 events), extensions/plugins/custom tools/commands, MCP, skills, layered settings with provenance (`capability/index.ts`, `extensibility/`, `mcp/`, `config/settings.ts`). Cosmo: carried skills with sha256 manifest and manifest verification (`docs/architecture.md:58`; `cosmo_host/lib/cosmo_host/skills.ex`), In-host tool forge, hooks (`agent/hooks.ex`), bridge/connections; no extensions/plugins/MCP manager under `agent/`. **Cosmo lacks Omp's plugin/marketplace/MCP extensibility breadth; Omp lacks Cosmo's verified data-as-skills manifest discipline.**
- **Continuum semantics.** Omp's Continuum fork models Cosmo nodes via xstate with phases proposed/active/gated/held/landed and Wanda effect rules recorded into session custom entries (`packages/continuum/src/cosmo/cosmo.ts:1-85`, `coding-agent/src/continuum/tool-call.ts`). Cosmo's SOUL defines seven phases including orphaned/dormant, lease/heartbeat, attempt budgets, gates with owners/expiry, per-node single-writer and reconcile projections (`SOUL.md:32-110`; `docs/architecture.md:63-78`). **Cosmo's continuum is the authoritative, richer lifecycle machine; Omp's is a narrower in-session recording layer.**

---

## Executive summary (20 lines)

1. Reviewed Continuum fork of Oh My Pi at commit `96092401ef` (dirty tree), package 19.8.15 / binary omp 19.9.0, AGPL-3.0 with upstream MIT notices (`packages/coding-agent/package.json:3,17-25`).
2. Architecture: Bun/TS monorepo (`packages/agent|ai|coding-agent|continuum|snapcompact|mnemopi|...`) + Rust natives; CLI `cli.ts:546` → `main.ts:1804` → `sdk.ts:2203` → `AgentSession` (`session/agent-session.ts:1501`) with TUI/print/RPC/ACP modes.
3. Core loop: phase continuum `drive` over `turn → tools → followUp` with streaming snapshots (`agent-loop.ts:1490,1745-1765,2481`), steering/asides/follow-up queues, deadline and multi-continuation caps.
4. Tool batch execution launches all calls concurrently and orders only where a tool waits via `earlierSettled`, emitting results in call order (`agent-loop.ts:3871-3893,3960-3990`).
5. Prompt assembly is template-driven, parallel-loaded under a 5s deadline, source-tracked, with a trailing `<project-context>` block aligned to prompt-cache breakpoints (`system-prompt.ts:772-1300`).
6. Compaction is multi-method (native/handoff/soft/snapcompact/shake/prune) with six triggers including mid-turn and idle (`context-settings.ts:160`, `compaction.ts:217-275`, `snapcompact.ts:1-58`).
7. Pattern #1: **phase driver (`drive`)** replaces loops and makes control flow replayable/observable (`packages/continuum/src/drive.ts:1-38`).
8. Pattern #2: **no-loop disciplined codebase** with `unfold` and CI loop gate + upstream codemod merge (`docs/continuum.md:5-93`).
9. Pattern #3: **effect-ordered parallel tools** with `earlierSettled` and separate interruptible signals (`agent-loop.ts:3871-3893,3793-3815`).
10. Pattern #4: **intent field injection (`i`)** in all tool schemas with extraction/stripping (`agent-loop.ts:1130-1310`).
11. Pattern #5: **snapcompact** history-as-bitmap-frames compression with provider-aware shapes and native PNG rendering (`snapcompact.ts:1-58,100-131,310`).
12. Pattern #6: **cache warmer ski-rental** at 90% cache TTL with cost-bounded refresh vs compact (`cache-warmer.ts:1-37,683-789`).
13. Session storage is a JSONL tree (id/parentId/activeLeafId, 256-byte title slot) with blobs, FTS5 history DB, checkpoints and fork lineage (`session-entries.ts:596-616`, `session-manager.ts:1479-1620`).
14. Subagents: `task` semaphore/batch/structured schema via `yield`; persistent **workpool** with least-loaded agents, per-batch schemas and keep-alive (`task/index.ts:850-1054`, `workpool.ts:114-450`, `yield.ts`).
15. Providers: 60+/108 provider files, streaming, retries with jittered backoff and retry-after hints, credential rotation, in-flight limits (`packages/ai/src/stream.ts:555-794`, `oneshot-retry.ts:38-130`).
16. Safety: four approval modes + tiers + cached folder grants + restricted folders (`approval.ts:56-120,186-275,416-445`); secret placeholder obfuscation with streaming redaction (`secrets/obfuscator.ts`, `provider-stream.ts:47-50`); isolated task workspaces (`task/isolation-runner.ts`).
17. Extensibility: capability registry (`capability/index.ts:1-100`), ~29 hook events (`hooks/types.ts:378-405`), extensions/plugins/custom tools/commands, MCP manager (`mcp/manager.ts:423`), skills, layered settings (`config/settings.ts:1-101`).
18. Major weaknesses: god files (agent-session 21,948 lines; maintenance 9,069; executor 6,899), provider-specific logic in core loop, `yolo` schema default vs fail-closed context, overlapping memory systems, Bun coupling, snapcompact fragility.
19. Gap vs Cosmo 1: **provider/streaming/caching depth** — Omp's streaming multi-provider adapter stack, retries, credential pools and cache warmer have no Cosmo equivalent (Cosmo Provider is request/reply bridge, `provider.ex:1-115`, `provider/muse.ex`).
20. Gap vs Cosmo 2: **extensibility & tool breadth** — MCP client, ~29 hook events, extensions/plugins/marketplace, 30+ built-ins vs Cosmo's kept-tool + plain-map tools (`agent/tools.ex:20-60`). Gap vs Cosmo 3: **isolation & context engineering** — task worktrees/ovnfs, multi-method compaction incl. snapcompact, prompt-cache-aware prompt layout vs Cosmo's single-summary compaction (`compaction.ex:1-78`).
