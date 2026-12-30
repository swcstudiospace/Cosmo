# Agent Harness Forensics — Hermes Agent, Prime Agent, Evot, Omp vs Cosmo

**Scope.** Synthesis of four completed forensic source reports (`docs/research/forensics/hermes-agent.md`,
`prime-agent.md`, `evot.md`, `omp.md`) against the Cosmo host (`cosmo_host/`, read directly at the
current checkout). Cosmo paths are relative to the repository root; report-internal anchors are cited as
`hermes §n` / `prime §n` / `evot §n` / `omp §n` with the original file:line kept where needed.
Read-only synthesis; no code was run. Every claim below is grounded in the four reports or in Cosmo
source read for this dossier; reasoning not directly asserted by source or report is marked `[INFERENCE]`.

## 1. Executive summary

**Verdict.** Cosmo is not behind these four harnesses as a *governed runtime*; it is behind them as a
*conversational agent engine*. Cosmo already has the strongest deterministic substrate of the five:
a separate proved turn kernel over framed JSON (`cosmo_host/lib/cosmo_host/agent/core.ex:1-12`), a
CRC-32-framed, single-writer-leased journal with torn-tail preservation and operator repair
(`cosmo_host/lib/cosmo_host/agent/journal/file.ex:8-60,164-225`), byte-exact tool-call verification
(`cosmo_host/lib/cosmo_host/agent/verifier.ex:1-11`), workspace compare-and-swap confinement
(`hermes §12`), `bwrap`/guest shell jobs (`cosmo_host/lib/cosmo_host/agent/tools/shell.ex:1-35`),
durable approvals re-asked across restart (`session.ex:1649-1694,1866-1891`), OTP supervision with
`Reviver`/`Warden` give-up persistence (`supervisor.ex:16-78`; `reviver.ex:1-25`), and first-class goals
with per-turn judging (`goals.ex:4-8`). What Cosmo lacks is the **ordinary agent loop craftsmanship**
the four harnesses accumulated: provider-grade request economics (usage-anchored budgets, multi-arm
compaction, prompt caching, streaming), resilient provider clients with error taxonomy/retry/quota
parking and cost accounting, path/effect-aware tool scheduling, mid-turn steering with lossless
versioned queues and durable coalesced inboxes, structured recoverable subagents, extensible hook and
capability systems, and queryable branched sessions. Cosmo compensates for an opaque work-order provider
(Muse polling) with durability and proof, not with adaptive context control; the four harnesses assume a
direct streaming LLM API and invest heavily there. The highest-leverage work is to **keep the kernel,
journal, verifier, isolation and supervision** and add traditional agent logic around them: context
economics first, then provider resilience/accounting, turn steering and inbox, tool dispatch, safety
engine depth, subagent coordination, and session query/branching.

**Top 10 findings.**

1. **Cosmo's compaction is a single byte-threshold turn-end summary; all four harnesses use
   usage-anchored, multi-arm compaction.** Cosmo triggers on `:agent_compact_bytes` (default 40,000),
   one summary request with an 8,000-byte cap and a `through` seq (`compaction.ex:4-37,90-130`;
   `session.ex:2318-2396,2362-2371`). Hermes prunes old tool results first, prepares compaction ahead
   of time and splices only on durable `message_uid` structure match (`hermes §10.8`);
   Prime uses usage-anchored budgeting, threshold/overflow/empty-reply/requested arms, split-turn
   two-pass summaries and a recent-state anchor (`prime §3`); Evot has a four-stage controller with
   overflow/refusal recovery, micro-reclaim and deterministic fallback (`evot §3,§10.6`);
   Omp has shake/prune/snapcompact/native/handoff methods with six triggers (`omp §3`).
2. **Cosmo has no prompt caching or cache-stable prompt layout; three harnesses treat caching as a
   first-class invariant.** Cosmo renders one text prompt per request with fixed sections and a random
   per-request header tag (`provider/prompt.ex:7-30,58-110`). Hermes splits stable/context/volatile
   tiers, registers scaffold prefixes, places `cache_control` breakpoints and forbids non-compression
   prompt mutation (`hermes §3,§10.3`); Prime audits a byte-exact `cached_prefix_len` with tests
   (`prime §3,§10.2`); Evot emits a static/dynamic boundary and Anthropic breakpoints plus
   `prompt_cache_key` (`evot §3`); Omp aligns a trailing `<project-context>` to the cache breakpoint and
   runs a ski-rental cache warmer (`omp §3,§10.6`).
3. **Cosmo's provider layer is a request/reply work-order seam with two providers; the report set
   documents streaming, multi-provider failover, typed failure classification, quota parking and cost
   accounting as standard.** Cosmo's `Provider` has `request/3`, optional `transcript_budget/1` and
   `cancel_dispatch/2`, idempotent digest and capacity/outage windows (`provider.ex:1-38,79-88,122-144`;
   `session.ex:64-68`; `provider/muse.ex:34,46-69`), with input/output tokens only
   (`session.ex:2470-2482`). Hermes has plugin provider profiles, fallback chains, auxiliary routing,
   cache/cost usage rows (`hermes §7`); Prime has 9 provider APIs, failover, quota park with durable
   wake, cache pricing (`prime §7,§10.10`); Evot has 3 wire protocols with SSE, retry classification and
   outage probes (`evot §7`); Omp has 108 provider files, credential rotation, in-flight limits and a
   cost gate (`omp §7`).
4. **Cosmo already does path/owner-safe per-call isolation but has no batch planner.** Every tool call
   is an independent supervised task with timeout and owner-death monitoring
   (`session.ex:2672-2694,2701-2734`; `tools.ex:119-160`); results arrive completion-ordered and keyed
   by call id (`session.ex:527-549,2736-2798`). Hermes classifies and reserves canonical paths, keeps
   reader↔reader parallel and closes on writer overlap (`hermes §2,§10.2`); Omp launches all calls and
   exposes `earlierSettled` dependencies while emitting results in call order (`omp §2,§10.3`); Evot
   narrows batches to consecutive `can_run_concurrently` tools with a steering checkpoint (`evot §2`);
   Prime serializes any batch containing a `Sequential` tool and awaits results in source order
   (`prime §2`).
5. **Cosmo has durable approvals but a narrow policy engine and no approval intelligence/breaker or
   request-side secret vault.** Cosmo denies root deletes/device writes/fork bombs and `.git`/`.env*`
   writes, asks on `.github`, applies operator rules and plan mode, journals approvals before showing
   them, and gates every call byte-exactly (`policy.ex:7-15,31-104`; `session.ex:1866-1891`;
   `verifier.ex:1-11`). Hermes adds ~13k lines of shell-aware detection, an LLM guardian
   `APPROVE|DENY|ESCALATE` with a consecutive-denial breaker, and import-frozen YOLO (`hermes §4,§8,§10.6`);
   Omp has tiered approval modes, cached path/folder grants, restricted folders and a command policy
   analyzer (`omp §8`); Evot and Omp mask secrets in the request path with vaulted placeholders and
   streaming restore (`evot §3,§10.8`; `omp §8`), while Cosmo's redaction is output-side only
   (`redact.ex:1-40`; `tool_stream.ex:1-21,285-286`).
6. **Cosmo has lanes and withdrawable queues but not the steering/inbox machinery of the others.**
   Cosmo holds `follow_up`/`continuation` until a turn would end, admits `steering`/asides at kernel
   open, supports `withdraw`, and lets the kernel interrupt a tool (`session.ex:58,1311-1330,1388-1397,1565-1574`;
   `agent.ex:78-92,190`). Hermes adds durable admission queues with owner epochs and turn leases with a
   liveness watchdog (`hermes §5,§10.5`); Evot has UUID+version queues with optimistic edit/reorder and
   lossless front-requeue across engine swaps (`evot §2,§10.4`); Prime has durable inboxes with
   coalesced wake rows and pull-mode thresholds (`prime §5,§10.8`); Omp queues per-message identity and
   returns live-taken steering on abort (`omp §5`).
7. **Cosmo's subagent orchestration is strong in supervision and weak in structured, durable
   coordination.** Cosmo has delegate (depth 2, four concurrent children, parent-tool subset,
   no memory/lesson/ask in children; `tools/delegate.ex:1-19`), superpose branch/judge runs, child
   sessions with `kind/depth/parent` (`agent.ex:33-36`), goals, scheduler, workpool with LAND
   invariants (`workpool.ex:1-35`) and learning reviews (`learning.ex:4-15`). The harnesses add
   schema-validated terminal returns and typed workpools (Omp `yield`/workpool, `omp §10.7`; Prime
   `rlm.collect` telemetry and `busy_wait` breaker, `prime §6,§10.11`), family-scoped A2A messaging and
   durable boards (Prime `prime §6,§10.9`), settled effect fences for uncertain mutations (Hermes
   `hermes §5,§10.4`), and isolated subagent workspaces (Omp worktrees/ovnfs, `omp §6`).
8. **Cosmo's journal integrity is best-in-class, but the session model is flat and only plain-text
   searchable.** Cosmo writes CRC-framed arrays, leased single-writer, seq-replacing idempotently, with
   torn-frame preservation and repair (`journal/file.ex:8-60,164-225`; `journal.ex:1-16`), plus
   `history_search` within a journal (`tools/history.ex:1-8`) and plain-text cross-session search
   (`tools/session_search.ex:3-9`; `journal.ex:20-30`). Prime/Evot/Omp all have parent-id trees with
   branches and retained-tail context rebuilds (`prime §5`; `evot §5`; `omp §5`); Hermes and Omp have
   FTS5 indexes (`hermes §5`; `omp §5`); Omp adds blob externalization, checkpoints/rewind and a title
   slot (`omp §5,§10.13`).
9. **Cosmo uniquely combines a proved kernel with a durable effect protocol, verifier and isolation;
   none of the four has anything comparable.** Cosmo opens a separate OS-process kernel per turn,
   verifies tool descriptors and call arguments before/after execution, refuses truncated args for
   non-reads, confines workspace edits to shown lines with CAS, and runs shell only under `bwrap`/guest
   with no network (`core.ex:1-12`; `verifier.ex:1-11`; `session.ex:2681-2789`; `tools.ex:119-160`;
   `jobs.ex:1-28`; `hermes §12`; `prime §12`; `evot §12`; `omp §12`). Prime and Evot ship no approval
   engine and explicitly or effectively non-sandboxed execution (`prime §8`; `evot §8`); Hermes and Omp
   compensate with approvals and worktrees rather than verification.
10. **Cosmo's hook system is compact and fail-closed, but lacks the event breadth, result transforms and
    capability/plugin layer of the others.** Cosmo composes guards at `before_model`/`before_tool`/`stop`
    with first-deny-wins, any-ask, sequential rewrites, crash-to-deny for `before_tool` and crash-ignore
    for model/stop (`hook.ex:1-40`; `hooks.ex:3-4,19-28,44-127`). Hermes has plugin lifecycle hooks,
    request/execution middleware, result transforms, observers and out-of-process plugins (`hermes §9`);
    Omp has ~29 hook events with field-wise `tool_result` merging, a capability registry with provenance
    and a plugin marketplace (`omp §9,§10.11`); Evot has an external NDJSON session hook and ACP-supplied
    MCP (`evot §9`); Prime has awaited event subscriptions and refinable harness state (`prime §9`).

## 2. One-page contrast matrix

Each cell is terse; anchors are to the harness report section (with its key source anchor) or to the
Cosmo host file:line. `—` means "not present in the report's scope / absence documented in report".

| Dimension | Hermes | Prime | Evot | Omp | Cosmo |
| --- | --- | --- | --- | --- | --- |
| **Turn loop / state machine** | ~40 sibling phase modules, verdict `continue/break/return`, `max_iterations=500` (hermes §2; `conversation_loop.py:1748`, `turn_*.py`) | pure Rust `pa-agent` loop with awaited hooks; explicit steer/follow-up/continuation polls (prime §2; `agent_loop/run.rs:21-262`) | Tokio `run_loop` with segment yields, `ToolPlan`, doom-loop/thinking-only/incomplete guards, limits (evot §2; `driver.rs:194-929`, `tool_plan.rs:16-48`) | `drive` phase machine over `turn→tools→followUp`, streaming snapshots, continuation caps (omp §2; `drive.ts:1-38`, `agent-loop.ts:1745-1765`) | GenServer + separate proved turn kernel, FIFO effects, 32 model calls/turn, hook guards (cosmo: `session.ex:1-29,51`; `core.ex:1-12`; `hooks.ex:19-28`) |
| **Persistence / resume / recovery** | SQLite `state.db`, durable admissions, turn leases+watchdog, FTS5, resumable subagents (hermes §5; `_schema_ddl.py:331-512`) | JSONL tree entries with parentId, tail repair, windowed reads, kernel dill snapshot + HMAC (prime §5; `session/manager/repair.rs:10-145`; `snapshot_mac.rs:1-110`) | JSONL batches, flock+CAS with rebase, `Compact`/`Marker` control points, torn-tail truncation, no lease/CRC (evot §5; `storage.rs:67-119,270-314`) | JSONL tree with title slot/activeLeaf/blobs/cold stow, crash recovery, checkpoints/rewind (omp §5; `session-entries.ts:596-616`, `session-manager.ts:1479-1620`) | CRC-32 framed append, exclusive lease, seq-replace idempotency, torn frame file + repair; Reviver/Warden give-up (cosmo: `journal/file.ex:8-60,164-225`; `journal.ex:1-16`; `reviver.ex:1-25`) |
| **Context compaction** | prune tool results → structured aux summary, head/tail, prepare-ahead + UID splice, preflight gate (hermes §3; `prepared_compaction.py:1-51`; `turn_preflight.py:89-147`) | usage-anchored budget, 4 arms, split-turn 2-pass, recent-state anchor, 16 MiB var prune (prime §3; `compaction.rs:12-18,169-199`; `compaction_exec.rs:44-120`) | 4-stage trigger/plan/LLM-or-deterministic/apply, overflow/refusal arms, micro-reclaim, 7-section summary (evot §3; `compaction/controller.rs:137-314`) | multi-method: handoff/native/shake/prune/snapcompact, six triggers incl. mid-turn/idle (omp §3; `context-settings.ts:160`; `snapcompact.ts:1-58`) | one LLM summary at turn end when rendered transcript > 40,000 bytes, 8,000-byte cap, `through` seq, pinned latest input (cosmo: `compaction.ex:4-37,90-130`; `session.ex:2318-2396`) |
| **Prompt caching / stable prompts** | 3 cache tiers, 4 breakpoints, registered scaffold prefixes, compression-only break, snapshot test (hermes §3; `system_prompt.py:1-9,850-930`; `prompt_caching.py:1-5`) | static layer files + audited byte-exact `cached_prefix_len`, per-model TOML prompt extras (prime §3; `system_prompt.rs:134-267`; `model_prompts.rs:1-50`) | static/dynamic boundary marker, Anthropic `cache_control` + `prompt_cache_key=session_id` (evot §3; `anthropic/request.rs:174-214`) | template prompt, trailing `<project-context>` at cache breakpoint, ski-rental cache warmer (omp §3; `system-prompt.ts:1260-1282`; `cache-warmer.ts:1-37`) | one 65,536-byte text prompt per request, fixed sections, random per-request header tag; no cache layer (cosmo: `provider/prompt.ex:7-30,58-110`) |
| **Tool scheduling & parallelism** | path-aware planner: classify, canonical path reserve, writer closes run, 8 workers (hermes §2; `tool_dispatch_helpers.py:321-461`) | parallel unless any `Sequential`, preflight serial, `tokio::spawn`, source-order results (prime §2; `agent_loop/tools.rs:42-245`) | Sequential/Parallel/Batched, `can_run_concurrently` width, steering checkpoint per partition (evot §2; `tool_exec.rs:55-129`) | launch all at once, `earlierSettled` deps, interruptible vs side-effect signals, call-order history (omp §2; `agent-loop.ts:3871-3893,3960-3990`) | every call independent `Task.Supervisor.async_nolink`, timeout+owner monitor, results completion-ordered by id (cosmo: `session.ex:527-549,2672-2734`; `tools.ex:119-160`) |
| **Approval / safety engine** | ~13k-line shell-aware detection, smart LLM guardian, denial breaker, per-profile allowlist, frozen YOLO (hermes §4,§8; `approval/gate.py:61-133`) | none shipped; hook seams only; not a sandbox (prime §4,§8; `README.md:81`) | optional wrapper + ACP permission, off by default; substring deny list (evot §8; `tools/approval.rs:37-51`; `bash.rs:66-80`) | 4 modes/tiers, cached folder grants, restricted folders, 25KB bash policy (omp §8; `tools/approval.ts:56-120,398-446`) | kernel verdict + Policy regex/rules + durable journalled approvals re-asked, plan mode, verifier gate (cosmo: `policy.ex:31-104`; `session.ex:1649-1694,1866-1891`; `verifier.ex:1-11`) |
| **Secret redaction** | ON-by-default import-frozen redaction, wide patterns, failed-turn redaction, egress scrub (hermes §8; `redact.py:16-86`) | none in harness `[INFERENCE]` (prime §8) | request-boundary mask/vault, streaming tail hold, permanent upload scrub (evot §8; `privacy/stream.rs:27-139`) | placeholder obfuscator, branch-scoped vault, streaming O(n log n) redaction (omp §8; `secrets/obfuscator.ts`) | Rust NIF output scrub + secret-key masking; `ToolStream` masks split-line secrets; no request vault (cosmo: `redact.ex:1-40`; `tool_stream.ex:1-21,285-286`) |
| **Memory** | `MEMORY.md`/`USER.md` frozen snapshot, approval writes, provider plugins (hermes §3; `memory_tool.py:1-5`) | continual harness memory/prompt/skill/subagent CRUD with refinement history + digest (prime §3,§9) | builtin memory skill + memory dir; secrets registered with vault; no auto snapshot (evot §3) | multiple backends off/local/hindsight/mnemopi/autolearn; retention tools (omp §3) | bounded stores refuse secrets/injections, ask-approval writes, prompt section capped 8,000 bytes (cosmo: `memory.ex:5-7,24,63-71`; `prompt.ex:76`) |
| **Orchestration / subagents** | `delegate_task` leaf/orchestrator, async pool, kanban durable queue, cron, batch runner (hermes §6) | `rlm.spawn/spawn_many/collect` tree, family A2A+board, durable inbox, factory machines, autonomous gates (prime §6) | subagent registry max 8/25 turns, message bus wakeups, schedule tool (evot §6) | `task` batches/schema `yield`, keep-alive workpool, IRC peers, advisor, goals/todo (omp §6) | delegate depth 2/4 children, superpose, goals judged per turn, scheduler, Swarm workpool LAND, learning review (cosmo: `tools/delegate.ex:1-19`; `goals.ex:4-8`; `workpool.ex:1-35`; `learning.ex:4-15`) |
| **Model / provider layer & cost** | ProviderProfile plugins, fallback chain, aux routing, cache/reasoning tokens, USD cost rows (hermes §7; `providers/base.py:1-10`) | 9 provider APIs, failover, quota park wake, cache pricing, usage-anchored budget (prime §7; `provider_failover.rs:25-50`; `provider_park.rs:1-60`) | 3 protocols SSE, typed error taxonomy, retry/outage probing; tokens only, no pricing (evot §7) | 60+/108 providers, retries/jitter, auth rotation, in-flight limits, cost gate (omp §7) | `Provider` request/reply + digest, Muse 5s poll/30m window, capacity/outage windows, slots=3; input/output tokens only (cosmo: `provider.ex:79-88,122-144`; `provider/muse.ex:34,46-69`; `provider/slots.ex:1-12`; `session.ex:2470-2482`) |
| **Hooks / extensibility** | plugins (hooks, middleware, providers, MCP, catalog), skill manager + curator (hermes §9) | hook seams, MCP/OAuth, Python skills, package manager, refine/rollback (prime §9) | fixed 5-layer Rust hooks + external NDJSON session hook, ACP MCP, skill commands (evot §9) | capability registry, 29+ hooks with field merge, extensions/plugins, MCP manager, layered settings (omp §9) | guard hooks at 3 points, sha256 skill manifest, env-named MCP tools; no plugin/capability layer (cosmo: `hook.ex:1-40`; `hooks.ex:3-4`; skills `skills.ex:11-15`) |
| **Session search** | FTS5 + trigram, 5 inferred search modes over DB, no LLM (hermes §5; `session_search_tool.py:1-10`) | parent/sibling/child transcript reads; no host FTS `[INFERENCE]` (prime §5) | `search_transcript` + paged `session_search` (evot §5) | SQLite FTS5 history + session index (omp §5; `history-storage.ts:386-429`) | plain-text scan across journal files + own-journal `history_search` (cosmo: `tools/session_search.ex:3-9`; `tools/history.ex:1-8`; `journal.ex:20-30`) |

## 3. Per harness — unique patterns worth capturing

Each item is **Mechanism → Why it matters → Evidence anchor → Portability to Cosmo (Elixir/Rust)**.

### 3.1 Hermes Agent (`docs/research/forensics/hermes-agent.md`)

**H1. Persist-before-execute tool rounds.**
Mechanism: the assistant tool-call row is flushed to the session DB before any tool side effect, and a
failed append ends the turn (`hermes §2`; `agent/turn_tool_round.py:63-66,141-167`).
Why: a restart can neither resume a session missing a mutation that happened nor replay a mutation that
never happened.
Portability: Cosmo journals `started` before launch (`session.ex:1560`) but `approval`/`outcome`
ordering is scattered (`session.ex:1867,2789`); make "assistant call row + started durable before
`Tools.run`" a single invariant in the effect handler for `tool.execute` (Elixir only, low risk).

**H2. Path-reservation parallel batch planner.**
Mechanism: classify each call, reserve canonical realpaths, keep reader↔reader parallel, close the run
when a writer overlaps any earlier path, demote singletons, and record trace codes without args/paths
(`hermes §2`; `agent/tool_dispatch_helpers.py:321-461,472-519`).
Why: maximizes concurrency without reordering conflicting filesystem effects.
Portability: host-side pure Elixir planner over `Tools.tool()` class+args before `launch/2` in
`session.ex:2668-2734`; `async_nolink` tasks already exist; ordering constraints map to a barrier queue.

**H3. Cache-stable three-tier prompt with registered scaffold boundaries.**
Mechanism: `stable → context → volatile` joined by blank lines; built once per session and rebuilt only
on compression; builders register exact static prefix byte offsets for cache breakpoints
(`hermes §3`; `agent/system_prompt.py:1-9,850-930`; `prompt_cache_boundary.py:1-58`).
Why: provider prompt-cache hits and cheap drift diagnosis; mid-conversation data rides user/tool rows.
Portability: split `provider/prompt.ex` into static `SYSTEM` prefix and dynamic suffix with an exported
byte boundary and a test asserting byte-identity across differing transcripts; keep the random tag in
the dynamic part or per-message only.

**H4. Effect fence for uncertain side effects.**
Mechanism: when a child stops with an unrecorded mutation, declared readback adapters reconcile; an
unresolved mutation fences only the identical tool + canonical-args digest until readback proves absence
or the owner approves; the durable record stores only a 24-hex digest (`hermes §5`; `subagents/effect_fence.py:1-13,27-38,67-70`;
`tools/calls.py:267-269,444-445`).
Why: restart/abort ambiguities do not become duplicate side effects, and raw args never persist in the
fence.
Portability: Cosmo already journals `outcome` after verification and marks restart-interrupted calls
`unknown` (`session.ex:1783-1787,2789-2798`); add a digest-fence set on `before_tool` guards keyed from
`started` without `outcome` records.

**H5. Durable turn lease plus liveness watchdog ("renewal is not progress").**
Mechanism: one session is load→run→flush under a durable cross-process lease refreshed every 60 s
(TTL 300 s); a separate watchdog hard-interrupts a silent stall because a renewed lease does not prove
progress (`hermes §5`; `turn_facade_lease.py:1-9,29-30,71-104`).
Why: multi-surface shared sessions serialize safely and stuck turns surface.
Portability: Cosmo uses GenServer + `Warden` `:global.trans` (`warden.ex:37-39`) and a kernel deadline;
a journal lease record extends this to multi-node hosts and external tooling.

**H6. LLM approval guardian with a denial circuit breaker.**
Mechanism: smart approvals ask an auxiliary model `APPROVE|DENY|ESCALATE` under an operator policy;
after a small number of consecutive denials the deny text appends a hard-stop line as tool-result text
without mutating history (`hermes §4,§8,§10.6`; `approval/smart.py:8,30-36,172-233`; `approval/gate.py:81-133`).
Why: adaptive approval without cache breaks or interrupt storms; breaker stops approval loops.
Portability: express as a Cosmo `before_tool` guard module (`hook.ex:33-34`) calling the session
provider or a dedicated aux route; count denials in session state.

**H7. Stop gates before ending a text turn.**
Mechanism: final text passes ordered gates (late LSP verdicts, owed completions, verify-on-stop,
pre-verify hook, kanban terminal guard) that may convert the "final" into interim + user-role nudge
while keeping the candidate as budget-exhaustion fallback (`hermes §2`; `turn_stop_gates.py:3-11,99-118,135-200`).
Why: unfinished work is not reported as final, with bounded nudges.
Portability: Cosmo already has a `stop` hook point and `Guards.Verify`/`Guards.PlanOpen`
(`hook.ex:36-37`; `hooks.ex:19-28`); add owed-job and owed-subagent gates and keep fallback text.

### 3.2 Prime Agent (`docs/research/forensics/prime-agent.md`)

**P1. Recursive Language Model kernel — one model tool, persistent Python REPL.**
Mechanism: only `python_repl` is registered; all capability is Python (`bash`, `edit`, `rlm.spawn`,
`mcp.*`, skills); a persistent CPython subprocess speaks typed JSON lines with host-request bridging
(`prime §2,§4,§10.1`; `prompts/layers/core.md:3,46-58`; `kernel/mod.rs:1-5`; `rlm/repl.md:60-62`).
Why: the model composes tools in code, loops/awaits/backgrounds, and kernel state survives turns and
compaction.
Portability: Cosmo's proof kernel stays authoritative; add a confined code-cell tool hosted in
`cosmo_executor` with a host-request vocabulary, exposing existing tool maps as callable functions.

**P2. Byte-audited static prompt prefix and per-model prompt add-ons.**
Mechanism: static layer files + `cached_prefix_len`; tests assert the static prefix is byte-identical
across differing dynamic inputs; TOML glob rules add model-specific prompt files and any rule error
disables all additions with a diagnostic (`prime §3,§10.2,§10.3`; `system_prompt.rs:134-267`; `model_prompts.rs:1-50`).
Why: cache hits are enforceable, and model-family tuning is data, not code forks.
Portability: a `CosmoHost.Agent.Provider.Prompt.Layers` module with `prefix_len/1` and a rules table
loaded beside `Soul`; fail-closed diagnostic on bad rules.

**P3. Usage-anchored request budgeting and multi-arm compaction.**
Mechanism: budget anchors on the last settled assistant usage for the same `(provider, model)` plus
chars/4 estimate of only unsent trailing messages; compaction arms are threshold/overflow/empty-reply/
requested with retention floor and output headroom; split turns get a second summary pass merged with a
recent-state anchor (`prime §3,§10.4,§10.5`; `stream.rs:74-144`; `messages.rs:43-60`; `compaction.rs:169-199`).
Why: avoids both over-compaction and provider 400s, and recovers from silent overflow/empty replies.
Portability: `Provider.transcript_budget/1` already exists (`provider.ex:82-88`); move the budget
calculation into a pure Elixir module keyed by last usage record, and split `Compaction.plan/3` into
named arms while retaining its `through` cursor.

**P4. Steering / follow-up / continuation as awaited policy hooks.**
Mechanism: the loop exposes `get_steering_messages`, `get_follow_up_messages`,
`get_continuation_messages`, `should_stop_before/after_turn`, all raced with abort; post-turn polls
execute in fixed order and "steering drained by this poll owns the turn boundary" (`prime §2,§10.6`;
`agent_loop/run.rs:169-251`; `mod.rs:20-98`).
Why: queued input and continuation are policy seams, not loop hacks; ordering is explicit.
Portability: Cosmo's kernel already drives turn boundaries; host-side continuation sources (jobs,
children, scheduler) can be modelled as explicit hook callbacks on `Hooks` with ordering tests.

**P5. Kernel namespace snapshot with detached-key HMAC and per-variable pruning.**
Mechanism: per-variable dill snapshot with caps; every payload MAC'd HMAC-SHA256 by an installation
owner-only key over (tag, version, session id, bytes); missing/mismatched MAC boots without the
namespace; compaction prunes variables > 16 MiB and reports them (`prime §5,§10.7`; `state_snapshot.rs:1-57`;
`snapshot_mac.rs:1-110`).
Why: persistent code state survives restarts while hostile bundles cannot trigger unpickle execution.
Portability: whenever Cosmo persists serialized code state (e.g. code-cell tool from P1), reuse this
exact pattern; CRC framing in `journal/file.ex` gives integrity, not authenticity.

**P6. Durable inbox with coalesced wake and family-scoped A2A/board.**
Mechanism: machine notices accumulate in per-session `inbox.jsonl`; low volume delivers inline, swarm
bursts switch to pull with one `[inbox …]` wake row; strict filter fields fail closed. Agents message
only parent/siblings/children under token-bucket limits, and a tree board offers seq posts, TTL claims
and bounded votes (`prime §5,§6,§10.8,§10.9`; `inbox.rs:1-140`; `agent_messaging.rs:20-26`; `core.md:84-93`).
Why: chatter never floods the transcript; sibling agents coordinate without a central lock file.
Portability: Cosmo has journal + scheduler (`session.ex:217-232`; scheduler store); add an inbox journal
collection and feed a single coalesced continuation row into `ready(queue)` instead of injecting many.

**P7. Quota park with durable one-shot wake and a poll-spin breaker.**
Mechanism: a rate-limit/quota failure with provider-reported reset parks the session durably and
schedules one wake at reset + grace (bounded, max parks); unknown reset aborts. Separately a pure
detector warns at 4 consecutive small polling cells and ends the turn at 6 without disturbing background
work (`prime §7,§10.10,§10.11`; `provider_park.rs:1-60,95-124`; `busy_wait.rs:1-46`).
Why: outages stop burning retries and resume on their own; idle polling wastes no model calls.
Portability: Cosmo already has capacity/outage windows and `park` holding the turn
(`session.ex:2502-2556,2598-2626`); add a journalled `quota_park` record + scheduler wake, and extend
`Guards.Stall` with polling-detector classes (it currently catches identical calls only).

### 3.3 Evot (`docs/research/forensics/evot.md`)

**E1. Model-aware tool aliases and `{{placeholder}}` resolution.**
Mechanism: tools expose alias patterns per provider family (`Read`, `Edit`, `Bash`); description and
guideline references `{{canonical_name}}` resolve to the model-visible name, unknowns degrade to text
(`evot §4,§10.1`; `types/tool.rs:200-258`; `tools/naming.rs:1-48`).
Why: consistent tool naming across models without forking prompts or tool handlers.
Portability: resolve in Cosmo's `Prompt.catalog_section/1` (`prompt.ex:171-186`) from a per-tool alias
map in the tool spec; no change to `Tools.run`.

**E2. EventSink contract: durable events await, progress is best-effort.**
Mechanism: transcript/lifecycle events await bounded channel capacity and a closed consumer cancels the
run; progress events use non-blocking `try_send` and are dropped when full (`evot §2,§10.2`;
`runner/event_sink.rs:1-46`).
Why: tools never stall on UI, while durable lifecycle cannot silently drop.
Portability: Cosmo already separates journal persist from notifications (`session.ex:1270-1290`);
formalize two delivery classes (durable effect vs telemetry) in `agent.ex` broadcasts.

**E3. Typed input provenance and disposable guard rows.**
Mechanism: every user/runtime block carries provenance (kind/display, delivery mode, mid-run); guard or
runtime notices are marked disposable so compaction never cuts at them and UI can distinguish sources
(`evot §2,§10.3`; `types/input.rs:11-70,136-185`; `context/sanitize.rs`).
Why: steering, background notices and guards remain distinguishable for compaction, replay and UI.
Portability: Cosmo's queued inputs already carry `lane`/`source`/`guard`
(`session.ex:170,1621-1623`); add provenance fields to journal transcript rows and teach
`Compaction.plan` to avoid cutting at guard rows.

**E4. Versioned, lossless prompt queues across engine swaps.**
Mechanism: entries have UUID + optimistic version; update/remove use versions; drained entries carry
`queue_origin`; cancellation before admission requeues at front with original id/version
(`evot §2,§10.4`; `agent/queue.rs:26-249`; `driver.rs:943-951`).
Why: users edit/reorder queued input mid-run and nothing is lost at cancel.
Portability: extend Cosmo's `withdraw` (`agent.ex:190`) into `update/reorder/promote` with a version
field in queue entries; requeue unadmitted items on cancel in `cancel_turn/1` (`session.ex:1998`).

**E5. JSONL append log with control points and rebased CAS.**
Mechanism: sequence-numbered batches under `flock`, expected-seq compare-and-append with up to 8
rebases for ordinary writes, strict rejection for stale compactions; `Compact`/`Marker` entries replace
active context; backward tail read resumes at the last control point (`evot §5,§10.5`;
`storage.rs:67-119,270-314,369-420`; `session.rs:427-550`).
Why: concurrent writers and crash tails are tolerated without rewriting history; resume is O(tail).
Portability: Cosmo's leased journal already forbids concurrent writers and uses seq replacement
(`journal/file.ex:8-28`; `journal.ex:1-16`); the transferable pieces are the fast control-point tail
reader and stale-compaction rejection (`through` already provides it).

**E6. Four-stage compaction controller with overflow/refusal recovery and deterministic fallback.**
Mechanism: triggers (overflow, safety refusal, silent overflow, length-stop, threshold) → planner →
LLM summarizer with deterministic fallback and whole-tool-turn fallback → executor with mechanical
micro-reclaim of old tool results and threshold suppression (`evot §3,§10.6`; `trigger.rs:24-118`;
`controller.rs:137-314,415-555`).
Why: recovers from real provider overflow/refusal in one turn rather than failing or over-summarising.
Portability: add to `compaction.ex` as pure arm selection plus a `prune/1` pass; provider failure
reasons (`provider.ex:27-34`) map naturally to trigger arms.

**E7. Provider-usage anchor with plausibility guard and streaming mask/unmask tail hold.**
Mechanism: context size = latest matching-model assistant usage anchor + local trailing delta, rejecting
stale/cross-model/aborted/implausible anchors; privacy masker swaps secrets for vaulted placeholders at
the LLM boundary and the stream restorer holds a possible split-placeholder tail then restores
(`evot §3,§8,§10.7,§10.8`; `context/window.rs:17-40,124-232`; `privacy/stream.rs:27-139`).
Why: accurate budgeting without a tokenizer, and secrets never leave the host even under chunked
streaming.
Portability: anchor logic is a pure Elixir module over journal `usage` records (which must gain
cache/reasoning fields); placeholder restoration mirrors `ToolStream`'s hold logic
(`tool_stream.ex:285-286`) but on the request/response boundary.

### 3.4 Omp / Continuum (`docs/research/forensics/omp.md`)

**O1. Phase-driven `drive` loop and loop-free `unfold`.**
Mechanism: one handler per phase (`turn`, `tools`, `followUp`), each returning `{next}` or `{land}`;
`drive` unfolds until land with an `observe` hook; a recursive `unfold` with 8 steps/frame and a CI
no-loop gate (`omp §2,§10.1,§10.2`; `packages/continuum/src/drive.ts:1-38`; `docs/continuum.md:5-93`).
Why: loop control is explicit, observable, replayable state rather than a call stack.
Portability: Cosmo's kernel is already a phase machine over effects; a small `drive`/`observe` facade
over its frames would make host-side transitions inspectable and testable.

**O2. Effect-ordered concurrent tool dispatch.**
Mechanism: all calls launch at once; tools may await `earlierSettled(matches)` for earlier calls; result
messages are emitted in assistant call order even while `tool_execution_end` fires on completion;
interruptible waits have a separate abort signal from side-effecting foreground tools (`omp §2,§10.3`;
`agent-loop.ts:141-155,3871-3893,3793-3815,3960-3990`).
Why: maximum safe parallelism without history reordering, and steering does not kill long writes.
Portability: in Cosmo, add an ordering barrier per call in `session.ex:start_call/3` and buffer
`journal_outcome` emission until earlier call ids settle; `Tools.tool().interruptible` already exists
(`tools.ex:31`), so signal classes are a small extension of `tool.interrupt`.

**O3. Intent field (`i`) injected into every tool schema.**
Mechanism: schema normalization injects a concise intent field (required/optional/omit per tool),
extracts and strips it before execution, and records it on messages/spans/approvals
(`omp §4,§10.4`; `agent-loop.ts:1130-1310`; `system-prompt.md:124`).
Why: uniform, cheap intent traces for audit, approval text and telemetry without per-tool fields.
Portability: inject `i` in `Prompt.catalog_section/1` and strip in `session.ex` before `Tools.run`;
store it in `started`/`outcome` journal rows.

**O4. Compaction as a strategy pipeline including bitmap history.**
Mechanism: methods registered in `compaction.methodOrder` — LLM handoff, native provider compaction,
`shake` relevance-ordered reduction, `prune`, and `snapcompact` rendering discarded history into dense
PNG frames with provider-specific shapes stored in `preserveData`; six triggers include mid-turn and
idle (`omp §3,§10.5`; `context-settings.ts:160`; `shake.ts:1-42`; `snapcompact.ts:1-58,100-131,310`).
Why: can choose zero-LLM reduction or vision-token compression when summaries are too costly or lossy.
Portability: add a pure `shake`/`prune` strategy to `compaction.ex` first (no native code); bitmap
frames need a Rust rasterizer and provider shape metadata, so it is a P2 option.

**O5. Cache warmer with ski-rental economics.**
Mechanism: refresh at 90% of provider cache lifetime with a 10 s floor; while streaming, rent cache
value only while cumulative refresh cost stays below the cheapest buy-out (rewrite prefix or compact);
honors provider `cache_touch` (`omp §3,§10.6`; `cache-warmer.ts:1-37,192-205,683-789`).
Why: maximizes cache-hit value under cost uncertainty instead of fixed TTL pings.
Portability: only meaningful once Cosmo gains a cache-aware provider path; the decision rule is
language-neutral and belongs with provider metadata.

**O6. Structured subagent `yield` and keep-alive workpool scheduler.**
Mechanism: subagents terminate through schema-validated `yield` (terminal stops before the next model
call); workpools batch items into strict per-batch output schemas, keep agents alive across turns,
dispatch to least-loaded idle agents within a concurrency bound, and validate each item
(`omp §6,§10.7`; `tools/yield.ts:1-120`; `task/workpool.ts:114-230,300-450`).
Why: typed results, bounded parallelism, reused child context, no prose parsing by parents.
Portability: Cosmo has `delegate.ex` (depth 2, 4 children) and `superpose.ex`; add a schema parameter
to delegate and a host-managed child slot pool so child sessions are reused per item batch.

**O7. Internal-URL resource router and capability/plugin registry.**
Mechanism: read/grep resolve `pr://`, `issue://`, `agent://`, `skill://`, etc. through one router; a
capability registry loads each artifact class across providers with provenance and layered settings
(`omp §9,§10.10,§10.12`; `internal-urls/`; `capability/index.ts:1-100`).
Why: one tool contract for many resources; consistent discovery/override/precedence and inspectable
source attribution.
Portability: centralize Cosmo's manifest skills, memory, and connections behind one Elixir registry
with provenance; scheme router fits the existing `skills.ex` manifest ids.

## 4. Where Cosmo already leads or differs

Balanced accounting, so the gap list is not a one-sided feature tally.

1. **Proved turn kernel vs in-process loops.** Cosmo opens a separate OS-process core per turn and
   exchanges framed JSON; a lost core is bounded and resumed (`core.ex:1-12`; `session.ex:1370-1400`).
   Hermes/Evot/Omp run policy and effects in one process; Prime's loop is a Rust crate in-process.
   Cosmo's kernel fault boundary is stronger; the others iterate faster because loop, prompt and tools
   share one language/runtime.
2. **Verification of calls and outcomes.** Cosmo verifies tool descriptors and call arguments before
   execution and results after, records verdicts in outcomes, refuses truncated args for non-reads and
   fails closed if the verifier is unavailable (`verifier.ex:1-11,36-66`; `session.ex:2681-2694,2736-2789`;
   `tools.ex:119-131`). None of the four verifies calls against a descriptor (Evot/Prime schema-check
   args; Hermes/Omp validate schemas and approvals).
3. **Journal durability and corruption policy.** Cosmo uses CRC-32 frames, an exclusive writer lease,
   seq-ID idempotent replacement, torn-frame preservation to a bounded `.torn` file, and explicit
   operator repair (`journal/file.ex:8-60,164-225`; `journal.ex:1-16`). Prime silently drops malformed
   lines on ordinary load (`prime §12`); Evot has no CRC and no process-level lease beyond per-append
   flock (`evot §5,§11.10`); Hermes relies on SQLite WAL plus rescue paths; Omp has rich trees but no
   CRC framing.
4. **Confinement and workspace discipline.** Cosmo's file tools go through verified NIFs with
   `..`/symlink/`.git` rejection, compare-and-swap against read hashes, and line-shown-only edits;
   shell exists only inside `bwrap` (no network, workspace-only writes, cleared env, limits) or a
   configured guest (`session.ex:2736-2758`; `tools/shell.ex:24-35`; `jobs.ex:1-28`; `hermes §12`).
   Prime explicitly disclaims a sandbox (`prime §8`); Evot's default path is open `PathGuard` plus raw
   `bash -c` (`evot §8,§11.1`); Hermes and Omp rely on approval tiers, worktrees and (Hermes) optional
   container backends.
5. **Durable approval semantics.** Cosmo journals an approval before the operator sees it and re-asks
   the same call id after a restart; rejection is recorded and denied deterministically
   (`session.ex:1649-1694,1866-1891`). Evot's approval is an optional memory-only wrapper not reaching
   subagents (`evot §8`); Prime has none (`prime §8`); Hermes/Omp persist allowlists but approval queues
   are process-level.
6. **Supervision and give-up persistence.** Cosmo runs sessions under a `rest_for_one` tree with
   `Reviver` backoff and `Warden` journalled give-up (`supervisor.ex:16-78`; `reviver.ex:1-25`;
   `warden.ex:1-35`), plus between-turn workers behind `TreeKeeper`. Prime has per-session worker OS
   processes with backoff and descriptor adoption (`prime §5`); Hermes/Evot/Omp have no session
   supervisor (Evot explicitly notes process death ends the session, `evot §11.9`).
7. **Goals, learning and between-turn services as first-class citizens.** Cosmo's `Goals` judges every
   completed turn with no-tool verdicts `done/blocked/needs_user/continue/wait`, default 20/max 100
   turns, pauses after three unreadable verdicts (`goals.ex:4-8,25-37`); `Learning` records every
   primary turn as an episode and opens a review every 10 turns (`learning.ex:4-15,31`);
   `Curator` proposes forge retire gates weekly (`curator.ex:1-15`). Prime has comparable goals,
   refinement and autonomous gates (`prime §6,§9`); Hermes/Evot/Omp expose schedule/goal tools without
   an always-on learning continuum.
8. **Prompt-injection delimiting and byte ceiling.** Cosmo renders a bounded 65,536-byte prompt and
   prefixes every transcript message with a per-request random tag that tool output cannot forge
   (`provider/prompt.ex:7-30,87-110`), and memory refuses instruction-like text (`memory.ex:24,63-71`).
   Prime/Evot/Omp rely on provider roles and conventions; Hermes injects a static system prompt with
   snapshot tests but no per-request unforgeable tag.
9. **Idempotent provider dispatch and slot fairness.** Cosmo's provider contract carries a dispatch
   digest and resumable dispatch id, and a global `Provider.Slots` queues per provider with fairness to
   holders (`provider.ex:1-38,122-144`; `provider/slots.ex:1-12,60-127`); Evot and Omp have concurrency
   limits but no dispatch-id idempotency; Hermes/Prime rely on queue/recovery around requests.
10. **Where Cosmo genuinely differs rather than trails.** Cosmo may not want a direct multi-provider
    client: the provider relationship is intentionally "Provider-in-Reverse" (Muse owns the session
    surface; `docs/architecture.md:71-79`). The gap is therefore two-track: (a) add provider-grade
    *request/response semantics* independent of transport (budgeting, prompt structure, failure
    classes, usage accounting) inside Cosmo; and (b) optionally add a native streaming adapter behind
    the same `Provider` behaviour for non-Muse deployments.

## 5. Ranked gap list (P0 / P1 / P2)

Ranking weighs direct impact on agent quality/robustness for Cosmo's stated role, distance from an
existing seam, and compatibility with Cosmo's invariants (kernel authority, journal durability,
verification, confinement). Effort is rough relative size in `cosmo_host` (S < 1 day, M ~ days,
L > week) `[INFERENCE]`; risk is against existing invariants.

### P0 — Traditional agent logic whose absence degrades every serious session

**P0-1. Usage-anchored context budget and multi-arm compaction.**
- *Gap:* Compaction triggers only on fixed rendered-byte threshold at turn end; no token anchoring on
  provider usage, no overflow/empty-reply/safety-refusal recovery, no retained-tail policy, no
  deterministic fallback when summarisation fails, no split-turn pass.
- *Evidence:* `compaction.ex:4-37,90-130`; `session.ex:2318-2396,2362-2371`; contrast `prime §3`,
  `evot §3`, `omp §3`, `hermes §3`.
- *Sketch:* Keep `Compaction.plan/record` and the `through` cursor. Add a pure `Budget` module that
  computes effective limit from `Provider.transcript_budget/1`, a `:context_window` capability, or the
  last journalled `usage` record anchored per model, and trigger arms: `:threshold`,
  `:overflow` (provider failure), `:empty_reply`, `:refusal`, `:requested` (operator /compact).
  On overflow, retry the turn after compaction without resending the failed request; fall back to a
  deterministic truncated digest when the summary request fails or times out (current code simply
  drops the summary, `session.ex:521-522,2373`); add a retained-tail and guard-row cut rule
  (`session.ex:58`, E3 provenance).
- *Targets:* `cosmo_host/lib/cosmo_host/agent/compaction.ex`,
  `cosmo_host/lib/cosmo_host/agent/session.ex`,
  `cosmo_host/lib/cosmo_host/agent/provider.ex`,
  new `cosmo_host/lib/cosmo_host/agent/compaction/arms.ex` (or similar small module).
- *Risk/effort:* M-; risk medium: must not break the `through` cursor or replay; pure planning logic
  is testable in isolation.

**P0-2. Tool-output shaping: head/tail truncation, spillover to files, prune-before-summarise.**
- *Gap:* `Frame.cap_result/1` cuts at 65,536 bytes with a plain marker (`frame.ex:14-30`); there is no
  head/tail split, no spilled full-output file with preview path, no per-turn result budget, and no
  mechanical pruning of old tool results before an LLM summary.
- *Evidence:* `frame.ex:1-30`; `session.ex:2736-2760`; contrast `hermes §3` (`tools/results.py:12-26`),
  `evot §4` (`spill/types.rs:3-11`), `prime §4` (`bash.py:37-38,290-292`), `omp §4`
  (`MAX_PERSIST_CHARS=500_000`).
- *Sketch:* Add `CosmoHost.Agent.ToolResult` with 40/60 head/tail truncation and a spillover store
  (workspace-external, per-session, mode 0600, path escaping); when output exceeds cap, write the full
  text and return preview + a safe handle/path; track a per-turn aggregate budget; add a
  `Compaction.prune/1` pass that replaces old tool-result bodies with stubs before summarising (no
  model call), mirroring Hermes/Evot.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/frame.ex`,
  `cosmo_host/lib/cosmo_host/agent/session.ex`,
  new `cosmo_host/lib/cosmo_host/agent/tool_result.ex`,
  `cosmo_host/lib/cosmo_host/agent/compaction.ex`.
- *Risk/effort:* M; low-medium risk. Spill paths must remain outside model write reach and respect
  redaction (`session.ex:2742-2748` currently redacts before capping).

**P0-3. Provider failure taxonomy, bounded retry/backoff, durable quota/outage park, and real usage
accounting.**
- *Gap:* Provider reasons are coarse (`:capacity`, `:timeout`, `:unavailable`, `:submit_failed`), the
  session holds with fixed ceilings and no jitter/Retry-After; no quota park with scheduled wake;
  usage records only input/output tokens, no cache read/write, reasoning, or cost; no per-model usage
  rows; no failure classification for permanent vs transient.
- *Evidence:* `provider.ex:1-38,79-88,122-144,155-190`; `provider/muse.ex:34,46-69,239`;
  `session.ex:64-68,2470-2482`; contrast `prime §7` (`provider_retry.rs`, `provider_park.rs`,
  `cache_pricing.rs`), `evot §7`, `hermes §7`, `omp §7`.
- *Sketch:* Extend `Provider` reason taxonomy with classified failures (`:rate_limit` with
  `retry_after_ms`, `:quota` with `reset_at`, `:auth`, `:invalid_request`, `:overloaded`,
  `:context_overflow`, `:stream_drop`); implement a shared retry policy (bounded attempts, exponential
  backoff + jitter, honour Retry-After, no retry on permanent classes) used by `session.ex`'s
  `model_failed/2`; journal a `quota_park` record and schedule one wake via `Scheduler`; extend usage
  maps with `cache_read`, `cache_write`, `reasoning`, `cost_usd` (where provider supplies them) and
  aggregate per model/turn in status.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/provider.ex`,
  `cosmo_host/lib/cosmo_host/agent/provider/muse.ex`,
  `cosmo_host/lib/cosmo_host/agent/session.ex`,
  `cosmo_host/lib/cosmo_host/agent/scheduler.ex`.
- *Risk/effort:* M; medium risk: must preserve idempotent digest/resume and capacity windows; park
  records must be idempotent under restart.

**P0-4. Cache-stable prompt architecture plus model-aware tool naming and per-model prompt layers.**
- *Gap:* One flat prompt per request; no static/dynamic boundary, no provider cache breakpoints, no
  stable memory/skills ordering across requests, no model aliases/placeholder resolution, no per-model
  prompt add-ons.
- *Evidence:* `provider/prompt.ex:7-30,58-110,151-186`; contrast `prime §3,§10.2,§10.3`, `hermes §3`,
  `evot §3,§10.1`, `omp §3`.
- *Sketch:* Restructure `Prompt.render/1` to expose a structured `sections/1` with a pinned byte
  boundary between a static prefix (`SOUL`, mode, stable tool catalog skeleton) and dynamic blocks
  (memory snapshot, transcript, nudge); add a `prefix_len/1` and tests asserting prefix byte-identity
  across differing transcripts; pass the boundary/cache metadata in the request map (Muse adapter can
  ignore it); add per-tool `aliases` and `{{name}}` resolution in catalog rendering; add an optional
  per-model rule table (TOML/YAML under priv or config) that fails closed with a diagnostic.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/provider/prompt.ex`,
  `cosmo_host/lib/cosmo_host/agent/provider.ex`,
  `cosmo_host/lib/cosmo_host/agent/tools.ex`,
  new prompt layer/model-rule modules.
- *Risk/effort:* S-M; low risk. Keep the random per-request tag in the dynamic section so injection
  protection is not weakened.

**P0-5. Turn steering, versioned lossless queues, and durable coalesced inbox notices.**
- *Gap:* Queue entries carry id/lane/source but no version/edit operations beyond `withdraw`; unadmitted
  inputs on cancel are left in the queue without front-requeue semantics; follow-up/continuation are
  held until turn end; background job/scheduler/child notices are injected individually; no durable
  inbox with pull-mode threshold.
- *Evidence:* `session.ex:58,153-190,1311-1330,1388-1397,1565-1574,1998-2040`; `agent.ex:78-92,190`;
  `jobs.ex:1-28`; contrast `evot §2,§10.4`, `prime §5,§10.8`, `hermes §5`, `omp §5`.
- *Sketch:* Add `version` to queue entries and `update/reorder/promote/withdraw` host calls; on
  cancellation requeue unadmitted entries at the front preserving ids/versions; define admission rules
  explicitly (steering immediately, follow-up at turn end, continuation only when ready set empty);
  add an `inbox` journal collection where job/subagent/scheduler notices accumulate, with inline
  delivery below a threshold and one coalesced continuation row above it; keep RAII ack semantics so a
  notice is removed only after the input row is durable.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/session.ex`,
  `cosmo_host/lib/cosmo_host/agent.ex`,
  `cosmo_host/lib/cosmo_host/agent/jobs.ex`,
  new inbox module + journal records.
- *Risk/effort:* M; medium risk: queue state is on the critical persistence path; needs restart tests
  for requeue and inbox replay.

**P0-6. Effect/path-aware parallel tool scheduling with call-order results.**
- *Gap:* All calls launch simultaneously as independent tasks (`session.ex:1336-1337,2701-2734`);
  there is no planner for conflicting paths/writes, no dependency ordering (`earlierSettled`-style),
  and outcomes are journalled/emitted in completion order (`session.ex:527-549,2736-2798`).
- *Evidence:* as above; contrast `hermes §2,§10.2`, `omp §2,§10.3`, `evot §2`, `prime §2`.
- *Sketch:* Build a pure planner producing ordered segments `[{:parallel, calls} | {:sequential, [call]}]`
  from each tool's class/decision and canonicalized path args (write/execute close the run; reader
  overlaps stay parallel); keep the kernel's launch list but gate task starts behind segment barriers;
  buffer `journal_outcome`/`tool.result` emission until earlier call ids in the batch have outcomes so
  the journal/transcript is deterministic; expose per-call effect metadata (`read/write/execute/external`
  is already the tool `class`).
- *Targets:* `cosmo_host/lib/cosmo_host/agent/session.ex`,
  `cosmo_host/lib/cosmo_host/agent/tools.ex`,
  new planner module.
- *Risk/effort:* M; medium risk. The kernel still owns call admission; host ordering must not deadlock
  `tool.interrupt` or cancellation. Keep the single-call path unchanged.

**P0-7. Safety engine depth: command analysis, denial breaker, request-side secret vault, effect fence.**
- *Gap:* Builtin shell policy is a small regex set for root deletes/device writes/fork bombs; operator
  rules match by tool name and command regex; no smart approval model, no consecutive-denial breaker,
  no argument-aware shell parser/allowlist; redaction happens on output only (no request-side
  placeholders/restore); unknown-outcome calls are recorded but not fenced against identical replays.
- *Evidence:* `policy.ex:7-15,31-104`; `redact.ex:1-40`; `tool_stream.ex:1-21,285-286`;
  `session.ex:1783-1787`; contrast `hermes §4,§8,§10.6`, `omp §8`, `evot §8,§10.8`.
- *Sketch:* (a) add a shell-clause parser policy module for `shell`/`job_start` args with rule ordering
  and hardline floors that `ask` cannot lift, while keeping operator rules authoritative; (b) add a
  denial counter in session turn state that turns repeated denials into a hard-stop text, optionally
  calling an LLM guardian guard via a tool-less producer; (c) add a request-boundary secret
  placeholder vault/restorer around provider prompts/replies, reusing `ToolStream`'s hold logic;
  (d) fence identical `(name, args)` replays when a prior call ended `unknown` with no readback
  evidence, storing only a digest in the journal.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/policy.ex`, new policy parser module,
  `cosmo_host/lib/cosmo_host/agent/guards/`, `cosmo_host/lib/cosmo_host/agent/session.ex`,
  `cosmo_host/lib/cosmo_host/agent/tool_stream.ex` / new vault module.
- *Risk/effort:* L; medium-high risk for the vault (must not expose secrets to model-facing output);
  command parser and breaker are M and low risk individually.

### P1 — Significant capability gaps with narrower blast radius or larger integration cost

**P1-1. Structured subagent returns, keep-alive workpools, family messaging/board, durable child
registry.**
- *Gap:* `delegate` returns a child's final reply (depth 2, four children) without a schema or
  terminal tool; children are not reused across items; no agent-to-agent messaging or shared claim
  board; child durability/notification wiring is basic compared to background subagent registries.
- *Evidence:* `tools/delegate.ex:1-19,33-60`; `tools/superpose.ex:66-146`; `workpool.ex:1-35`; contrast
  `omp §6,§10.7`, `prime §6,§10.9`, `evot §6`, `hermes §6`.
- *Sketch:* add optional JSON-schema `result` on `delegate` and a `yield`-like terminal tool honoured
  by the kernel `ends_turn`; keep a pool of idle child sessions keyed by role/options for reuse across
  items; add a journal-backed family message/board collection with parent/sibling scoping, TTL claims
  and rate limits.
- *Targets:* `tools/delegate.ex`, `agent.ex`, `session.ex` (child session options), new messaging/board
  module over `journal.ex`.
- *Risk/effort:* L for keep-alive pool; M for schema return and messaging.

**P1-2. Branched session model, windowed reads, blobs, checkpoints/rewind, and FTS session search.**
- *Gap:* Flat journal stream with seq replacement; plain-text search; no branch/fork identifiers,
  no rewind/checkpoint tool, no blob store for large media/payloads, no full-text index.
- *Evidence:* `journal.ex:1-30`; `journal/file.ex:78-87`; `tools/session_search.ex:3-9`;
  `tools/history.ex:1-8`; contrast `omp §5,§10.13`, `prime §5`, `evot §5`, `hermes §5`.
- *Sketch:* add `parent_id`/`leaf_id` (or branch tag) to journal records with a branch-aware
  `Compaction.messages/1` and transcript view; add a `rewind` tool that sets a journal marker rather
  than deleting records (durability preserved); add a SQLite FTS5 index rebuilt from journal search
  kinds; externalize oversized outputs/images to content-addressed files with digests.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/journal.ex`, `journal/file.ex`,
  `cosmo_host/lib/cosmo_host/agent/compaction.ex`, `tools/history.ex`, new index/blob modules.
- *Risk/effort:* L; high risk if replay semantics are disturbed; branch tags must never let the
  kernel see an unintended branch.

**P1-3. Richer hooks, result transforms, capability registry with provenance, and MCP/ACP surfaces.**
- *Gap:* Only three guard points; no `after_tool` result rewrite, no lifecycle/turn event bus for
  external subscribers, no capability/plugin registry or provenance, MCP limited to env-named servers,
  no ACP surface.
- *Evidence:* `hook.ex:1-40`; `hooks.ex:3-4,19-28`; `skills.ex:11-15`; contrast `hermes §9`, `omp §9`,
  `prime §9`, `evot §9`.
- *Sketch:* add `after_tool` and lifecycle hooks (`before_turn`, `after_turn`, `on_session_start`)
  with field-wise result merge and observer fail-open semantics on a separate observer list; add a
  capability registry module that resolves skills/memory/prompts across bundled, workspace, and user
  roots with provenance; add configured MCP server registry with per-server enable/tools allowlist
  (extending current `COSMO_MCP_SERVERS`).
- *Targets:* `hook.ex`, `hooks.ex`, `skills.ex`, new capability module, MCP tool module.
- *Risk/effort:* M; low-medium risk. Keep policy guards deny-wins; observers must not be able to
  weaken them.

**P1-4. Autonomous quality-gate continuation driver and schedule richness.**
- *Gap:* `Goals` judges per turn with a no-tool verdict and `Scheduler` stores keyed records, but
  there is no bounded autonomous driver that runs shell gates with worktree-state suppression and
  token/time budgets; schedule lacks cron-expression/timezone/catch-up/at-most-once bookkeeping
  described for Hermes/Evot/Prime.
- *Evidence:* `goals.ex:4-8,25-37`; `learning.ex:4-15`; `scheduler.ex:1-23`; contrast `prime §6`
  (`autonomous/gates.rs:1-120`), `hermes §6` (`cron/AGENTS.md:20-50`), `evot §6` (`schedule.rs:55-108`),
  `omp §6` (goals/todo).
- *Sketch:* a bounded continuation loop that runs configured gates in the workspace jail after a
  settled turn, suppresses re-runs when the workspace hash is unchanged, stops on pass or budget, and
  never reports limit success; extend scheduler with cron parsing/timezone and durable next-run
  stamps that prevent duplicate fire.
- *Targets:* `cosmo_host/lib/cosmo_host/agent/goals.ex`, `scheduler.ex`, new gate runner.
- *Risk/effort:* M; medium risk: gate execution must go through `Jobs` jail, not raw shell.

**P1-5. Native streaming/multi-provider adapter behind the `Provider` behaviour (optional track).**
- *Gap:* No token/tool-call streaming, no prompt cache metadata, no multi-provider profiles/catalog,
  no fallback chain or credential rotation; Cosmo is request/reply through Muse polling. This is an
  architectural choice (`docs/architecture.md:71-79`), not an accident.
- *Evidence:* `provider.ex:1-38,79-115`; `provider/muse.ex:1-24,34,160-200`; `provider/prompt.ex:119-135`;
  contrast `evot §7`, `prime §7`, `omp §7`, `hermes §7`.
- *Sketch:* keep Muse as default; add an optional native provider module implementing `request/3`
  with streaming callbacks into session events, cache breakpoints from P0-4 metadata, structured tool
  calls, and a model catalog/capability profile; route via `Provider.resolve/1`.
- *Targets:* new `provider/native.ex` (and wire adapters), `provider.ex`, `session.ex` streaming
  event handling.
- *Risk/effort:* L; high effort, contained risk if behind the behaviour. Sequence only after P0-1..4
  make Cosmo's request semantics worth streaming.

**P1-6. Speculative launch, intent telemetry, and prompt source tracking.**
- *Gap:* No speculative tool/subagent start from partial streams (Cosmo has no streams yet, but the
  adopt/discard coordinator pattern applies to expensive tool prep/child launch), no uniform intent
  field, no tracking of which files/skills contributed prompt sections.
- *Evidence:* `provider/prompt.ex:151-186`; `tools/builtin.ex` (39 host tools, no intent field);
  contrast `omp §2,§4,§10.4`, `evot §2` (`SpeculativeOperationCoordinator`), `hermes §3` (sources).
- *Sketch:* inject/extract an `i` intent field at catalog render/run boundaries and journal it on
  `started`; add prompt-source ranges to `Prompt.sections/1` returned in request metadata for
  diagnostics; add a background child-launch reservation only if delegate latency is measured high.
- *Targets:* `provider/prompt.ex`, `session.ex`, `tools/delegate.ex`.
- *Risk/effort:* S-M; low risk.

**P1-7. Memory snapshot and provider boundary discipline.**
- *Gap:* Memory is read fresh into every prompt render (`prompt.ex:76,161-168`), so mid-session memory
  writes can change prompt bytes and undermine any future cache prefix; there is no frozen session
  snapshot, and no pluggable memory backend.
- *Evidence:* `memory.ex:1-7,55-71`; `provider/prompt.ex:76,161-168`; contrast `hermes §3`
  (`MEMORY.md` frozen at session start), `prime §3` (harness digest with fingerprint), `omp §3`.
- *Sketch:* freeze a memory snapshot at session start (journalled digest) for prompt rendering, while
  memory tool writes still hit the store and appear next session; keep the refusal filters; expose the
  snapshot in prompt diagnostics.
- *Targets:* `memory.ex`, `provider/prompt.ex`, `session.ex`.
- *Risk/effort:* S; low risk.

### P2 — Valuable but later / situational

**P2-1. Deterministic `shake`/`prune` compaction strategy (no LLM) and optional bitmap frames.**
- *Gap:* Compaction is LLM-only; no zero-cost reduction for long tool-heavy histories; no bitmap
  strategy.
- *Evidence:* `compaction.ex:1-130`; contrast `omp §3,§10.5`.
- *Sketch:* implement relevance-ordered elision/pair-collapse as a pure function before falling back
  to summary; defer snapcompact (needs Rust rasterizer + provider shape table + blob store).
- *Targets:* `compaction.ex`, new pure strategy module.
- *Risk/effort:* S for shake; L for snapcompact.

**P2-2. Authenticated persisted state (HMAC) for any serialized code state.**
- *Gap:* CRC framing detects corruption, not tampering; if Cosmo later persists executable state
  (code-cell snapshots), unpickling/restoring is untrusted execution.
- *Evidence:* `journal/file.ex:8-28`; contrast `prime §8,§10.7` (`snapshot_mac.rs`).
- *Sketch:* when code state is added, adopt Prime's detached-key HMAC over (tag, version, session id,
  bytes) with fail-closed boot and owner-only key file.
- *Targets:* new state store module; `journal/file.ex` only if payload-level auth is wanted.
- *Risk/effort:* S once code state exists; low risk.

**P2-3. ACP / editor surface and remote review pairing.**
- *Gap:* Cosmo serves HTTP/LiveView and connector tools; no ACP stdio server/client, no phone review
  or device pairing.
- *Evidence:* `docs/architecture.md:5-16`; `docs/tools-and-skills.md:62-69` per `evot §12`;
  contrast `evot §9` (ACP + remote pairing), `prime §9` (ACP/A2A).
- *Sketch:* optional ACP server mapping session submit/cancel/approval to JSON-RPC; not required for
  agent-loop quality.
- *Targets:* new surface module + router.
- *Risk/effort:* L; low priority.

**P2-4. Declarative typed workflow (factory) layer.**
- *Gap:* Superpose/delegate/continuum phases exist, but no typed port/emit workflow artefact validated
  at load.
- *Evidence:* `tools/superpose.ex:66-146`; `workpool.ex:1-35`; contrast `prime §10.13` (`pa-factory`).
- *Sketch:* compile declarative workflow files into `superpose`/delegate graphs with typed emits;
  leverage continuum node gates.
- *Targets:* new workflow module over `superpose.ex`/continuum.
- *Risk/effort:* L; medium.

**P2-5. Benchmark/metaharness and model capability catalog.**
- *Gap:* No standardized eval harness for prompt/tool variants or live-model probes; no model catalog
  with context window/cache TTL/cost metadata.
- *Evidence:* contrast `omp §10.14`, `hermes §9` (evals), `evot §7` (catalog), `prime §7`
  (`pa-models`).
- *Sketch:* add model capability map (context window, max output, cache TTL, cost) used by P0-1/P0-4;
  add small deterministic eval runner for agent tool/prompt changes.
- *Targets:* config/capability module; test harness.
- *Risk/effort:* M; low risk.

## 6. Recommended next milestone phases

Names and one-line goals only; phased so each unlock feeds the next without violating kernel/journal
authority.

1. **Phase 1 — Context Economics.** Usage-anchored budgets, token-aware thresholds, prune-before-
   summarise, head/tail + spillover tool results, overflow/empty-reply compaction arms and a
   deterministic fallback (P0-1, P0-2, P2-1).
2. **Phase 2 — Cache-Stable Prompt & Model Surface.** Static/dynamic prompt boundary with audited
   prefix, frozen memory snapshot, model-aware tool aliases/placeholders, per-model prompt rules, and
   requested-compaction trigger (P0-4, P1-6 partial, P1-7).
3. **Phase 3 — Provider Resilience & Accounting.** Failure taxonomy, bounded retry/backoff with
   Retry-After, durable quota/outage park with scheduled wake, cache/reasoning/cost usage accounting
   and per-model rows (P0-3).
4. **Phase 4 — Turn Semantics & Inbox.** Versioned steering/follow-up queues with lossless requeue,
   explicit admission rules, durable coalesced inbox for jobs/children/scheduler, and additional
   stop gates (P0-5, Hermes H7).
5. **Phase 5 — Ordered Tool Dispatch & Effect Fence.** Path/effect-aware batch planner with
   call-order result journalling, intent field capture, and digest fencing for unknown outcomes
   (P0-6, Hermes H4, Omp O3).
6. **Phase 6 — Safety Engine v2.** Shell clause parser policy with hardline floors, denial breaker,
   optional LLM guardian, request-side secret placeholder vault with streaming restore (P0-7).
7. **Phase 7 — Structured Subagent Coordination.** Schema-validated delegate returns, keep-alive
   child pool/typed workpool, family messaging and TTL-claim board, autonomous gate continuations
   (P1-1, P1-4).
8. **Phase 8 — Session Model & Extensibility.** Branch/fork tags with rewind markers, windowed reads,
   FTS5 session index, blob externalisation, `after_tool`/lifecycle hooks, capability registry with
   provenance, and configured MCP registry (P1-2, P1-3). *(Native streaming provider adapter, P1-5,
   follows as an optional track behind the `Provider` behaviour once Phases 1–4 land.)*

## 7. Evidence map (report sections → primary anchors)

- **Hermes** (`docs/research/forensics/hermes-agent.md`): §2 (`conversation_loop.py:1748`, `tool_dispatch_helpers.py:390-461`); §3 (`system_prompt.py:850-930`, `prepared_compaction.py:1-51`); §4 (`tools/calls.py:515-656`, `approval/gate.py:61-133`); §5 (`_schema_ddl.py:331-512`, `turn_facade_lease.py:29-104`); §7 (`fallback_config.py:20-76`); §10 patterns.
- **Prime** (`docs/research/forensics/prime-agent.md`): §2 (`agent_loop/run.rs:21-262`, `tools.rs:42-245`); §3 (`system_prompt.rs:134-267`, `compaction.rs:12-18,169-199`); §5 (`session/manager/repair.rs:10-145`, `snapshot_mac.rs:1-110`); §6 (`core.md:46-93`, `autonomous/driver.rs:15-170`); §7 (`provider_retry.rs`, `provider_failover.rs`, `provider_park.rs`); §10 patterns.
- **Evot** (`docs/research/forensics/evot.md`): §2 (`driver.rs:194-929`, `agent/queue.rs:26-249`); §3 (`compaction/controller.rs:137-314`, `window.rs:17-40`); §5 (`storage.rs:67-119,270-314`); §7 (`provider/error.rs:5-148`, `retry.rs:31-73`); §8 (`privacy/stream.rs:27-139`); §10 patterns.
- **Omp** (`docs/research/forensics/omp.md`): §2 (`agent-loop.ts:1745-1765,3871-3893`); §3 (`system-prompt.ts:1260-1282`, `snapcompact.ts:1-58`); §5 (`session-entries.ts:596-616`, `session-manager.ts:1479-1620`); §6 (`workpool.ts:114-450`); §7 (`stream.ts:555-794`); §8 (`approval.ts`, `secrets/obfuscator.ts`); §9 (`capability/index.ts:1-100`); §10 patterns.
- **Cosmo** (read directly): `cosmo_host/lib/cosmo_host/agent/{session.ex,agent.ex,supervisor.ex,provider.ex,tools.ex,hooks.ex,hook.ex,policy.ex,redact.ex,compaction.ex,memory.ex,goals.ex,learning.ex,curator.ex,jobs.ex,reviver.ex,warden.ex,frame.ex,tool_stream.ex,journal.ex,journal/file.ex,verifier.ex}`, `agent/provider/{prompt.ex,muse.ex,slots.ex}`, `agent/tools/{builtin.ex,shell.ex,delegate.ex,superpose.ex,session_search.ex,history.ex,memory.ex,plan.ex}`, `agent/guards/*`, `cosmo_host/lib/cosmo_host/agent.ex`, `docs/architecture.md:1-79`, `cosmo_host/AGENTS.md` (Phoenix-only guidance, no agent runtime invariants — an additional low-cost doc gap noted in all four reports).
