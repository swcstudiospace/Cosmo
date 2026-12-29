
I couldn't submit this through `yield`, so the findings are in this message. The tool was withdrawn mid-task. I read the source with `grep` and `glob` only, because `read` was policy-denied outside the workspace, and I did no builds, tests or git commands.

## Summary

**Verdict: do not copy Evot code. Reimplement clean-room, as the owner ruled.** Evot's licence declarations contradict each other and the repo ships no licence text.

| Evidence | Location |
|---|---|
| README says Apache-2.0 | `evot/README.md:21` |
| Engine crate declares `license = "MIT"` | `src/engine/Cargo.toml:6` (`evotengine`, "Bend Engine - autonomous agent runtime") |
| App crate (`evot`) has no `license` field | `src/app/Cargo.toml` |
| Root workspace and NAPI crate have no `license` field | `Cargo.toml`, `cli/addon/Cargo.toml` |
| `cli/package.json` is `"private": true`, no licence | `cli/package.json:4` |
| No `LICENSE` or `COPYING` file anywhere | `.git/index` and the file glob; only `src/app/src/privacy/rules/data/NOTICE` exists (magpie, MIT, © 2026 yetone, for the privacy rule data) |
| CI ignores a root `LICENSE` that doesn't exist | `.github/workflows/ci.yml:8,13` |

- **Provenance:** checkout is a clone of `https://github.com/evotai/evot.git` at HEAD `cebe8a5e`.
- **Reuse risk:** both the engine's MIT and the README's Apache-2.0 would need attribution, and no licence text can be shipped.
- **Third-party origins:** Evot itself mirrors other projects' patterns, so some of its code may carry its own obligations.
  - pi (`context/tokens.rs`, `tools/file/mutex.rs`)
  - agy (`runner/hooks.rs:1`, `tools/process/*`, `app/agent/subagents.rs`)
  - droid (`compaction/config.rs`, `controller.rs`)
- **Owner ruling, found in the Cosmo base worktree:** `.wt/orch-base/.planning/PROJECT.md:11` says "owner ruling 2026-12-18: patterns only, no Evot code". `phases/203-three-agent-port-closeout/203-SUMMARY.md:98-101` says "no Evot code copied, quoted, or adapted line-by-line; no Evot notice is owed or claimed". `MILESTONES.md:5,7` and `STATE.md:30` record the W5 "Evot core (clean-room)" landing as PR #149, merge `5d46757fbf14…`, 2026-12-20.
- **Python build tag:** I could not read `python-build-final-2026-12-23` (git URLs and `git` via `exec` were unavailable). The ruling text comes from `.planning` on current main instead.
- **Clean-room caveat:** I have now read Evot code and the file:line notes below describe it. Implementers should work from the behavioural specs in this report, not from Evot's source. If you want to copy code instead, the owner would need a new ruling and Evot's maintainers would need to supply a licence.
- **Not NIF:** Evot is a Rust engine wrapped as a Node NAPI addon for a TypeScript/Bun CLI. Cosmo's equivalent is Rust behind Erlang NIFs, so the engine would need dirty schedulers or a resource-plus-message-passing bridge.

## Crate map

| Crate | Path | Role |
|---|---|---|
| `evotengine` (MIT) | `src/engine`, `lib.rs:1-52`, `#![deny(clippy::unwrap_used, expect_used)]` | Domain-agnostic agent runtime. Modules: agent, runner, context, provider, tools, spill, host, media, event, retry, types. |
| `evot` | `src/app` | Application layer: sessions and transcripts, run orchestration, tool-set assembly, subagents, privacy masking, cloud sync and share, ACP server, HTTP gateway and channels. Its only entry point is `api.rs`, guarded by `tests/base/architecture_test.rs`. |
| `evot-napi` | `cli/addon` | NAPI cdylib exposing the app crate to JS (`run.rs`, `host.rs`, `agent*.rs`, `privacy.rs`, `sync.rs`, …). |
| TS CLI | `cli/src` | Bun-compiled TUI and headless mode (`commands`, `render`, `term`, `session`, `native`). Registers host-owned tools such as `ask_user` and `plan`. |

Key engine dependencies (`src/engine/Cargo.toml:8-50`):
- **Core:** tokio, tokio-util (cancellation), reqwest, `command-group`, `cap-std`.
- **Search and files:** tree-sitter (9 grammars), `ignore`/`globset`/`grep`, `similar`.
- **Other:** `image`, `headless_chrome`, `html2text`.

## Engine architecture

**Turn engine** (`runner/driver.rs`)
- Entry points `agent_loop`/`agent_loop_continue` (`:60`, `:115`) feed `run_loop` (`:194`). Events go out over a bounded channel, and a closed receiver cancels the run (`:6-7`, `event_sink.rs:1-3`).
- The loop at `:353` runs: cancel check, optional yield at a provider-request boundary (`:361`, emits `SegmentYielded`), `TurnStart`, inject pending messages with input provenance (`:377-410`), stream the LLM call, handle error or abort (`:535-570`), run the compaction check (`:569`, `:748`), then the tool phase.
- The tool phase runs `ToolPlan::select` (`tool_plan.rs:17`). That returns `Reject` (response hit the length limit, so arguments may be truncated), `EndSegment`, `EndTurn` or `Dispatch`. `settled()` (`:52`) never settles on partial or failed terminal calls.
- Hooks (`runner/hooks.rs`) form a five-layer pipeline: PreInvocation steer framing, PreTool doom-loop check (`DoomLoopDetector::new(3)` at `:61`), PostInvocation thinking-only guard, follow-up drain, and Stop hooks including the incomplete-steps guard.
- `Agent` (`agent/core.rs:26`) is a builder over this loop, with `RunHandle` (`handle.rs`) and editable `PromptQueue`s (`agent/queue.rs:42`).

**Events** (`event.rs:40+`, `AgentEvent`)
- Variants: `AgentStart/End`, `SegmentYielded`, `TurnStart/End`, `MessageStart/Update/End`, `ToolExecutionStart/Update/End` (with `result_tokens` and `duration_ms`), `ProgressMessage`, `Error{kind: Provider|Runtime|InputRejected}`, `QuotaWait`, `OutageWait`, `ProviderDiagnostic`, `LlmCallStart/End`.
- Durable events await bounded capacity; progress callbacks are best-effort and never block tools.

**Tools** (`types/tool.rs:152`, trait `AgentTool`)
- Contract: name, schema, `prepare_arguments` shim, `parameter_aliases`, per-model `name_aliases`, `can_run_concurrently`, `ends_turn`, `ends_segment`, `takes_activity`, `on_context_compacted`, and `execute(params, ToolContext{cancel, on_update, on_progress, cwd, path_guard, spill, supports_image, step_index})`.
- Tool results carry `Retention {Normal, CurrentRun}` (`message.rs:20`).
- Execution (`runner/tool_exec.rs`):
  - `dispatch_width` (`:107`) groups adjacent concurrency-safe calls. Strategy is `Sequential`, `Parallel` or `Batched{n}` (`types/llm.rs:132`). Edit, write and host tools run alone.
  - `execute_tool_calls` (`:55`) uses `join_all` per group but appends results in call order. It takes one steering checkpoint per group and skips the remaining calls with a synthetic result if the user steers.
  - Results are spilled to disk past a threshold (`process_result :562`, `spill/fs.rs`).
- Built-in tools:
  - `read`, `bash`, `edit`, `write`.
  - `update_steps` checklist and `search_transcript`.
  - `schedule` and `manage_task`.
  - Readonly mode: grep, glob, BM25 `search`.
  - App-added: `invoke_subagent`, `manage_subagents`, `web_fetch`, `session_search`, model handoff.
- Tool-set assembly is in `app/agent/tools/build.rs:59`.

**Context management** (`context/`)
- Token counts are a cheap local approximation (`tokens.rs`). The real size comes from provider usage embedded in the transcript.
- Compaction is split into trigger (`trigger.rs:24`), plan (`plan.rs:58,73,85`), summary chain (`summary.rs:142`), executor and controller (`controller.rs:45`).
  - Triggers: usage threshold, explicit overflow error, safety refusal. Overflow and refusal get one compact-and-retry per user turn.
  - Planner: finds a cut point by walking back to `keep_recent_tokens` and snapping to a user or assistant message, never a tool result. It handles split turns and records file operations.
  - Summary chain: LLM summary, then a deterministic emergency summary (`emergency.rs`), with a model fallback. The overflow path skips the LLM.
  - Other: post-turn trigger at 80% (`config.rs:101`), the compact-and-retry suppression key (`controller.rs:35`), and the lossless reclaim transform (`transforms/reclaim.rs`).
- Other context pieces:
  - `sanitize.rs:14` repairs tool-call/result pairing; missing results become explicit failures.
  - `image_budget.rs` caps outgoing image bytes.
  - `limits.rs` holds turn/token/duration limits with an `IdleClock` that excludes time spent waiting on the user.

**Providers** (`provider/`)
- `StreamProvider` and `StreamEvent` (`traits.rs`); Anthropic, OpenAI-compatible and OpenAI Responses implementations; shared SSE (`stream/sse.rs`); JSON fallback; `json_repair.rs`; model catalog and resolver.
- Retry (`retry.rs`): exponential backoff from 2 s, ×2, capped at 30 s, ±20% jitter. Transport and server outages enter a cancellable 60 s long-wait (`llm_call.rs:24`), with 10 s network probes. Quota, rate-limit and protocol-incomplete errors stay bounded (`:35`).

**Sessions** (app crate)
- Storage trait (`session/storage/storage.rs:13`): sessions are metadata plus an append-only transcript.
  - `compare_and_append_entries` (`:64`) uses optimistic concurrency.
  - `load_active_entries` (`:73`) loads only from the last compact point. The filesystem backend reads the file tail backwards (`fs/storage.rs:369-373`).
  - Interrupted partial appends are truncated (`:267-270`), and session ids are validated against path traversal (`:33-38`).
- `TranscriptItem` (`types/transcript.rs:118`) includes user, assistant, tool result, `Compact`, observability facts and markers. Context items are filtered (`is_context_item :201`) and `Compact` stores the exact engine messages and compaction state.
- Session identity is deterministic via `SessionLocator` (`session/locator.rs`). Cloud sync uses push and pull with compare-and-append.
- Run orchestration (`agent/run/runtime.rs:144,386`): one run spans several engine segments with a single `RunStarted` and `RunFinished`. Persistence is the source of truth, and the UI outbox (`run/outbox.rs`) coalesces deltas and never cancels the run. `RunControl` owns prompt queues across engine swaps.

**Host boundary** (`engine/src/host/`, `cli/addon/src/host.rs:1-110`)
- One `HostBridge` trait (`bridge.rs`). Any host-owned tool becomes a `HostTool` that forwards over the bridge. The NAPI side parks a `oneshot` responder per `tool_call_id`, so parallel host calls resolve independently. This seam maps naturally onto an Elixir process boundary.

**Subagents** (`app/agent/subagents.rs`)
- Max 8 concurrent, 25 turns each, 8 KiB reports (`:51-53`). They run in a clean context or a forked one, never get spawn tools, and publish a `<task-notification>` to the parent's message bus.

**Privacy** (`app/privacy/`)
- `MaskingProvider` (`provider.rs:40`) wraps any provider, swaps secrets for keyed-hash placeholders (`vault.rs`) and restores them in the reply. Rules are data packs (`rules/pack.rs`). Uploads are scrubbed one-way (`scrub.rs`). All transports are built in one place (`models/transport.rs`).

## Patterns worth reimplementing

Ranked by value to Cosmo.

1. **Segment and turn settlement plan**: decide what a completed assistant turn permits before dispatching any work, so a failed or partial terminal tool call never ends the turn. See `runner/tool_plan.rs:9-60`.
2. **Concurrency-aware dispatch**: batch only adjacent concurrency-safe calls, keep results in call order, and take one steering checkpoint per group. See `runner/tool_exec.rs:55-129` and `types/tool.rs:221`.
3. **Steering and follow-up queues** that are editable, survive engine swaps, and requeue unadmitted entries on cancel. See `agent/queue.rs:42-232` and `app/run/control.rs`.
4. **Input provenance, separate from the provider role**: distinguishes authored user input, runtime notices and steering. See `types/input.rs:46-132`.
5. **Compaction architecture** of WHEN / WHAT / HOW / APPLY. See `context/compaction/mod.rs:1-9`, `trigger.rs:24`, `plan.rs:107-230`, `summary.rs:142`, `controller.rs:35,45,101,370`.
6. **Persisted transcript design**: append-only JSONL, compare-and-append, active-tail loading, partial-batch repair. See `fs/storage.rs:267-440`.
7. **Pair sanitization and replay rules**: complete missing tool results, drop thinking from other models, merge runtime notices into the preceding tool result. See `context/sanitize.rs:14,134,178` and `runner/llm_call.rs:85-97`.
8. **Resilient provider calls**: bounded retries, cancellable outage long-wait, and promoting an empty response to a retryable error. See `retry.rs:32-110` and `runner/llm_call.rs:24-35,390,499`.
9. **Loop guards**: doom-loop detector with canonical JSON and threshold 3 (`runner/doom_loop.rs:27-108`), thinking-only retry limited to 2 (`thinking_only_guard.rs:8`), incomplete-steps nudge once (`incomplete_steps_guard.rs:15`), and steer framing (`steer_framing.rs:18-82`).
10. **Edit tool matching** (`tools/file/edit.rs`): tiered exact, unicode, whitespace, NFKC match (`:457-780`), a nearest-region hint on failure (`hint.rs`), line-ending, BOM and quote-style preservation (`:824-960`), and edits applied in reverse position order.
11. **Per-file mutation queue** (`tools/file/mutex.rs:112`) and `PathGuard` built on cap-std (`types/path_guard.rs`).
12. **Tool-argument hardening**: alias normalization, schema validation with trivial coercion, JSON repair (`tools/validation.rs:12-176`, `provider/json_repair.rs:12-52`), model-aware name aliasing (`tools/naming.rs`), and the per-call `activity` phrase (`tools/activity.rs`).
13. **Spill of large results to disk** with a preview (`spill/fs.rs:7-82`) plus `search_transcript` to recover them.
14. **Background process framework**:
    - Unified message bus with delivery policy and priority, persisted across restarts (`tools/process/message_bus.rs:24-300`).
    - Setsid-spawned shells (`spawn.rs`) and a select-loop shell runner (`shell_runner.rs`).
    - Input-prompt detection (`input_prompt.rs`), idle nudger, timers and crons restored on resume, and orphaned-task reconciliation (`app/agent/orphaned_tasks.rs`).
15. **Execution limits excluding human wait time**: `IdleClock` with an RAII guard (`context/limits.rs:39-80`).
16. **Prompt cache hygiene**: static prompt base with per-turn dynamic sections after the cache boundary (`app/prompt/dynamic.rs:1-9`) and provider-anchored token estimates (`context/tokens.rs:1-10`).
17. **Privacy masking provider** wrapping the LLM boundary, with deterministic keyed placeholders so prompt caches stay valid (`privacy/vault.rs:1-10`, `provider.rs:40`).
18. **Test infrastructure** (`src/engine/tests/fixtures/`): `agent_harness`, `mock_server`, `recording_provider`, `message_dsl`, `compaction_assert`, SSE fixtures.

## Files

- `/home/administrator/src/repos/evot/README.md`: README declares Apache-2.0 (line 21).
- `/home/administrator/src/repos/evot/Cargo.toml`: workspace with no licence field.
- `/home/administrator/src/repos/evot/src/engine/Cargo.toml`: `evotengine` declares MIT.
- `/home/administrator/src/repos/evot/src/app/src/privacy/rules/data/NOTICE`: the only NOTICE (magpie MIT, privacy rule data).
- `/home/administrator/src/repos/evot/src/engine/src/runner/driver.rs`: core agent loop.
- `/home/administrator/src/repos/evot/src/engine/src/runner/tool_plan.rs`: turn-settlement planner.
- `/home/administrator/src/repos/evot/src/engine/src/runner/tool_exec.rs`: concurrency-aware tool dispatch and spill.
- `/home/administrator/src/repos/evot/src/engine/src/runner/hooks.rs`: five-layer hook pipeline.
- `/home/administrator/src/repos/evot/src/engine/src/runner/llm_call.rs`: streaming with retry, quota-wait and outage-wait.
- `/home/administrator/src/repos/evot/src/engine/src/event.rs`: `AgentEvent` model.
- `/home/administrator/src/repos/evot/src/engine/src/types/tool.rs`: `AgentTool` trait and `ToolContext`.
- `/home/administrator/src/repos/evot/src/engine/src/context/compaction/`: trigger, plan, summary, controller, executor.
- `/home/administrator/src/repos/evot/src/engine/src/context/sanitize.rs`: tool-pair repair and notice merging.
- `/home/administrator/src/repos/evot/src/engine/src/tools/file/edit.rs`: tiered edit matching.
- `/home/administrator/src/repos/evot/src/engine/src/tools/process/`: background shells, message bus, schedules.
- `/home/administrator/src/repos/evot/src/engine/src/host/`: engine-to-host bridge contract.
- `/home/administrator/src/repos/evot/src/app/src/session/storage/fs/storage.rs`: JSONL transcript store.
- `/home/administrator/src/repos/evot/src/app/src/agent/run/runtime.rs`: multi-segment run driver and persistence ordering.
- `/home/administrator/src/repos/evot/src/app/src/agent/subagents.rs`: subagent registry and tools.
- `/home/administrator/src/repos/evot/src/app/src/privacy/provider.rs`: masking provider wrapper.
- `/home/administrator/src/repos/evot/cli/addon/src/host.rs`: NAPI host bridge, the model for the Elixir boundary.
- `/home/administrator/src/repos/Cosmo/.wt/orch-base/.planning/PROJECT.md`: owner ruling, line 11.
- `/home/administrator/src/repos/Cosmo/.wt/orch-base/.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md`: clean-room attribution audit, lines 92-101.

## Architecture

Evot is three layers. A domain-agnostic Rust engine (`evotengine`) owns the turn loop, tools, compaction, providers and background tasks, and talks to its host only through a `HostBridge` trait. A Rust application crate (`evot`) owns sessions, runs, tool assembly, subagents, privacy masking, cloud sync and ACP/HTTP surfaces. A NAPI addon exposes that crate to a TypeScript/Bun terminal UI. Persistence is an append-only transcript treated as the source of truth, and live event delivery is decoupled from it.

For Cosmo, the natural mapping is the engine as a Rust NIF crate, with the host bridge and the app layer as OTP processes, sessions and queues as supervised GenServers, and the event stream as messages. That mapping is my inference, not something I verified in the Cosmo code.

I skipped (not read in detail): the TUI and rendering code under `cli/src`, the model catalog files, the HTTP gateway and channels, share and sync client internals, the suggestion workflow, the privacy rule data, and the bodies of the provider SSE decoders. The Python clean-room core in Cosmo (tag `python-build-final-2026-12-23`) was not inspected.The `yield` tool is unavailable, so this is the final report. It is complete as sent earlier, and nothing new has been added since.

## Summary

**License verdict: do not copy Evot code; reimplement clean-room, as the owner ruled.** Evot's licence declarations contradict each other and the repo ships no licence text.

| Evidence | Location |
|---|---|
| README says Apache-2.0 | `evot/README.md:21` |
| Engine crate `evotengine` declares `license = "MIT"` | `src/engine/Cargo.toml:6` |
| App crate, root workspace and NAPI crate have no `license` field | `src/app/Cargo.toml`, `Cargo.toml`, `cli/addon/Cargo.toml` |
| `cli/package.json` is `"private": true`, no licence | `cli/package.json:4` |
| No `LICENSE` or `COPYING` file anywhere | `.git/index` and file glob; the only NOTICE is `src/app/src/privacy/rules/data/NOTICE` (magpie, MIT, for privacy rule data) |
| CI ignores a root `LICENSE` path that doesn't exist | `.github/workflows/ci.yml:8,13` |

- **Provenance:** checkout is a clone of `github.com/evotai/evot` at HEAD `cebe8a5e`.
- **Third-party origins:** Evot mirrors patterns from pi (MIT), agy and droid in code comments, for example `context/tokens.rs`, `runner/hooks.rs:1`, `compaction/config.rs`.
- **Owner ruling (Cosmo main, `.wt/orch-base/.planning`):**
  - `PROJECT.md:11`: "owner ruling 2026-12-18: patterns only, no Evot code".
  - `phases/203-three-agent-port-closeout/203-SUMMARY.md:98-101`: no Evot code copied, quoted or adapted line-by-line, and no Evot notice owed or claimed.
  - `MILESTONES.md:5,7`: W5 "Evot core (clean-room)", PR #149, merge `5d46757fbf14`, 2026-12-20.
  - I could not read the tag `python-build-final-2026-12-23` itself, because git was unavailable; the ruling text comes from `.planning` on current main.
- **Clean-room caveat:** I have read Evot's code, so implementers should work from the specs below, not from Evot's source.
- **NAPI, not NIF:** Evot is a Rust engine wrapped as a Node NAPI addon for a TypeScript/Bun CLI. Cosmo's Rust-behind-Erlang-NIF equivalent would need dirty schedulers or a resource-plus-message-passing bridge.

## Crate map

| Crate | Path | Role |
|---|---|---|
| `evotengine` (MIT) | `src/engine`, `lib.rs:1-52`, denies `unwrap`/`expect` | Domain-agnostic agent runtime: agent, runner, context, provider, tools, spill, host, media, event, retry |
| `evot` | `src/app` | Sessions and transcripts, run orchestration, tool assembly, subagents, privacy masking, cloud sync and share, ACP server, HTTP gateway. Only entry point is `api.rs`, guarded by `tests/base/architecture_test.rs` |
| `evot-napi` | `cli/addon` | NAPI cdylib exposing the app crate to JS |
| TS CLI | `cli/src` | Bun-compiled TUI and headless mode; registers host-owned tools (`ask_user`, `plan`) |

## Engine architecture

**Turn engine** (`runner/driver.rs`)
- `agent_loop` `:60` and `agent_loop_continue` `:115` call `run_loop` `:194`. Events go over a bounded channel; a closed receiver cancels the run (`:6-7`, `event_sink.rs:1-3`).
- The loop at `:353` runs: cancel check, optional yield at a provider-request boundary (`:361`, emits `SegmentYielded`), `TurnStart`, inject pending messages with input provenance (`:377-410`), stream the LLM call, handle error or abort (`:535-570`), compaction check (`:569`, `:748`), then the tool phase.
- The tool phase starts with `ToolPlan::select` (`tool_plan.rs:17`), which returns `Reject` (response hit the length limit), `EndSegment`, `EndTurn` or `Dispatch`. `settled()` (`:52`) never settles on partial or failed terminal calls.
- Hooks (`hooks.rs`) form a five-layer pipeline: PreInvocation steer framing, PreTool doom-loop check (`DoomLoopDetector::new(3)` at `:61`), PostInvocation thinking-only guard, follow-up drain, and Stop hooks including the incomplete-steps guard.
- `Agent` (`agent/core.rs:26`) is a builder over this loop, with `RunHandle` and editable `PromptQueue`s (`agent/queue.rs:42`).

**Events** (`event.rs:40+`, `AgentEvent`)
- Variants: `AgentStart/End`, `SegmentYielded`, `TurnStart/End`, `MessageStart/Update/End`, `ToolExecutionStart/Update/End`, `ProgressMessage`, `Error{kind: Provider|Runtime|InputRejected}`, `QuotaWait`, `OutageWait`, `ProviderDiagnostic`, `LlmCallStart/End`.
- `ToolExecutionEnd` carries `result_tokens` and `duration_ms`.

**Tools** (`types/tool.rs:152`, trait `AgentTool`)
- Contract: name, schema, `prepare_arguments` shim, parameter aliases, per-model name aliases, `can_run_concurrently`, `ends_turn`, `ends_segment`, `takes_activity`, `on_context_compacted`, and `execute(params, ToolContext)`.
- `ToolContext` carries `cancel`, `on_update`, `on_progress`, `cwd`, `path_guard`, `spill`, `supports_image`, `step_index`.
- Results carry `Retention {Normal, CurrentRun}` (`message.rs:20`).
- Dispatch (`runner/tool_exec.rs`):
  - `dispatch_width` (`:107`) groups adjacent concurrency-safe calls. Strategy is `Sequential`, `Parallel` or `Batched{n}` (`types/llm.rs:132`). Edit, write and host tools run alone.
  - `execute_tool_calls` (`:55`) uses `join_all` per group but appends results in call order. It takes one steering checkpoint per group and skips the remaining calls with a synthetic result if the user steers.
  - Large results spill to disk (`process_result :562`, `spill/fs.rs`).
- Built-in tools: `read`, `bash`, `edit`, `write`, `update_steps`, `search_transcript`, `schedule`, `manage_task`. Readonly mode adds grep, glob and a BM25 `search`. The app adds `invoke_subagent`, `manage_subagents`, `web_fetch`, `session_search` and model handoff. Tool-set assembly is in `app/agent/tools/build.rs:59`.

**Context management** (`context/`)
- Token counts are a cheap local approximation (`tokens.rs`); the real size comes from provider usage in the transcript.
- Compaction is split into trigger (`compaction/trigger.rs:24`), plan (`plan.rs:58,73,85`), summary chain (`summary.rs:142`), executor and controller (`controller.rs:45`).
  - Triggers: usage threshold, explicit overflow error, safety refusal. Overflow and refusal get one compact-and-retry per user turn.
  - Planner: walks back to `keep_recent_tokens` and snaps to a user or assistant message, never a tool result. It handles split turns and records file operations.
  - Summary chain: LLM summary, then a deterministic emergency summary (`emergency.rs`), with a model fallback. The overflow path skips the LLM.
  - Other: post-turn trigger at 80% (`config.rs:101`), a suppression key after a failed compaction (`controller.rs:35`), and the lossless reclaim transform (`transforms/reclaim.rs`).
- `sanitize.rs:14` repairs tool-call/result pairing, with missing results becoming explicit failures. `image_budget.rs` caps outgoing image bytes. `limits.rs` holds turn, token and duration limits, with an `IdleClock` that excludes time waiting on the user.

**Providers** (`provider/`)
- `StreamProvider` and `StreamEvent` (`traits.rs`), Anthropic, OpenAI-compatible and OpenAI Responses implementations, shared pull-based SSE, JSON fallback, `json_repair.rs`, and a model catalog and resolver.
- Retry (`retry.rs`): backoff from 2 s, ×2, capped at 30 s, ±20% jitter. Transport and server outages enter a cancellable 60 s long-wait (`llm_call.rs:24`) with 10 s network probes (`:29`). Quota, rate-limit and protocol-incomplete errors stay bounded (`:35`).

**Sessions** (app crate)
- Storage trait (`session/storage/storage.rs:13`): sessions are metadata plus an append-only transcript.
  - `compare_and_append_entries` (`:64`) uses optimistic concurrency.
  - `load_active_entries` (`:73`) loads only from the last compact point. The filesystem backend reads the file tail backwards (`fs/storage.rs:369-373`).
  - Interrupted partial appends are truncated (`:267-270`), and session ids are validated against path traversal (`:33-38`).
- `TranscriptItem` (`types/transcript.rs:118`) includes user, assistant, tool result, `Compact`, observability facts and markers. `Compact` stores the exact engine messages and compaction state.
- Session identity is deterministic via `SessionLocator` (`session/locator.rs`). Cloud sync pushes and pulls with compare-and-append.
- One run spans several engine segments with a single `RunStarted` and `RunFinished` (`agent/run/runtime.rs:144,386`). Persistence is the source of truth; the UI outbox (`run/outbox.rs`) coalesces deltas and never cancels the run. `RunControl` owns prompt queues across engine swaps.

**Host boundary** (`engine/src/host/`, `cli/addon/src/host.rs:1-110`)
- One `HostBridge` trait (`bridge.rs`). Any host-owned tool becomes a `HostTool` that forwards over the bridge. The NAPI side parks a `oneshot` responder per `tool_call_id`, so parallel host calls resolve independently. This seam maps naturally onto an Elixir process boundary.

**Subagents** (`app/agent/subagents.rs:51-53`)
- Max 8 concurrent, 25 turns each, 8 KiB reports. They run in a clean or forked context, never get spawn tools, and publish a `<task-notification>` to the parent's message bus.

**Privacy** (`app/privacy/`)
- `MaskingProvider` (`provider.rs:40`) wraps any provider, swaps secrets for keyed-hash placeholders (`vault.rs`) and restores them in the reply. Rules are data packs (`rules/pack.rs`). Uploads are scrubbed one-way (`scrub.rs`).

## Patterns worth reimplementing

Ranked by value to Cosmo.

1. Turn-settlement plan before dispatch (`tool_plan.rs:9-60`).
2. Concurrency-aware dispatch with ordered results and per-group steering checkpoints (`tool_exec.rs:55-129`, `types/tool.rs:221`).
3. Editable steering and follow-up queues that survive engine swaps and requeue on cancel (`agent/queue.rs:42-232`).
4. Input provenance kept separate from the provider role (`types/input.rs:46-132`).
5. Compaction as WHEN / WHAT / HOW / APPLY (`compaction/mod.rs:1-9`, `trigger.rs:24`, `plan.rs:107-230`, `summary.rs:142`, `controller.rs:35,45,101,370`).
6. Append-only JSONL transcript with compare-and-append and active-tail loading (`fs/storage.rs:267-440`).
7. Tool-pair sanitization and replay rules (`sanitize.rs:14,134,178`, `llm_call.rs:85-97`).
8. Resilient provider calls with an outage long-wait (`retry.rs:32-110`, `llm_call.rs:24-35,390,499`).
9. Loop guards: doom-loop (`doom_loop.rs:27-108`), thinking-only (`thinking_only_guard.rs:8`), incomplete-steps (`incomplete_steps_guard.rs:15`), steer framing (`steer_framing.rs:18-82`).
10. Edit tool: tiered exact, unicode, whitespace and NFKC matching, nearest-region hint on failure, line-ending, BOM and quote preservation (`tools/file/edit.rs:457-960`, `hint.rs`).
11. Per-file mutation queue (`file/mutex.rs:112`) and cap-std `PathGuard` (`types/path_guard.rs`).
12. Tool-argument hardening: aliases, schema validation with coercion, JSON repair, model-aware name aliases (`tools/validation.rs:12-176`, `provider/json_repair.rs:12-52`, `tools/naming.rs`).
13. Spill of large results to disk with a preview (`spill/fs.rs:7-82`).
14. Background process framework: message bus with delivery policy and priority, persisted across restarts (`process/message_bus.rs:24-300`), setsid spawn, a shell runner, input-prompt detection, timers and crons restored on resume, orphaned-task reconciliation (`app/agent/orphaned_tasks.rs`).
15. Execution limits that exclude human wait time (`limits.rs:39-80`).
16. Static prompt base plus per-turn dynamic sections after the cache boundary (`app/prompt/dynamic.rs:1-9`).
17. Privacy masking provider with deterministic keyed placeholders (`privacy/vault.rs:1-10`).
18. Test fixtures: agent harness, mock server, recording provider, message DSL, compaction asserts (`src/engine/tests/fixtures/`).

## Files

- `/home/administrator/src/repos/evot/README.md`: declares Apache-2.0 (line 21).
- `/home/administrator/src/repos/evot/src/engine/Cargo.toml`: `evotengine` declares MIT.
- `/home/administrator/src/repos/evot/src/engine/src/runner/driver.rs`: core agent loop.
- `/home/administrator/src/repos/evot/src/engine/src/runner/tool_plan.rs`: turn-settlement planner.
- `/home/administrator/src/repos/evot/src/engine/src/runner/tool_exec.rs`: concurrency-aware dispatch and spill.
- `/home/administrator/src/repos/evot/src/engine/src/runner/hooks.rs`: hook pipeline.
- `/home/administrator/src/repos/evot/src/engine/src/runner/llm_call.rs`: streaming with retry and outage wait.
- `/home/administrator/src/repos/evot/src/engine/src/event.rs`: `AgentEvent`.
- `/home/administrator/src/repos/evot/src/engine/src/types/tool.rs`: `AgentTool` trait and `ToolContext`.
- `/home/administrator/src/repos/evot/src/engine/src/context/compaction/`: trigger, plan, summary, controller, executor.
- `/home/administrator/src/repos/evot/src/engine/src/tools/file/edit.rs`: tiered edit matching.
- `/home/administrator/src/repos/evot/src/engine/src/tools/process/`: background shells and message bus.
- `/home/administrator/src/repos/evot/src/engine/src/host/`: engine-to-host bridge.
- `/home/administrator/src/repos/evot/src/app/src/session/storage/fs/storage.rs`: JSONL transcript store.
- `/home/administrator/src/repos/evot/src/app/src/agent/run/runtime.rs`: multi-segment run driver.
- `/home/administrator/src/repos/evot/src/app/src/agent/subagents.rs`: subagents.
- `/home/administrator/src/repos/evot/src/app/src/privacy/provider.rs`: masking provider.
- `/home/administrator/src/repos/evot/cli/addon/src/host.rs`: NAPI host bridge.
- `/home/administrator/src/repos/Cosmo/.wt/orch-base/.planning/PROJECT.md`: owner ruling, line 11.
- `/home/administrator/src/repos/Cosmo/.wt/orch-base/.planning/phases/203-three-agent-port-closeout/203-SUMMARY.md`: attribution audit, lines 92-101.

## Architecture

Evot has three layers. A domain-agnostic Rust engine owns the turn loop, tools, compaction, providers and background tasks, and reaches its host only through a `HostBridge` trait. A Rust application crate owns sessions, runs, tool assembly, subagents, privacy masking, cloud sync and the ACP and HTTP surfaces. A NAPI addon exposes that crate to a TypeScript/Bun terminal UI. The append-only transcript is the source of truth, and live event delivery is decoupled from it.

For Cosmo, the natural mapping is the engine as a Rust NIF crate with the host bridge and app layer as OTP processes. That mapping is my inference and I did not check it against the Cosmo code.

## Not covered

- TUI and rendering code under `cli/src`.
- Model catalog files.
- HTTP gateway and channels, share and sync client internals, and the suggestion workflow.
- Privacy rule data.
- Provider SSE decoder bodies.
- The Python clean-room core in Cosmo at tag `python-build-final-2026-12-23` (git was unavailable).
- Anything deeper than signature level in files I only grepped for signatures (`bash.rs`, `subagents.rs`, `message_bus.rs`).The terminal `yield` tool was withdrawn mid-task, so I could not submit the report through it. Every other tool I tried afterwards (`status`, `report_issue`) was refused, so the full report is the one in my previous message.

Bottom line:
- **License:** do not copy Evot code; reimplement clean-room, as the owner ruled on 2026-12-18 (patterns only, no Evot code).
  - README says Apache-2.0 (`README.md:21`).
  - The engine crate declares MIT (`src/engine/Cargo.toml:6`).
  - The app, root and addon crates declare nothing.
  - No `LICENSE` file is tracked in the repo.
- **Ruling evidence:** found in the Cosmo base worktree at `.planning/PROJECT.md:11` and `phases/203-three-agent-port-closeout/203-SUMMARY.md:98-101`. I could not read tag `python-build-final-2026-12-23` directly because git was unavailable.
- **Architecture, crate map and the 18 ranked reimplementation patterns:** in my previous message, each with file:line.
- **Not covered:** the TUI under `cli/src`, the model catalog, the HTTP gateway and channels, the share and sync client internals, the privacy rule data, and the provider SSE decoder bodies. I did not inspect the Python clean-room core in the tag.The `yield` tool was withdrawn mid-task, so I could not submit through it. My full report is in my earlier message; this is the short version, which does not repeat that message's detail.

**License verdict: do not copy Evot code; reimplement clean-room, as the owner ruled.**
- **Contradictory declarations:**
  - The README says Apache-2.0 (`README.md:21`, re-checked just now).
  - The engine crate declares MIT (`src/engine/Cargo.toml:6`).
  - The app, root and addon crates declare nothing.
- **No licence text:** no `LICENSE` file is tracked in the repo.
- **Owner ruling:** found in the Cosmo base worktree at `.planning/PROJECT.md:11` ("owner ruling 2026-12-18: patterns only, no Evot code") and `phases/203-three-agent-port-closeout/203-SUMMARY.md:98-101`. I could not read tag `python-build-final-2026-12-23` directly because git was unavailable.
- **Clean-room caveat:** I have now read Evot's code, so implementers should work from the specs in my earlier report, not from Evot's source.

**Architecture and patterns:**
- **Layers:** Evot has three layers: a Rust engine, `evotengine` (MIT); a Rust application crate; and a NAPI addon behind a TypeScript CLI.
- **Detail:** the earlier report maps the turn engine, events, tools, context management, sessions, host bridge, subagents and privacy to file:line. It ranks 18 patterns to reimplement.

**Not covered:**
- the TUI under `cli/src`
- the model catalog
- the HTTP gateway and channels
- the share and sync client internals
- the privacy rule data
- the provider SSE decoder bodies
- the Python clean-room core in the tagI could not submit through `yield`: it was withdrawn mid-task and is not in my function list. Calls to `report_issue` and `status` were refused. This text is the final result, and nothing is added to my earlier report.

**License verdict: do not copy Evot code; reimplement clean-room, as the owner ruled.**
- The README says Apache-2.0 (`README.md:21`).
- The engine crate `evotengine` declares MIT (`src/engine/Cargo.toml:6`).
- The app, root and addon crates declare no licence.
- No `LICENSE` or `COPYING` file is tracked in the repo.
- The owner ruling of 2026-12-18 ("patterns only, no Evot code") is at `.planning/PROJECT.md:11` and `phases/203-three-agent-port-closeout/203-SUMMARY.md:98-101` in the Cosmo base worktree. I could not read tag `python-build-final-2026-12-23` directly because git was unavailable.
- I have read Evot's code, so implementers should work from the specs in my earlier report, not from Evot's source.

**Architecture:** three layers: a Rust engine (`evotengine`), a Rust application crate (`evot`), and a NAPI addon (`evot-napi`) behind a TypeScript CLI. The addon is NAPI, not an Erlang NIF.
- **Turn engine:** `runner/driver.rs:194,353`, with the turn-settlement plan in `runner/tool_plan.rs:9-60`.
- **Events:** `event.rs:40`.
- **Tools:** the `AgentTool` trait (`types/tool.rs:152`) and concurrency-aware dispatch (`runner/tool_exec.rs:55-129`).
- **Context management:** compaction in `context/compaction/` (trigger, plan, summary chain, controller) and tool-pair repair in `context/sanitize.rs:14`.
- **Sessions:** append-only JSONL transcript with compare-and-append (`session/storage/fs/storage.rs`, `storage.rs:64`).
- **Host bridge:** `engine/src/host/` and `cli/addon/src/host.rs`.

My earlier message has the full crate map and the 18 ranked reimplementation patterns, each with file:line.

**Not covered:**
- the TUI under `cli/src`
- the model catalog
- the HTTP gateway and channels
- the share and sync client internals
- the privacy rule data
- the provider SSE decoder bodies
- the Python clean-room core in the tag
