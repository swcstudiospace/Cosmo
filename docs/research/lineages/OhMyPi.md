
Now AgentLoopConfig key fields and the loop core.Now executeToolCalls.Good. Now executeToolCalls internals.Now stream events and provider abstraction (stream.ts, Model, Tool).Providers list and Api type; then coding-agent session structure.Now the task/subagent, hooks, approvals, todo, skills, memory in coding-agent.# oh-my-pi agent core: behaviour contracts, data types, and Rust reuse

The `yield` tool is unavailable, so this is the full report as my final message. Coverage is partial: I read signatures and comments, not full bodies, and could only read files in 50-line windows through grep. Everything below was read directly unless marked `[INFERENCE]`. Paths are under `/home/administrator/src/repos/oh-my-pi/`. Version is 19.8.9, MIT, Rust edition 2024 (`Cargo.toml:30-37`).

## 1. Ranked takeaways

1. **There is no Rust agent core.** The loop, session, subagents, hooks, approvals, todo and memory are all TypeScript. `crates/` is leaf utilities.
   - Agent loop: `packages/agent/src/agent-loop.ts`.
   - `AgentSession`: `packages/coding-agent/src/session/agent-session.ts:1300`. The file runs past 18k lines.
2. **The `AssistantMessageEvent` stream is the stable seam.** `AssistantMessageEvent` is defined at `packages/ai/src/types.ts:2348-2371`, and `StreamFunction` at `types.ts:1189-1193` returns a stream of them. `packages/ai/src/providers/pi-native-server.ts:1-28` already serialises it for a credential-holding sidecar: `POST /v1/pi/stream`, SSE of the events verbatim, terminated by `data: [DONE]`. That is a ready-made Erlang↔Rust sidecar protocol shape.
3. **The loop's most valuable behaviour is its set of invariants**, listed in section 2. Re-implement those rather than the TypeScript.
4. **Most crates can be depended on directly.** The exceptions are `omp-natives` (a napi cdylib) and the `predict` GPU parts. See section 4.

## 2. Behaviour contracts (the minimal agent core)

All line numbers are in `packages/agent/src/agent-loop.ts` unless stated.

**C1. Entry points and the event stream.**
- `agentLoop(prompts, context, config, signal, streamFn)` is at `:773-802`. It emits `agent_start`, then runs `runLoop` (`:1280`), which calls `runLoopBody` (`:1398-2138`).
- `agentLoopContinue` is at `:847`. It executes an unanswered tool-call tail via `unpairedToolCallTail` (`:826-835`).
- Output is `EventStream<AgentEvent, AgentMessage[]>` (`packages/ai/src/utils/event-stream.ts:19`).
- That class provides `push`, `end(result?)`, `fail(err)`, an async iterator and `result()`.
- `end()` without a value must still settle `result()` (`event-stream.ts:97-120`).

**C2. Turn structure.**
- The loop is an outer `while(true)` (`:1542`) wrapped around an inner `while (hasMoreToolCalls || pendingMessages.length > 0)` (`:1546`).
- Each iteration emits `turn_start`, streams one assistant response, runs tools, and emits `turn_end`.
- `agent_end` carries all new messages plus telemetry and coverage (`types.ts:1327-1333`).

**C3. Which stop reasons run tools.**
- Tools run when the message carries tool calls and `stopReason` is `toolUse` or `stop` (`:1853-1876`).
- `length` (truncation): the tool calls are abandoned and each gets a placeholder result (`:1976-2000`).
- `error` and `aborted`: the loop emits placeholder aborted results for every tool call so the tool_use/tool_result pairing holds, then `agent_end` (`:1803-1848`).
- Another `stop` case: a non-terminal `end_turn:false` re-samples (`:2019-2023`).

**C4. Tool batch concurrency.** `executeToolCalls` is at `:3590-4300`, with its doc at `:3581-3589`.
- All calls in one assistant message start together.
- A call waits only for earlier calls according to `effectWaitsFor` (`packages/ai/src/tool-effects.ts:26-28`): `later==="write" || earlier==="write" || (later==="read" && earlier==="exec")`.
- `ToolEffect` is `"read" | "write" | "exec"`.
- `tool_execution_end` fires as each call settles, but result `message_start`/`message_end` events are flushed strictly in call order (`:3819-3828`).
- Each call has its own `AbortSignal`.

**C5. Interrupts and steering.**
- Steering and asides are injected only at boundaries: loop start and after a batch settles (`types.ts:396-401`).
- Mid-batch, `hasSteeringMessages` is only peeked, never consumed (`types.ts:407-426`).
- Only interruptible pure waits are hard-aborted. Side-effecting tools get a cooperative `steeringSignal` and are never killed (`:3630-3652`).
- On external abort the steering queue is left intact (`:2040-2047`).
- `interruptMode` is `"immediate" | "wait"` (`types.ts:306`).

**C6. Hooks around tool calls.**
- `beforeToolCall` returns `{block?, reason?, args?, additionalContext?}` (`types.ts:919-924`).
- `afterToolCall` can rewrite `content`, `details`, `isError` and `useless` (`types.ts:932-950`).
- A tool hook may mark its result as terminal (for example subagent `yield`); the loop stops before the next provider call (`:2003-2004`).

**C7. Tool call validation and recovery.**
- Arguments are validated against the tool's schema (`packages/agent/src/tool-arguments.ts:23-42`). `lenientArgValidation` falls back to the raw arguments.
- An unknown tool returns a not-found result that suggests names (`:3232-3360`).
- Duplicate tool-call ids are repaired uniquely (`:3381`).
- An extra guard detects the same calls repeated across turns (`packages/ai/src/utils/tool-call-loop-guard.ts:15-40`).

**C8. Forced tools.**
- `ToolChoiceDirective = ToolChoice | SoftToolRequirement` (`types.ts:185`).
- A turn is compliant only if it calls the required tool and nothing else. A detour call is paired with a skipped result and the loop re-samples, so detour side effects never run (`:1884-1934`).

**C9. Deadline and abort.**
- `config.deadline` produces a `TimeoutError` abort via `AbortSignal.any` (`:1410-1423`).
- After the deadline passes, pending calls get an "aborted / Deadline exceeded" result (`:1978-1994`).
- Abort reasons can be scoped to one tool (`:210-240`).

**C10. Context transformation pipeline.**
- `convertToLlm` is required. `transformContext`, `transformProviderContext`, `syncContextBeforeModelCall` and `beforeModelCall` are optional hooks (`types.ts:350-375, 546-556`).
- `normalizeMessagesForProvider` is at `:1063`, and `normalizeTools` at `:1196`.

**C11. Approval tiers.** `packages/coding-agent/src/tools/approval.ts`.
- `ToolTier` is `read < write < exec`, ranked at `:185-189`. The type is at `packages/agent/src/types.ts:1056`.
- `ApprovalMode` is `always-ask | always-ask-cached | write | yolo` (cap at `:206-211`).
- `strictestApproval` returns the first deny, otherwise the highest tier (`:196-204`).
- `resolveApproval` (`:414`) works as follows:
  - A tool or user "deny" is final.
  - A restricted folder downgrades an allow to a prompt (`:423-437`).
  - Grants are cached per tier and folder (`:234-239`).
- Prompts go through `ApprovalBroker` (`:1049`).

**C12. Shell approval is already Rust.** `crates/shell/src/approval.rs:1168` has `analyze_approval(command, ApprovalDialect) -> BashApprovalAnalysis`. It does structural analysis of Bash 5.3 / Zsh 5.9 into simple commands and and-clauses.

**C13. Session persistence is an append-only JSONL tree.**
- `SessionEntryBase` is `{type, id, parentId|null, timestamp, activeLeafId?}` (`packages/coding-agent/src/session/session-entries.ts:208-226`).
- `SessionEntry` is a union of 18 types (`:588-606`).
  - Message and compaction: `message`, `compaction`, `branch_summary`.
  - Settings and metadata: `model_change`, `thinking_level_change`, `service_tier_change`, `model_preset`, `sampling_change`, `title_change`, `session_init`, `mode_change`, `credential_pin`, `reset_boundary`, `ttsr_injection`.
  - Extension: `custom`, `custom_message`, `label`.
- `CURRENT_SESSION_VERSION` is 3 (`:26`).
- The header is `{type:"session", version, id, timestamp, cwd, parentSession, forkTrigger, ...}` (`:84-135`).
- The storage seam `SessionStorageWriter` has `append(line)`, `flush`, `close` and `getError` (`session-storage.ts:64-93`). Writes are guarded by `expectedSize`, with `SessionWriteConflictError` and atomic publish via a staging file.

**C14. Compaction.** `packages/agent/src/compaction/compaction.ts`.
- `shouldCompact(contextTokens, window, settings)` triggers when `contextTokens > resolveThresholdTokens` (`:397-401`).
- `CompactionSettings` is at `:169-205`. Strategies are `context-full | handoff | shake | spotlight | smolscan | snapcompact | off`. There are also `reserveTokens` (default 16384, `:208`) and `keepRecentTokens`.
- The cut point lands on a turn start (`isTurnStartEntry`, `:524-534`). `findCutPoint` (`:576`) can split a turn, reported as `isSplitTurn` (`:556`).
- `CompactionEntry` holds `{summary, shortSummary?, firstKeptEntryId, tokensBefore, details?}` (`compaction/entries.ts:34-54`).
- A summary is generated by an LLM (`generateSummary` `:957`, `compact` `:1882`). The LLM itself is not reusable.

**C15. Subagents (task).**
- `AgentDefinition` is `{name, description, systemPrompt, tools?, spawns?, model[], thinkingLevel, output?, blocking?, structured?, skills?, memory?...}` (`packages/coding-agent/src/task/types.ts:296-331`).
- Depth is bounded by `canSpawnAtDepth` (`:291`). The default output cap is 500k bytes / 5000 lines (`:24-27`).
- Subagents run in-process as an `AgentSession` via `runSubprocess` (`task/executor.ts:5421`). The name is misleading. A request budget with a grace of 5 (`:248-289`) governs them.
- A subagent must finish with `yield`. The warnings for a null or missing yield are at `executor.ts:872-877`, and `finalizeSubprocessOutput` is at `:913`.
- Isolation uses `crates/iso`.
- There are also `workpool.ts` and `parallel.ts` in the same directory. I did not read them.

**C16. Todo.**
- Types are `TodoPhase`, `TodoItem {content, status}`, with status `pending | in_progress | completed | abandoned` (`packages/coding-agent/src/tools/todo.ts:23-35`).
- `normalizeInProgressTask` (`:128-143`) keeps exactly one `in_progress`: surplus ones demote to `pending`, and the first pending is promoted if none is active.
- Todo state is rebuilt from session entries (`getLatestTodoPhasesFromEntries` `:259`).

**C17. Hooks and extensions.**
- `HookEvent` is defined at `packages/coding-agent/src/extensibility/hooks/types.ts:300-315`. It covers session, context, before-agent-start, agent start/end, turn start/end, auto-compaction start/end, auto-retry start/end, ttsr-triggered, todo-reminder, tool-call and tool-result events.
- Skills: the `Skill` type is at `extensibility/skills.ts:45`, discovered by `loadSkills` (`:368`) and invoked by `parseSkillInvocation` (`:978`).

**C18. Memory.**
- `MemoryBackend` has ids `off | local | hindsight | mnemopi | sharpshooter` (`memory-backend/types.ts:17`).
- `start` and `buildDeveloperInstructions` are on the interface (`:109-138`). Search, save and prompt-preparation types are defined at `:37-107`.
- Memory is injected through the developer message.

**C19. Retry and recovery.** The recovery class is `TurnRecovery` (`session/turn-recovery.ts:488`), used at `agent-session.ts:6779`. I did not read its policy.

## 3. Core data types

**Messages** (`packages/ai/src/types.ts`)
- `Message = UserMessage | DeveloperMessage | AssistantMessage | ToolResultMessage` (`:1997`).
- `UserMessage`: `{role:"user", content: string | UserContentBlock[], steering?, synthetic?, attribution?, timestamp}` (`:1684-1705`).
- `AssistantMessage` (`:1828`):
  - Content: `content[]` blocks (text, thinking, redacted thinking, toolCall).
  - Provider: `api`, `provider`, `model`, `responseId`, `providerPayload`.
  - Accounting: `usage`.
  - Termination and errors: `stopReason`, `errorMessage`, `errorStatus`.
  - Timing: `timestamp`, `duration`, `ttft`.
- `StopReason = "stop"|"length"|"toolUse"|"error"|"aborted"` (`:1521`).
- `ToolCall`: `{type:"toolCall", id, name, arguments: Record<string,unknown>, intent?, thoughtSignature?, customWireName?, namespace?, providerMetadata?}` (`:1494-1519`).
- `ToolResultMessage`: `{role:"toolResult", toolCallId, toolName, content: UserContentBlock[], details?, isError, prunedAt?, compactedAt?}` (`:1950-1971`).
- `UserContentBlock = Text | Image | Audio | VideoReference` (`:1366`).
- `Usage` is `{input, output, cacheRead, cacheWrite, totalTokens, contextTokens?...}` (`packages/catalog/src/types.ts:235-258`).
- `Context = {systemPrompt?: string[], messages, tools?, inactiveTools?}` (`ai/types.ts:2332`).
- `Tool = {name, description, parameters, strict?, deferLoading?, customFormat?...}` (`:2284`).
- `AgentMessage = Message | CustomAgentMessages[...]` (`agent/types.ts:1008`).

**Agent types** (`packages/agent/src/types.ts`)
- `AgentTool extends Tool` with `label` and `execute(toolCallId, params, signal, onUpdate, ctx)`. Optional fields include `effect`, `approval`, `interruptible`, `intent`, `speculation` and `loadMode` (`:1147-1297`).
- `AgentToolResult {content, details?, isError?, useless?, noop?, providerMetadata?}` (`:1026-1040`).
- `AgentContext {systemPrompt: string[], messages, tools?, standbyTools?}` (`:1301`).
- `AgentState` is at `:1013`.

**Events**
- `AgentEvent` (`agent/types.ts:1317-1346`): `agent_start`, `agent_end`, `turn_start`, `turn_end`, `message_start`, `message_update`, `message_end`, `tool_execution_start`, `tool_execution_update`, `tool_stream_update`, `tool_execution_end`.
- `AssistantMessageEvent` (`ai/types.ts:2348-2371`): `start`, `text_*`, `thinking_*`, `image_end`, `toolcall_start`, `toolcall_delta`, `toolcall_end`, `done`, `error`. Every event carries the full `partial`.

**Providers**
- `Model` is at `packages/catalog/src/types.ts:1784`, with `api`, `provider`, `baseUrl`, `reasoning`, `input[]`, `tokenizer`.
- `KnownApi` has 17 values at `:8-25`: `anthropic-messages`, `openai-responses`, `openai-completions`, `openai-codex-responses`, `google-*`, `bedrock-converse-stream`, `cursor-agent` and others.
- Providers live in `packages/ai/src/providers/` (not enumerated).

## 4. Rust reuse for an Erlang NIF or sidecar

The reuse notes use the manifest dependencies and doc headers I read. I did not build anything.

| Crate | Use | Dependable as-is? | Evidence |
|---|---|---|---|
| `omp-diff` | jsdiff-compatible Myers diff; only dep is `xutf` | Yes, vendorable | `crates/diff/Cargo.toml:14`, `crates/diff/src/lib.rs:1-6` |
| `omp-edit` | Edit engine with streaming `Session`, preview, atomic apply through a host `EditWriter` trait; deps `omp-ast`, `omp-diff`, `omp-xfs`, plain libs | Yes, with a thin writer adapter | `crates/edit/src/lib.rs:1-20`, `crates/edit/src/session.rs:83-121,140,343` |
| `omp-vfs` | Async `Fs` facade and provider trait; tokio and async-trait only | Yes | `crates/vfs/src/lib.rs:1-33`, `crates/vfs/Cargo.toml:13-29` |
| `omp-xfs` | Parallel walker, glob, grep, watch; tokio | Yes. It needs a multi-thread tokio runtime; inside a NIF use dirty schedulers or its own runtime thread | `crates/xfs/src/lib.rs:1-46` |
| `omp-shell` | Embedded Bash 5.3 engine with sessions and approval analysis | Yes in principle, but large, tokio-driven, with long-running sessions. Prefer a sidecar. Its `approval.rs` is small and extractable for command-risk analysis | `crates/shell/src/lib.rs:1-26`, `crates/shell/src/approval.rs:1168` |
| `omp-builtins` | uutils-based in-process coreutils (feature per utility) | Yes, optional | `crates/builtins/Cargo.toml:11-19,218+` |
| `omp-ast` | tree-sitter / ast-grep; the `wasm` feature pulls wasmtime and cranelift | Yes, but heavy; keep the wasm feature off | `crates/ast/Cargo.toml:16,57` |
| `omp-iso` | Workspace isolation: clonefile, overlayfs, ProjFS, git-worktree fallback | Yes | `crates/iso/src/lib.rs:1-21` |
| `omp-vcs` | In-process git (gitoxide) and jj (jj-lib) | Yes | `crates/vcs/src/lib.rs:1-15` |
| `omp-web` | HTML and Markdown rendering and a sans-I/O web reader | Yes | `crates/web/src/lib.rs:1-2` |
| `omp-voice` | Audio and WebRTC engine; documented napi-free | Optional | `crates/voice/src/lib.rs:4-7` |
| `omp-predict` | Word completion; candle with Metal on macOS | Not relevant to a server | `crates/predict/Cargo.toml:21-25` |
| `omp-natives` | napi cdylib `pi_natives`; wraps most of the above plus tokens, snapcompact, summary, memory, transcripts, pty, ipc, file_lock | **No.** It is bound to napi and Bun | `crates/natives/Cargo.toml:10-13` |

- Several files in `omp-natives` import napi types (`summary.rs:3-4`, `tokens/messages.rs:30-31`, `tokens/walk.rs:12`, `memory.rs:98`).
  - Do not depend on this crate. Re-wrap the leaf crates as Rustler NIFs.
  - The napi-free engines in it can be copied: `utok/` (multi-vendor tokenizers; `utok/mod.rs:26` is its only napi mention), `tokens.rs` (token counting), `pty/`, `file_lock/` and `ipc/`.
- Vendored forks under `crates/vendor/`: `grep-searcher` (adds `search_push`), `jaq-*` (jq with cancellation polling), `napi`, `candle-metal-kernels`, `tree-sitter-go`. Reuse is conditional on the `[patch.crates-io]` block (`Cargo.toml:39-52`).
- The `omp-natives` source includes a `CancelToken` with `heartbeat()` polling (`task.rs:7-9`). That pattern maps well onto NIF cancellation.
- Erlang↔Rust boundary: run blocking work on dirty schedulers and use `CancelToken`-style cooperative cancellation. Use a sidecar (port or unix socket, with the pi-native SSE shape) for `omp-shell`, `omp-xfs`, `omp-vcs`, `omp-ast` and `omp-iso`, since they depend on tokio.

## 5. What to port versus re-implement `[INFERENCE]`

- Port to Rust or OTP as contract-equivalent code:
  - C1–C10 (the loop). It fits a GenServer plus an event stream; an Erlang process per tool call fits C4 naturally.
  - C11 (approvals).
  - C13 (the JSONL tree).
  - C16 (todo).
  - C14's cut-point and threshold logic. The summarisation prompt/LLM is reusable as a pattern only.
- Do not port: the TUI, the `wire`, `omptype` and `stats` packages, the voice/tts/stt, mermaid, sixel and desktop-automation code, the ghidra/ida/binja/dap debuggers, and the provider-specific OAuth.
- The 17 provider adapters are large. Keep the `AssistantMessageEvent` shape and talk to providers through the pi-native sidecar route, or via a smaller Rust adapter set.

## 6. Not covered

- Bodies of `runLoopBody` beyond the control-flow skeleton; `streamAssistantResponse` (`:2346-3012`); `prepareProviderCall`; speculative execution (`agent/src/speculative-execution.ts`); `live-steering.ts`; `pause.ts`.
- `agent-session.ts` internals, `session-manager.ts`, `TurnRecovery` retry policy, `usage-limit` and model-fallback chains.
- `task/*`: `workpool.ts`, `parallel.ts`, `yield-*.ts`, `isolation-runner.ts`, `persisted-revive.ts`, IRC peer messaging.
- Hooks `runner.ts` and `tool-wrapper.ts`, the extensions API and MCP (`coding-agent/src/mcp/`).
- `packages/wire`, `snapcompact`, `mnemopi`, `metaharness`, `natives` (JS binding side) and `utils`; `compaction/{pruning,shake,tool-protection}.ts`.
- Rust crate internals: no function-level read of `omp-ast`, `omp-web`, `omp-vcs` or `omp-iso`. I only read their docs and manifests, and not `crates/natives` modules beyond doc headers. `crates/vendor/*` was not read.
- I did not check whether the crates build standalone outside the workspace (the `lints` and `workspace` inheritance, and a pinned `rust-version = 1.101`).
- The `packages/*/package.json` manifests were not read, so package dependency edges are unverified.I could not deliver this through `yield`: the tool was withdrawn mid-task, so this plain-text message is the only report. `report_issue` and `status` were also refused by policy.

**Read before relying on it:** I read signatures and comments, not full function bodies. Reads were limited to 50-line grep windows, and I ran no builds or tests. The full evidence-backed report is in my previous message, with `file:line` anchors for every claim.

## Summary

oh-my-pi has no Rust agent core. The loop, session, subagents, hooks, approvals, todo and memory are TypeScript. `crates/` holds leaf utilities.

- **Loop:** `packages/agent/src/agent-loop.ts`, with `runLoopBody` at `:1398-2138` and `executeToolCalls` at `:3590-4300`.
- **Session:** `AgentSession` at `packages/coding-agent/src/session/agent-session.ts:1300`.

**Contracts to re-implement** (full list, C1–C19, in my previous message; the main ones):
- **Turn loop and stop handling:**
  - `agentLoop` emits `agent_start`, then runs the nested turn loop.
  - Tools run on `toolUse` or `stop`, never on `length` (`:1853-2000`).
  - Aborted or errored turns get placeholder results so the tool_use/tool_result pairing holds.
- **Parallel tool calls:** all calls in one message start together, and a call waits only on earlier ones per the read/write/exec matrix (`packages/ai/src/tool-effects.ts:26`). Results are flushed in call order.
- **Steering:** queued steering is injected only at batch boundaries and is peeked, not consumed, mid-batch. Side-effecting tools are never killed by it.
- **Hooks:** `beforeToolCall` and `afterToolCall`. A tool hook can mark a result terminal, as the subagent `yield` does.
- **Approvals:** read < write < exec tiers, a strictest-wins rule, and grants cached per folder (`tools/approval.ts:185-414`).
- **Session persistence:** an append-only JSONL tree with 18 entry types, `id`/`parentId`, and an atomic publish step (`session-entries.ts:208-606`).
- **Compaction:** it fires when context tokens exceed the threshold and cuts at a turn start (`compaction/compaction.ts:397,524`).
- **Subagents:** they run in-process as an `AgentSession` and must finish with `yield` (`task/executor.ts`).
- **Todo:** exactly one task is kept `in_progress` (`tools/todo.ts:128`).
- **Providers:** every provider speaks `AssistantMessageEvent`. `pi-native-server.ts:1-28` already serialises it over SSE for a sidecar, which is a ready protocol shape for an Erlang↔Rust boundary.

**Core types:**
- `Message` is `User | Developer | Assistant | ToolResult` (`packages/ai/src/types.ts:1997`).
- `ToolCall` is at `types.ts:1494`.
- `AgentEvent` is at `packages/agent/src/types.ts:1317-1346`.
- `AssistantMessageEvent` is at `packages/ai/src/types.ts:2348-2371`.

**Rust reuse:**
- Dependable as-is: `omp-diff`, `omp-edit`, `omp-vfs`, `omp-xfs`, `omp-iso`, `omp-vcs`, `omp-web`, and `omp-builtins`.
  - `omp-ast`: skip its `wasm` feature, which pulls in wasmtime and cranelift.
  - `omp-shell`: large and tokio-driven, so better as a sidecar. Its `approval.rs` is small enough to extract.
- Not dependable: `omp-natives`, which is a napi cdylib bound to Bun. Re-wrap the leaf crates as Rustler NIFs instead.
  - The `utok/` tokenizers appear napi-free and can be copied.
  - `omp-predict` (word completion) is irrelevant to a server.
  - `omp-voice` is optional.

## Not covered

- `streamAssistantResponse` (`:2346-3012`) and the provider adapters.
- `session-manager.ts`, the `TurnRecovery` retry policy, and the `task/` workpool and yield files.
- Hooks `runner.ts`, the extensions API, and MCP.
- `compaction/{pruning,shake,tool-protection}.ts`.
- `packages/{wire,snapcompact,mnemopi,metaharness,natives}`.
- Function-level Rust internals for `ast`, `web`, `vcs` and `iso`, and `crates/vendor/*`.
- Whether the crates build standalone outside the workspace.I could not deliver this through `yield`; the tool was withdrawn mid-task, so this message is the report. Every tool call I made after the report was refused by policy, including writing it to a file. I checked nothing by running it; the findings come from reading signatures and comments only.

**Headline:** oh-my-pi has no Rust agent core. The loop, session, subagents, hooks, approvals, todo and memory are all TypeScript, and `crates/` holds only leaf utilities. The agent loop is `packages/agent/src/agent-loop.ts`, and the session is `AgentSession` at `packages/coding-agent/src/session/agent-session.ts:1300`.

**Contracts to re-implement** (paths relative to `/home/administrator/src/repos/oh-my-pi/`):
- **Turn loop:** `agentLoop` is at `agent-loop.ts:773` and `agentLoopContinue` at `:847`. The outer loop is `:1542` and the inner tool/steering loop is `:1546`.
- **Stop reasons:** tools run on `toolUse` or `stop`. `length` abandons the calls with placeholder results. `error` or `aborted` emits placeholder results so the tool_use/tool_result pairing holds, then ends (`:1803-2000`).
- **Parallel tools:** all calls in a message start together. A call waits on earlier ones by the effect matrix (`packages/ai/src/tool-effects.ts:26`): write waits on all, anything waits on write, read waits on exec. Results are flushed in call order (`agent-loop.ts:3819-3828`).
- **Steering:** it is injected only at batch boundaries and only peeked mid-batch. Side-effecting tools are never killed by it (`packages/agent/src/types.ts:396-426`, `agent-loop.ts:3630-3652`).
- **Tool hooks:** `beforeToolCall` can block or rewrite arguments, and `afterToolCall` can rewrite the result. A result can be marked terminal, as the subagent `yield` does (`types.ts:919-950`, `agent-loop.ts:2003`).
- **Approvals:** read < write < exec tiers, strictest decision wins, grants cached per folder (`packages/coding-agent/src/tools/approval.ts:185-414`). Shell command analysis is already Rust at `crates/shell/src/approval.rs:1168`.
- **Persistence:** an append-only JSONL session tree, 18 entry types, each with `id` and `parentId` (`packages/coding-agent/src/session/session-entries.ts:208-606`).
- **Compaction:** it fires when context tokens exceed a threshold and cuts at a turn start (`packages/agent/src/compaction/compaction.ts:397,524`).
- **Subagents:** they run in-process as an `AgentSession` and must end with `yield` (`packages/coding-agent/src/task/executor.ts:5421,872-877`).
- **Todo:** exactly one task is kept `in_progress` (`packages/coding-agent/src/tools/todo.ts:128`).

**Core types:**
- `Message`, `ToolCall` and `ToolResultMessage` are in `packages/ai/src/types.ts` (`:1997`, `:1494`, `:1950`).
- `AgentEvent` is at `packages/agent/src/types.ts:1317-1346`.
- `AssistantMessageEvent` is at `packages/ai/src/types.ts:2348-2371`.

**Seam for an Erlang sidecar:** `packages/ai/src/providers/pi-native-server.ts:1-28` already serialises the `AssistantMessageEvent` stream as SSE (`POST /v1/pi/stream`, ending `data: [DONE]`). That is a ready protocol shape for the Rust↔Erlang boundary.

**Rust reuse** (manifests and doc headers read only, nothing built):
- **Usable as-is:** `omp-diff`, `omp-edit` (needs a thin writer adapter), `omp-vfs`, `omp-xfs`, `omp-iso`, `omp-vcs`, `omp-web`, `omp-builtins`, and `omp-ast` with its `wasm` feature off.
- **Sidecar rather than NIF:** `omp-shell` is large and tokio-driven. Its `approval.rs` is small enough to extract.
- **Not dependable:** `omp-natives` is a napi cdylib bound to Bun. Re-wrap the leaf crates as Rustler NIFs and copy only its napi-free engines (`utok/`, `tokens.rs`, `pty/`, `file_lock/`, `ipc/`).
- **Irrelevant:** `omp-predict` (word completion) and the TUI, voice and desktop-automation code.

**Not covered:**
- Streaming and provider-call internals: `streamAssistantResponse` (`agent-loop.ts:2346-3012`), the provider adapters, speculative execution, live steering and pause.
- Session internals: the `agent-session.ts` body, `session-manager.ts` and the retry policy in `turn-recovery.ts`.
- Task and extension code: the task workpool and yield files, the hooks runner, the extensions API and MCP.
- Compaction support files (`pruning`, `shake`, `tool-protection`) and `packages/{wire,snapcompact,mnemopi,metaharness,natives,utils}`.
- Function-level internals of `omp-ast`, `omp-web`, `omp-vcs` and `omp-iso`, and `crates/vendor/*`.
- Whether the crates build standalone outside the workspace, and the package dependency edges.I could not deliver this through `yield` because the tool was removed mid-task, and every other tool call I tried afterwards was refused by policy. The report below is the only delivery. It is partial, built from signatures and comments only, and I ran no builds or tests.

## oh-my-pi agent core (`/home/administrator/src/repos/oh-my-pi`, v19.8.9, MIT)

**Main finding:** there is no Rust agent core. The loop, session, subagents, hooks, approvals, todo and memory are all TypeScript. `crates/` holds leaf utilities only.

**Where the code lives:**
- The agent loop is `packages/agent/src/agent-loop.ts`.
- The session is `AgentSession` at `packages/coding-agent/src/session/agent-session.ts:1300`.

**Behaviour contracts to re-implement:**
- **Turn loop and stop handling:**
  - `agentLoop` is at `agent-loop.ts:773` and `agentLoopContinue` at `:847`.
  - Tools run on `toolUse` or `stop` (`:1853-1876`).
  - `length` abandons the calls with placeholder results (`:1976-2000`).
  - `error` and `aborted` emit placeholder results so the tool_use/tool_result pairing holds (`:1803-1848`).
- **Parallel tools:** all calls in one message start together (`executeToolCalls`, `:3590`).
  - A call waits on earlier ones per `effectWaitsFor` (`packages/ai/src/tool-effects.ts:26`): write waits on everything, and read waits on exec.
  - Results are flushed in call order (`:3819`).
- **Steering:** it is injected only at batch boundaries and only peeked mid-batch. Side-effecting tools are never killed by it (`packages/agent/src/types.ts:396-426`, `agent-loop.ts:3630-3652`).
- **Tool hooks:** `beforeToolCall` can block or rewrite arguments, and `afterToolCall` can rewrite the result. A result can be marked terminal (`types.ts:919-950`, `agent-loop.ts:2003`).
- **Approvals:** read < write < exec tiers, strictest decision wins, grants cached per folder (`packages/coding-agent/src/tools/approval.ts:185-414`). Shell command analysis is already Rust at `crates/shell/src/approval.rs:1168`.
- **Persistence:** an append-only JSONL session tree with 18 entry types, each with `id` and `parentId` (`packages/coding-agent/src/session/session-entries.ts:208-606`).
- **Compaction:** it fires when context tokens exceed a threshold and cuts at a turn start (`packages/agent/src/compaction/compaction.ts:397,524`).
- **Subagents:** they run in-process as an `AgentSession` and must end with `yield` (`packages/coding-agent/src/task/executor.ts:5421,872-877`).
- **Todo:** exactly one task is kept `in_progress` (`packages/coding-agent/src/tools/todo.ts:128`).

**Core types:**
- `Message`, `ToolCall` and `ToolResultMessage` are in `packages/ai/src/types.ts` (`:1997`, `:1494`, `:1950`).
- `AgentEvent` is at `packages/agent/src/types.ts:1317-1346`.
- `AssistantMessageEvent` is at `packages/ai/src/types.ts:2348-2371`.

**Seam for an Erlang sidecar:** `packages/ai/src/providers/pi-native-server.ts:1-28` already serialises the `AssistantMessageEvent` stream as SSE (`POST /v1/pi/stream`, ending `data: [DONE]`). That is a ready protocol shape for the Rust↔Erlang boundary.

**Rust reuse** (manifests and doc headers read only, nothing built):
- **Usable as-is:** `omp-diff`, `omp-edit` (needs a thin writer adapter), `omp-vfs`, `omp-xfs`, `omp-iso`, `omp-vcs`, `omp-web`, `omp-builtins`, and `omp-ast` with its `wasm` feature off.
- **Sidecar rather than NIF:** `omp-shell` is large and tokio-driven. Its `approval.rs` is small enough to extract.
- **Not dependable:** `omp-natives` is a napi cdylib bound to Bun. Re-wrap the leaf crates as Rustler NIFs and copy only its napi-free engines (`utok/`, `tokens.rs`, `pty/`, `file_lock/`, `ipc/`).
- **Irrelevant:** `omp-predict` (word completion) and the TUI, voice and desktop-automation code.

**Not covered:**
- Streaming and provider-call internals: `streamAssistantResponse` (`agent-loop.ts:2346-3012`), the provider adapters, speculative execution, live steering and pause.
- Session internals: the `agent-session.ts` body, `session-manager.ts` and the retry policy in `turn-recovery.ts`.
- Task and extension code: the task workpool and yield files, the hooks runner, the extensions API and MCP.
- Compaction support files (`pruning`, `shake`, `tool-protection`) and `packages/{wire,snapcompact,mnemopi,metaharness,natives,utils}`.
- Function-level internals of `omp-ast`, `omp-web`, `omp-vcs` and `omp-iso`, and `crates/vendor/*`.
- Whether the crates build standalone outside the workspace, and the package dependency edges.
