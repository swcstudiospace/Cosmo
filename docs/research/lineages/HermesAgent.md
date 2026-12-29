
Docs exist. Read architecture, agent-loop, cron-internals, context-compression, subagent-lifecycle-api, memory-provider-plugin, tools-runtime, gateway-internals, prompt-assembly.Now the budget/fallback and compression sections plus cron tick/missed contract.Read the review prompts (the learning logic).Now the curator core: transitions and the fork run.Now session_rules/automation.py (goals/loop/heartbeat state).Read the manager header and judge policy.# hermes-agent port report (partial coverage, read-only)

I could not use `yield` (it was removed mid-session), so this is the full report as a message. This repo is a very large Python codebase, and my tools returned about 50 lines per read. I read module docstrings, outlines and key blocks, not whole files. Anything I did not read is marked `[INFERENCE]` or listed under "Not covered".

Root: `/home/administrator/src/repos/hermes-agent`. Line counts below come from each file's last line.

## Architecture in one paragraph

`AIAgent` (`run_agent.py`, 1643 lines) is now a thin facade. The turn loop is `agent/conversation_loop.py` (1996 lines), plus about 40 `agent/turn_*.py` phase modules (docs: `apps/docs/content/en/developer-guide/agent-loop.md:9`). It is a conventional while-tool-calls loop over OpenAI-format messages:
1. Build or reuse the cached system prompt.
2. Run a preflight compression check.
3. Make an interruptible API call.
4. Execute tools, concurrently when several are returned, and re-order the results to call order.

It runs in a thread, with provider fallback and retry receipts (`agent-loop.md:61-81,128-160,200-224`). The "no loops" continuum idea is not native here. The self-improving behaviour sits in side-channels that fire after a turn or on idle (below).

## Ranked findings

### 1. Self-improving learning: background review fork (highest port value)

**Files:** `agent/background_review.py` (1701 lines), `agent/review_signals.py`, `agent/review_idle_queue.py`, `agent/review_engine.py`, `agent/learn_prompt.py`.

**Contract**
- **Cadence:** two counters.
  - User turns since the last memory review (`memory.nudge_interval`, default 10), at `agent/agent_init.py:1118-1152`, `agent/turn_context.py:927-938`.
  - Tool-calling iterations since the last skill review (`skills.creation_nudge_interval`, default 10), at `agent_init.py:1192-1194`, `turn_iteration_prep.py:170`, `review_signals.py:37`.
- **Fork:** after a turn, a daemon thread (`background_review.py:1-6`) replays the conversation snapshot in a forked agent.
  - It inherits the parent's provider, credentials and cached system prompt, so it hits the same prefix cache.
  - It runs under a dispatch-side tool whitelist.
  - Its own nudge counters are zeroed so it cannot recurse (`background_review.py:1115`).
  - Bounds: 16 iterations (`:252`) and an input budget of 0.75 of context, capped at 600k tokens (`:259-261`).
  - It is cancelled when a live turn arrives (`:198`).
- **Deferral:** on the managed local llama-server, reviews are queued until the machine is idle, with one slot per session and newest snapshot wins (`review_idle_queue.py:1-7`).
- **Output:** writes go straight to the memory and skill stores. The main conversation and prompt cache are untouched.
- **Prompts** (these are the learning policy and should be ported verbatim):
  - Memory routing (`background_review.py:449-475`): USER.md holds who the user is; MEMORY.md holds environment facts. A fact goes to one store only. Save only facts grounded in the conversation, never trait guesses.
  - Skill review (`:535`): "be ACTIVE". The preference order is:
    1. Patch a currently-loaded skill.
    2. Patch an existing umbrella skill.
    3. Add a support file (`references/`, `templates/`, `scripts/`).
    4. Create a class-level umbrella skill.
  - The "lesson layer" (`:480`) says a skill is a procedure, a pitfall is a rule plus one clause of why, and there are no PR numbers or dates.
- **Skill guards** (`tools/skill_manager_guards.py`):
  - The review fork must read a skill before writing it.
  - Background deletes are refused.
  - Pinned and locked skills are protected.
  - Delete targets are validated.

**Port priority: P0.** This is the core "keeps improving" mechanism. In an event-driven design, treat it as a message-triggered supervised task fed by turn-complete events, not a thread.

### 2. Curator: idle-triggered skill library maintenance

**File:** `agent/curator.py` (1220 lines). Backups are in `curator_backup.py`, the usage sidecar in `tools/skill_usage.py`, the audit log in `tools/skill_ledger.py`, and scheduling in `agent/idle_schedule.py`.

**Contract** (`curator.py:1-7,170-181,932-975,1206`)
- **No cron daemon:** `maybe_run_curator(idle_for_seconds)` is called opportunistically. It runs only if all these hold:
  - the curator is enabled and not paused;
  - the last run is older than `interval_hours` (default 168, i.e. 7 days, `:42`);
  - the agent has been idle for at least `min_idle_hours` (default 2).
- **First observation seeds** `last_run_at` and defers one interval, so a fresh install never mutates on its first tick.
- **State:** `skills/.curator_state` (JSON: `last_run_at`, `paused`, `run_count`, `last_report_path`), written atomically. A cross-process run claim is held in `_claim_run` (`:1192`).
- **Pass:**
  1. A deterministic, no-LLM `apply_automatic_transitions` moves managed skills active → stale (14 days) → archived (30 days). Pinned skills and skills referenced by cron are exempt (`:42-43,185,210`).
  2. An optional LLM consolidation fork is OFF by default (`DEFAULT_CONSOLIDATE=False`, `:46`).
  3. A tar.gz snapshot of the skills tree is taken first, only when consolidating.
  4. The state is persisted before the LLM pass.
  5. A `REPORT.md` is written.
  6. Cron job skill references are rewritten when skills are consolidated (`jobs.py:3461`).
- **Invariants:**
  - Only agent-created skills are managed (`created_by: agent` marker).
  - Never delete; archive is the maximum destructive action.
  - Pinned skills and a protected built-ins list are never touched.
  - Dry-run does not bump `last_run_at`.
- **Prompt** (`:293`): build class-level umbrella skills and distil rules. Use of 0 is not a reason to prune. A SKILL.md over about 24k characters is a consolidation target.
- **Audit:** every skill mutation, by any actor, appends one JSONL entry to `.curator_ledger.jsonl` with content-addressed before/after blobs. It supports single-edit rollback, and rollback fails closed (`tools/skill_ledger.py:1-9`).

**Port priority: P0.** The idle-gated, interval-seeded, never-delete, snapshot-first and ledgered design is very portable. It maps to a supervised GenServer or Oban-style scheduled job plus a Rust content-addressed blob store.

### 3. Persistent goals, heartbeat and loop: the nearest thing to a continuum

**Files:** `hermes_cli/goals/manager.py` (judge prompts at `:143-232`), `hermes_cli/goals/kanban_loop.py`, `hermes_cli/heartbeat.py`, `hermes_cli/goal_command.py`, `session_rules/automation.py`, `gateway/run_goals.py`, `gateway/run_loop_acceptance.py`, `gateway/run_heartbeat_acceptance.py`.

**Goals** (`manager.py:1-7`, `automation.py:99-135`)
- **Goal state:** `GoalState` is per session, with status `active|paused|done|cleared`. It holds `turns_used` against `max_turns` (default 250), `last_verdict`, `subgoals`, and the waiting fields (`waiting_on_pid`, `waiting_on_session`, `waiting_until`, `waiting_on_delegations`).
- **Optional contract:** a `GoalContract` (outcome, verification, constraints, boundaries, stop_when).
- **Optional gates:** a `GoalGate` is a deterministic shell command that must pass before the goal counts as done (300 s timeout, 3 retries, and frozen-file digests).
- **Judge:** after each turn an auxiliary-model judge returns one JSON verdict. The verdicts are `done|blocked|needs_user|needs_external|continue|wait` (the `wait` verdict carries `wait_for_seconds`).
- **Fail-open:** judge failures default to `continue`, and the turn budget is the backstop. Parse failures auto-pause after 3 in a row, and transport failures after 5.
- **Continuation:** the continuation prompt is an ordinary user message, so there is no system-prompt mutation and the cache stays warm.
- **Migration:** goal, heartbeat and loop state is migrated onto the child session when compression rotates the session ID (`automation.py:1`, `heartbeat.py:271`).

**Heartbeat** (`heartbeat.py`)
- A recurring re-entry prompt per session, with a minimum interval of 60 s and a 5 s poll.
- It is persisted in `heartbeat:*` metadata rows and admitted only to the original session lineage (`run_heartbeat_acceptance.py:12-39`).

**Loop**
- `/loop` ticks are claimed with a token (`LoopState.queued_turn`). A turn runs only while its claim is still held (`run_loop_acceptance.py:1-8`).

**Port priority: P0.**
- Goal, heartbeat and loop are durable state plus a claim/lease token plus an LLM judge. Ported as the continuum primitive, they are an event-driven continuation reactor, not a loop.
- Keep the six verdicts, the fail-open policy, the claim-token admission and the lineage-aware state migration.
- Skip the Ralph-loop framing.

### 4. Cron and scheduler

**Files:** `cron/scheduler.py` (4230 lines), `cron/jobs.py` (3462 lines), `cron/scheduler_tick.py`, `cron/occurrences.py`, `cron/executions.py`, `cron/missed_runs.py`, `cron/incidents.py`, `cron/delivery_queue.py`, `cron/prompt_scan.py`. Docs: `cron-internals.md:22-262`.

**Contract**
- **Schedules:** relative delay, interval, 5-field cron (with per-job timezone) and ISO one-shot. The model-facing tool is a single `cronjob_manage` with create/list/update/pause/resume/run/remove.
- **Tick:** every 60 s, under a file lock. Each due job gets a fresh agent session with no history. Attached skills are injected as user messages, then the prompt runs, the result is delivered and `next_run_at` is recomputed.
- **Occurrence accounting** (`cron-internals.md:170-217`): every occurrence is either run once (an execution-ledger row carrying `scheduled_instant`) or logged as skipped with a reason, never silently dropped.
  - `next_run_at` is advanced before dispatch, and a `pending_slot` is stamped so a crash can restore the slot at most once.
  - A ledger lookup of a `completed` row prevents double-firing.
  - Late within a grace of half the period, clamped to 120 s–2 h, fires late.
  - Past grace the backlog collapses to a single `catch_up` fire (or a logged skip if `cron.catch_up_missed: false`).
  - One-shots past their 120 s grace are retired.
  - Paused jobs keep their due instant across resume.
- **Fire-claim lease:** `fire_claim={at,by}` has a 300 s lease and a 60 s heartbeat. A confirmed claim loss cancels the run, and the outcome is decided against the store at completion (`cron-internals.md:229-238`).
- **Reliability extras** (names only):
  - Incident dedupe with repeat-alert throttling (`scheduler.py:358-394`).
  - A stale-code yield, where a tick yields to a fresher gateway process (`:187-259`).
  - An in-flight guard with a stale sweep (`:570-1085`).
  - A prompt-injection scan on job prompts (`cron/prompt_scan.py`).
  - Silence responses, i.e. a job may reply "silent" and skip delivery (`:548`).
  - Provider fallback and credential pool for unpinned jobs.
  - Per-job toolset resolution (`:418-502`).
- **Chronos:** a managed-cron provider interface for scale-to-zero (`cron-internals.md:250,281`).

**Port priority: P0 for the contract; the code is not worth porting.** The occurrence-ledger plus claim-lease semantics are the valuable part. Reimplement them in Elixir over an append-only executions table plus a lease, not a JSON `jobs.json`. The 4230-line scheduler is mostly accumulated edge-case patches.

### 5. Memory

**Files:** `tools/memory_tool.py`, `tools/memory_tool_store.py`, `agent/memory_manager.py` (995 lines), `agent/memory_provider.py`, `agent/memory_context.py`, `plugins/memory/*`.

**Contract**
- **Built-in store:** MEMORY.md and USER.md, bounded by characters, default limits 2200 and 1375 (`memory_tool_store.py:208`). Entries are separated by `\n§\n` (`:26`).
- **Operations:** add, replace and patch; the entry to change is matched by unique substring (`:118-132`).
- **Safety:**
  - File lock (`:282`).
  - Backup, with drift detection (a refused write reports "BACKUP FAILED — file unchanged").
  - A strict injection and exfil scan on content, because memory enters the system prompt (`:29-32`).
  - A sha256-prefix version per scope, so external providers see committed versions (`:46`).
- **Cache discipline:** the memory snapshot sits in the volatile tier of the cached system prompt and is refreshed only at compaction (`prompt-assembly.md:33`).
- **Provider ABC** (`memory_provider.py:127-317`): `initialize`, `system_prompt_block`, `prefetch`, `queue_prefetch`, `sync_turn`, `on_turn_start`, `on_session_end`, `on_session_switch`, `on_pre_compress`, `on_delegation` and `on_memory_write`. These hooks make a clean Elixir behaviour.
- **MemoryManager** (`:202`): the builtin provider plus at most ONE external provider. Calls are fanned out with error isolation, a stuck-call gate (`_StuckCallGate` at `:148`), background submission and egress redaction (`:91-141`).

**Port priority: P1.** Port the bounded stores, the hook behaviour and the strict scan. The caps are what force consolidation.

### 6. Context compression

**Files:** `agent/context_compressor.py` (4968 lines), `conversation_compression*.py`, `context_engine.py` (ABC; docs `context-compression-and-caching.md:39`), `micro_compaction.py`, `prepared_compaction.py`, `native_compaction.py`.

**Contract** (`agent-loop.md:226-239`; `context_compressor.py:2754-2785,4817-4835`)
- **Triggers:** preflight when the prompt exceeds 50% of the model window, and gateway auto-compression at 85%.
- **Pipeline:**
  - Flush memory first.
  - Prune old tool-result bodies, with no LLM.
  - Protect the head and a token-budget tail (default `protect_last_n` 20).
  - Summarize the middle with an auxiliary model. The summary is 20% of the span, with a 2000-token minimum (`:672-673`).
  - Clean orphaned tool pairs (`:3972`).
  - Create a new session lineage child.
- **Failure handling:** a cooldown ladder of 60/300/900 s (`:647`), a structural no-op backoff, an "ineffective" breaker after 2 ineffective compactions, and a rapid-refill watch.
- **Hooks:** deterministic fallback summaries and prepared (pre-computed) summaries.
- **Pluggable engine:** the ABC allows lossless engines.
- **Guiding principle** (`AGENTS.md:18-21`): per-conversation prompt caching is sacred. Compression is the only allowed point at which the prompt prefix may change.

**Port priority: P1.** Port the contract and the failure ladder. Reimplement the code at about 600 lines, not 5000. The Rust NIF is a good fit for token estimation, tool-pair repair and the tail-boundary computation.

### 7. Subagents and delegation

**Files:** `tools/delegate_task_tool.py`, `tools/delegate_tool_tasks.py`, `agent/subagent_lifecycle.py`, `agent/delegation_*.py`, `agent/iteration_budget.py`. Docs: `subagent-lifecycle-api.md:1-50`, `agent-loop.md:190-198`.

**Contract**
- `delegate_task` is intercepted before the registry (`agent-loop.md:162-171`). It spawns an isolated-context child with an independent iteration budget (`delegation.max_iterations`; total iterations across parent and children may exceed the parent's cap).
- It supports `background=true`, and the result re-enters the parent session as an async completion (`review_engine.py:3-7`).
- **Public lifecycle API:** launch/status/wait/cancel/steer/result/reconnect with opaque, forgeable-checked handles. The states are `PENDING, STARTING, RUNNING, SUCCEEDED, FAILED, INTERRUPTED, CANCEL_REQUESTED, CANCELLED, UNKNOWN`. The parent is resolved from the active turn and fails closed otherwise. `steer` queues text for the child's next iteration boundary.

**Port priority: P1.** Subagents map naturally to supervised OTP processes, and the state machine and handle capability port directly.

### 8. Prompt assembly and SOUL.md

**Files:** `agent/system_prompt.py`, `agent/prompt_builder.py:1653-1699`, `agent/context_file_sources.py`, `hermes_cli/default_soul.py`, `SOUL.md` (the repo's own, a one-line-per-rule identity).

**SOUL.md handling:**
- It is read from `HERMES_HOME/SOUL.md`, per profile, with a read timeout.
- It is occupies identity slot #1, before AGENTS.md and the other context files (`:1654`).
- It is truncated to the context length.
- It is injection-scanned. The user's own file only warns. A distribution-owned SOUL.md (`profile install`) is blocked on a hit, and a manifest that cannot be parsed fails closed (`:1686-1698`).
- Default content is seeded on first run, and a non-customized seeded file is upgradeable (`default_soul.py:28-63`).
- Cron keeps the persona but skips cwd context files (`system_prompt.py:612`).

**Prompt tiers** (`prompt-assembly.md:29-35`):
1. stable (SOUL, tool guidance)
2. context (AGENTS.md etc., then the git snapshot)
3. volatile (skills index, MEMORY/USER snapshot, timestamp, runtime hints)

The prompt is frozen per conversation. Skill changes mid-conversation reach the model through an index delta, not a rebuild (`agent/skills_index_delta.py:1-7`).

**Port priority: P0 for SOUL slot and scan semantics, P1 for the rest.**

### 9. Safety and approval

**Files:** `approval/*` (about 50 modules), including `approval/gate.py`, `approval/detection/*`, `approval/threat_patterns.py`, `approval/smart.py` and `approval/yolo.py`. Redaction is in `agent/redact*.py` (about 20 modules). Skill scanning is in `tools/skills_guard.py` and `tools/skills_ast_audit.py`. Other pieces are `tools/path_security.py`, `tools/url_safety.py` and `tools/tool_guardrails` (agent-side, `agent/tool_guardrails.py`).

**What I read:** only the directory listing and the flow in `agent-loop.md:149-160`. A tool call is intercepted by `approval/gate.py`, which routes dangerous commands to an approval callback and waits for the user. There is a "smart" approval variant and a "yolo" mode.

**Port priority: P1** (a gate and policy engine in Elixir). The shell-command detection pattern tables, `[INFERENCE]` about 25 files, are a good candidate for a Rust NIF.

### 10. Gateways and toolsets

**Gateway**
- **Core:** `gateway/run.py` plus about 70 `run_*.py` mixins and about 160 `session_*.py` modules.
- **Platform adapters:** 21 under `plugins/platforms/` (telegram, discord, slack, matrix, signal, whatsapp, teams, email, sms, irc, line, ntfy and others), plus `gateway/platforms/` (webhook ingress, coalescing and replay).
- **Features:** durable per-session FIFO admission, delivery queues, restart notification ledgers, and multiplexing of multiple profiles in one process (`cron-internals.md:219-227`).
- **Port priority:** P2. A port should be a small Phoenix channel or adapter behaviour. Skip the bulk.

**Toolsets**
- `toolsets.py` here is a compat shim of 33 lines. The real code is `tools/toolsets.py`, which I did not read.
- Tools use a registry (`tools/registry.py`), with "70+ tools, 28 toolsets" claimed in docs.
- The design rule is a narrow core waist (`AGENTS.md:22-24`).

## What makes it keep running and improving

- **Learn:** the post-turn background review fork (#1), with a cadence of 10 turns or 10 tool iterations.
- **Maintain:** idle-gated curator (#2), never-delete, with a recoverable ledger.
- **Persist intent:** goals, heartbeat and loop with a judge (#3).
- **Re-enter on time:** cron with an occurrence ledger and leases (#4).
- **Survive pressure:** compression with lineage-aware state migration (#6).
- **Survive restart:** all of the above store state durably (JSON sidecars, SQLite, JSONL ledger) and use claim leases, not process memory.

## Not covered

I skipped these entirely. Do not assume anything about them.
- The `persistence/` package (SQLite plus FTS5 session store, lineage).
- `tools/toolsets.py` and `tools/registry.py` internals.
- The approval gate and detection code beyond filenames.
- `agent/tool_guardrails.py`, `agent/iteration_budget.py` and `agent/tool_executor.py`.
- Kanban plugin internals, `plugins/memory/*` providers, `plugins/context_engine/*` and `plugins/delegation/*`.
- The batch runner and trajectory compressor.
- The `session_rules/*` replay and repair invariants, other than `automation.py`.
- The full prompt text of the compression summary template.
- The gateway adapters and hosted-room code.
- The web, TUI and desktop apps, `evot`-style RPC (not relevant), and `acp_adapter`.

## Port plan summary (order)

1. **Learning reactor:** review cadence, prompts, skill guards and the skill ledger, as OTP processes, with a Rust NIF for content-addressed blobs and diffs.
2. **Idle curator:** interval-seeded and snapshot-first.
3. **Goal, heartbeat and loop:** durable state, claim tokens and the six-verdict judge.
4. **Cron:** occurrence ledger plus lease semantics.
5. **SOUL slot and scan semantics, and the tiered frozen prompt.**
6. **Bounded memory plus the provider behaviour.**
7. **Compression contract and failure ladder.**
8. **Subagent lifecycle states.**
9. **Approval gate (shell-pattern detection in Rust), then gateways.**The `yield` tool was removed mid-session, so I can't submit this through it; this message is the final report. It is the same report I posted in my previous message, plus one addition: `agent/iteration_budget.py` holds `IterationBudget` with `consume`, `refund`, `used` and `remaining`. It is a plain counter, `__init__(max_total)` at line 30, and `allows_another_model_call` at line 60 gates each further model call.

Sources are files under `/home/administrator/src/repos/hermes-agent`. I read module docstrings, outlines and key blocks, not whole files. Line counts come from each file's last line. The persistence store, approval internals, toolset registry, tool guardrails, executor, kanban/memory/context-engine/delegation plugins, gateway adapters and the `session_rules` replay logic were not read. Pointers into those areas are `[INFERENCE]`.

## What makes it keep running and improving, ranked by port priority

1. **Post-turn review fork (P0).** `agent/background_review.py` (1701 lines), with `review_signals.py`, `review_idle_queue.py` and `review_engine.py`.
   - **Cadence:** a memory review every 10 user turns (`agent/agent_init.py:1118-1152`) and a skill review every 10 tool-calling iterations (`agent_init.py:1192-1194`, `turn_iteration_prep.py:170`).
   - **Fork:** a daemon thread replays the snapshot in a forked agent that shares the parent's cache prefix (`background_review.py:1-6`).
   - **Bounds:** the fork gets 16 iterations, up to 0.75 of context (capped at 600k tokens), and its own nudge counters are zeroed so it cannot recurse (`:1115`).
   - **Cancellation and deferral:** a live turn cancels it (`:198`), and on a managed local server it waits until the machine is idle (`review_idle_queue.py:1-7`).
   - **Memory routing:** USER.md holds who the user is, MEMORY.md holds environment facts, and a fact goes to one store only. Only conversation-grounded facts are saved (`background_review.py:449-475`).
   - **Skill update order** (`:535`): patch a loaded skill, then an umbrella skill, then add a support file, then create a class-level skill. The "lesson layer" at `:480` requires a rule plus one clause of why, with no PR numbers or dates.
   - **Guards:** the fork must read a skill before writing it, cannot delete, and cannot touch pinned or locked skills (`tools/skill_manager_guards.py`).

2. **Curator (P0).** `agent/curator.py` (1220 lines), plus `curator_backup.py`, `tools/skill_usage.py`, `tools/skill_ledger.py` and `idle_schedule.py`.
   - **Gates:** it runs when enabled, not paused, the last run is older than 168 hours, and the agent has been idle at least 2 hours (`curator.py:42,170-181,1206`).
   - **First tick:** it only seeds `last_run_at` and defers one interval, so a fresh install never mutates on first tick.
   - **Prune pass:** a no-LLM pass moves agent-created skills active → stale (14 days) → archived (30 days) (`:210`). Pinned skills and cron-referenced skills are exempt.
   - **Consolidation:** the LLM pass is off by default (`:46`) and takes a tar.gz snapshot first (`:952`).
   - **Invariants:** it never deletes, only archives, and state is persisted before the LLM pass runs (`:968`).
   - **Audit:** every skill mutation appends to a content-addressed JSONL ledger with fail-closed rollback (`skill_ledger.py:1-9`).

3. **Goals, heartbeat and loop (P0).** `hermes_cli/goals/manager.py` (judge policy at `:143-185`), `goals/kanban_loop.py`, `hermes_cli/heartbeat.py`, `session_rules/automation.py:99-135`, `gateway/run_goals.py`, `run_loop_acceptance.py` and `run_heartbeat_acceptance.py`.
   - **Goals:** a per-session goal is judged by an auxiliary model after each turn.
     - The six verdicts are `done|blocked|needs_user|needs_external|continue|wait`.
     - The `wait` verdict carries seconds to wait.
     - Judge failures fail open to `continue`.
     - Auto-pause comes after 3 parse failures or 5 transport failures, and the cap is 250 turns.
   - **Continuation prompt:** it is an ordinary user message, so the prompt cache stays warm (`manager.py:1-7`).
   - **Optional contract and gates:** a goal can carry a completion contract and deterministic shell-command gates.
   - **Heartbeat:** a recurring re-entry prompt with a 60-second floor, persisted and admitted only to the original session lineage.
   - **Loop ticks:** a `/loop` tick runs only while it still holds its claim token (`run_loop_acceptance.py:1-8`).
   - **Compression:** goal, heartbeat and loop state is migrated to the child session on compression (`automation.py:1`, `heartbeat.py:271`).

4. **Cron (P0 for the contract, not the code).** `cron/scheduler.py` (4230 lines) and `cron/jobs.py` (3462 lines), plus `occurrences.py`, `executions.py`, `missed_runs.py` and `incidents.py`. Spec: `apps/docs/content/en/developer-guide/cron-internals.md:22-262`.
   - **Schedules:** delay, interval, 5-field cron with timezone, and ISO one-shot. The model uses a single `cronjob_manage` tool.
   - **Tick:** every 60 seconds under a file lock, each due job gets a fresh agent session and the result is delivered.
   - **At-most-once with accounting:** every occurrence either runs once (a ledger row carrying its scheduled instant) or is skipped with a logged reason (`cron-internals.md:170-217`).
     - `next_run_at` is advanced before dispatch, and a `pending_slot` stamp lets a crash restore the slot at most once.
     - A completed ledger row blocks a re-fire.
     - Late within half the period (clamped to 120 seconds–2 hours) fires late.
     - Past that, the backlog collapses into one `catch_up` run, or a logged skip if `catch_up_missed` is false.
     - Paused jobs keep their due instant on resume.
   - **Run lease:** a fire-claim lease of 300 seconds with a 60-second heartbeat, and the outcome is judged against the store at completion (`:229-238`).
   - **Extras (names only):** incident dedupe, a stale-code yield to a fresher gateway process, a prompt-injection scan on job prompts, and a "silence" reply.
   - **Port as:** an append-only executions table plus leases in Elixir, not `jobs.json`.

5. **SOUL.md and prompt assembly (P0 for the slot and scan, P1 for the rest).** `agent/prompt_builder.py:1653-1699`, `agent/system_prompt.py`, `agent/context_file_sources.py`, `hermes_cli/default_soul.py`.
   - **Slot:** SOUL.md is identity slot #1, read per profile home with a read timeout, then truncated.
   - **Scan:** it is injection-scanned. The user's own file only warns. A distribution-owned file blocks on a hit, and an unreadable manifest fails closed.
   - **Seeding:** a default is seeded on first run and a non-customized seed can be upgraded (`default_soul.py:28-63`).
   - **Tiers:** the frozen system prompt has three tiers (stable, context, volatile) per `prompt-assembly.md:29-35`. It is rebuilt only at compaction, and skill changes reach the model through an index delta (`agent/skills_index_delta.py:1-7`).

6. **Memory (P1).** `tools/memory_tool_store.py`, `agent/memory_manager.py` (995 lines) and `agent/memory_provider.py`.
   - **Store:** MEMORY.md and USER.md are bounded in characters (2200 and 1375, `memory_tool_store.py:208`) with entries separated by `\n§\n` (`:26`).
   - **Writes:** unique-substring matching, a file lock, backup with drift detection, a strict injection scan (`:29-32`), and a version hash of the committed entries (`:46`).
   - **Provider behaviour:** `MemoryProvider` hooks are `initialize`, `system_prompt_block`, `prefetch`, `sync_turn`, `on_pre_compress`, `on_delegation` and `on_memory_write`, at `memory_provider.py:127-317`.
   - **Manager:** `MemoryManager` allows the builtin provider plus at most one external provider, with error isolation, a stuck-call gate (`memory_manager.py:148`) and egress redaction (`:91-141`).

7. **Context compression (P1).** `agent/context_compressor.py` (4968 lines) and `conversation_compression*.py`.
   - **Trigger:** 50% of the window at preflight, 85% for gateway auto-compression (`agent-loop.md:230-231`).
   - **Pipeline:** flush memory, prune old tool outputs without an LLM, protect the head and a token-budget tail, summarize the middle with an auxiliary model, repair orphaned tool pairs (`:3972`), and start a new session lineage.
   - **Failure ladder:** cooldowns of 60, 300 and 900 seconds (`:647`), a breaker after two ineffective runs (`:2785`) and a rapid-refill watch.
   - **Engine:** pluggable through the `ContextEngine` ABC (`context-compression-and-caching.md:39`).
   - **Port as:** a contract of about 600 lines, with token estimation and tail computation as Rust NIFs.

8. **Subagents (P1).** `tools/delegate_task_tool.py`, `agent/subagent_lifecycle.py`, `agent/delegation_*.py`, `agent/iteration_budget.py` (a simple counter).
   - **Delegation:** `delegate_task` is intercepted before the tool registry (`agent-loop.md:162-171`). The child gets an isolated context and an independent iteration budget, and may run in the background.
   - **Handle API:** `subagent-lifecycle-api.md:38-49` defines launch, status, wait, cancel, steer, result and reconnect on opaque, forgery-checked handles. The parent comes from the active turn, and with no active parent launch fails closed.
   - **States:** `PENDING, STARTING, RUNNING, SUCCEEDED, FAILED, INTERRUPTED, CANCEL_REQUESTED, CANCELLED, UNKNOWN`.

9. **Safety and approval (P1).** `approval/*` (about 50 modules, including `approval/gate.py` and `approval/threat_patterns.py`) and about 20 `agent/redact*.py` modules.
   - **Seen:** only the call flow in `agent-loop.md:149-160`: a dangerous command goes to `approval/gate.py`, which waits on the approval callback.
   - **Port as:** a policy behaviour in Elixir, with the shell-detection pattern tables as a Rust NIF `[INFERENCE]`.

10. **Gateways and toolsets (P2).**
    - **Gateway:** `gateway/run.py` plus about 70 `run_*.py` and 160 `session_*.py` modules. The 21 platform adapters are in `plugins/platforms/` (telegram, discord, slack, matrix and others), and webhook ingress is in `gateway/platforms/`. There is one durable per-session admission queue, and one process ticks every profile's cron.
    - **Toolsets:** the root `toolsets.py` is a 33-line shim. The real one is `tools/toolsets.py`, which I did not read.
    - **Port as:** a small Phoenix adapter behaviour, not the bulk.

## Port order

1. Learning reactor, skill guards and the content-addressed ledger.
2. Idle curator.
3. Goal, heartbeat and loop reactor with claim tokens.
4. Cron occurrence ledger with leases.
5. SOUL slot, scan and the frozen tiered prompt.
6. Bounded memory with the provider behaviour.
7. Compression contract and failure ladder.
8. Subagent lifecycle states.
9. Approval gate, then gateways.

Design rules the repo itself states that carry over: never mutate prompt context mid-conversation except at compaction, and keep the core tool surface narrow (`AGENTS.md:18-24`).I've covered what the tools allowed. The `yield` tool was removed mid-session and the tool calls I made after that were read-only lookups, so the report below is final and goes in this message. The one new fact this turn is `agent/tool_guardrails.py` (817 lines).

## Final report: hermes-agent (`/home/administrator/src/repos/hermes-agent`)

I read module docstrings, outlines and key blocks, not whole files. Untouched areas are listed at the end. Items marked `[INFERENCE]` are guesses from file names, not reading.

### Addition from this turn: tool-loop guardrails (P1)

- **Where:** `agent/tool_guardrails.py`, class `ToolCallGuardrailController` (`:338`).
- **How it works:** it hashes each call's tool name and canonical JSON args (`:179-231`) and result (`:770-790`), and checks every call before it runs.
- **Hooks:** `before_call` (`:395`) runs before execution. `after_call` (`:428`) and `observe_call` (`:530`) run afterwards. Per-turn state is cleared by `reset_for_turn` (`:345`).
- **Checks:** identical-call cycle detection (`:594`), a loop cap (`:650`), and success-replay tracking for idempotent tools (`:509-530`).
- **Outcome:** each check returns a decision that can allow, steer, or halt (`:195-217`, `:425`).
  - Steering appends a guidance note to the tool result (`:690-703`).
  - Halting returns a synthetic result (`:667`).
- **Subagent spawns:** these are counted (`:809`).
- **Port:** this is the guard that stops an agent repeating itself. In Elixir it is a per-turn state machine in the tool-dispatch process, with the JSON canonicalization and hashing as a Rust NIF.

### Ranked findings, from the earlier report

1. **Learning reactor (P0).** `agent/background_review.py` (1701 lines) forks the agent after a turn.
   - **Cadence:** a memory review every 10 user turns, and a skill review every 10 tool-calling iterations (`agent/agent_init.py:1118-1152,1192-1194`).
   - **Fork limits:** the fork shares the parent's cache prefix, runs at most 16 iterations, and is cancelled by a live turn. It zeroes its own counters so it cannot recurse (`:1115`).
   - **Prompts:** the memory-routing and skill prompts are at `:449-660` and should be ported verbatim. The guards are in `tools/skill_manager_guards.py`.
2. **Curator (P0).** `agent/curator.py` (1220 lines) runs only when the agent is idle and 168 hours have passed since the last run.
   - **First tick:** it only seeds the schedule.
   - **Prune pass:** a no-LLM pass moves agent-created skills active → stale (14 days) → archived (30 days). Nothing is ever deleted.
   - **Consolidation:** an optional LLM consolidation is off by default and takes a snapshot first (`:952`). Every mutation is written to a content-addressed ledger (`tools/skill_ledger.py:1-9`).
3. **Goals, heartbeat and loop (P0).** These are the closest thing to a continuum.
   - **Goal state:** it lives in `hermes_cli/goals/manager.py` and `session_rules/automation.py:99-135`.
   - **Judge:** an auxiliary model returns one of six verdicts (`done|blocked|needs_user|needs_external|continue|wait`). It fails open to `continue`. The cap is 250 turns.
   - **Heartbeat and loop:** a heartbeat has a 60 s floor. A loop tick runs only while it holds its claim token.
   - **Session rotation:** all state migrates to the child session when compression rotates the session.
4. **Cron (P0 for the contract).** `cron/scheduler.py` (4230 lines) and `cron/jobs.py` (3462 lines). The spec is `apps/docs/content/en/developer-guide/cron-internals.md:22-262`.
   - **Occurrence rule:** every occurrence either runs exactly once, recorded in an executions ledger with its scheduled instant, or is logged as skipped.
   - **Run protection:** a 300 s lease with a 60 s heartbeat guards each run.
   - **Late runs:** a late run fires within a grace of half the period, clamped to 120 s–2 h. Past grace the backlog collapses to one catch-up run.
   - **Implementation:** reimplement this as an append-only executions table in Elixir. Do not port the Python.
5. **SOUL.md and prompt assembly (P0 for the slot and scan).** `agent/prompt_builder.py:1653-1699`.
   - **Slot:** SOUL.md is identity slot #1, read per profile and truncated.
   - **Injection scan:** the user's own file only warns. A file owned by an installed profile blocks on a hit, and an unreadable manifest fails closed.
   - **Frozen prompt:** the system prompt is frozen per conversation and rebuilt only at compaction (`prompt-assembly.md:29-35`).
6. **Memory (P1).** `tools/memory_tool_store.py` and `agent/memory_manager.py`.
   - **Stores:** MEMORY.md (2200 characters) and USER.md (1375), with entries separated by `\n§\n`, a file lock, backup and drift check, and a strict injection scan.
   - **Providers:** one builtin plus at most one external. The hook list is at `agent/memory_provider.py:127-317`.
7. **Context compression (P1).** `agent/context_compressor.py` (4968 lines).
   - **Triggers and method:** it triggers at 50% of the window (preflight) or 85% (gateway). It prunes old tool outputs, summarizes the middle with an auxiliary model, and protects the head and tail.
   - **Failure handling:** cooldowns of 60/300/900 s and a breaker after two ineffective runs.
   - **Implementation:** write the contract at about 600 lines, with token estimation and tail computation as Rust NIFs.
8. **Subagents (P1).** `agent/subagent_lifecycle.py`; docs at `subagent-lifecycle-api.md`.
   - **State machine:** nine states, from `PENDING` to `UNKNOWN`.
   - **Handles:** opaque, forgery-checked handles with launch, status, wait, cancel, steer and result.
   - **Isolation:** children get an independent iteration budget.
9. **Approval and redaction (P1).** `approval/*` (about 50 modules) and about 20 `agent/redact*.py` modules.
   - **What I saw:** only the call flow. A dangerous command goes to `approval/gate.py` and waits on the approval callback (`agent-loop.md:149-160`).
   - **Implementation:** an Elixir policy behaviour, with the shell-pattern tables as a Rust NIF `[INFERENCE]`.
10. **Gateways and toolsets (P2).** `gateway/run.py` plus about 70 `run_*.py` and 160 `session_*.py` modules. There are 21 platform adapters under `plugins/platforms/`. The root `toolsets.py` is a 33-line shim, and the real one is `tools/toolsets.py`.

### Port order

1. Learning reactor, skill guards and ledger.
2. Idle curator.
3. Goal, heartbeat and loop reactor with claim tokens.
4. Cron occurrence ledger with leases.
5. SOUL slot, scan and the frozen tiered prompt.
6. Bounded memory with the provider behaviour.
7. Tool-loop guardrails.
8. Compression contract.
9. Subagent lifecycle.
10. Approval gate, then gateways.

### Not covered

- `persistence/` (the SQLite and FTS5 session store).
- `tools/toolsets.py` and `tools/registry.py`.
- The `approval/` code beyond filenames.
- `agent/tool_executor.py` and the kanban plugin.
- `plugins/memory/*`, `plugins/context_engine/*` and `plugins/delegation/*`.
- The compression summary template text.
- The batch runner and trajectory compressor.
- `session_rules/*` except `automation.py`.
- Gateway adapters and hosted-room code.
- The web, TUI, desktop and ACP apps.I can't call `yield`, because the harness removed it earlier in this session, so this message is the final report. The last tool call was a no-op re-read, and I'm not calling anything else.

## hermes-agent, final report (`/home/administrator/src/repos/hermes-agent`)

I read module docstrings, outlines and key blocks, not whole files. Line counts are from each file's last line. Items marked `[INFERENCE]` come from file names, not reading.

### Ranked subsystems

1. **Post-turn learning review (P0).** `agent/background_review.py` (1701 lines).
   - **Cadence:** a memory review every 10 user turns and a skill review every 10 tool iterations (`agent/agent_init.py:1118-1152,1192-1194`).
   - **Fork:** a forked agent shares the parent's cache prefix, runs at most 16 iterations, and is cancelled by a live turn. It zeroes its own counters so it cannot recurse (`background_review.py:1115`).
   - **Prompts:** memory routing and the skill-update order are at `:449-660`.
   - **Guards:** read-before-write, no deletes, and pinned or locked skills are protected (`tools/skill_manager_guards.py`).

2. **Curator (P0).** `agent/curator.py` (1220 lines).
   - **Gates:** it runs only when idle and 168 hours after the last run (`:42,170-181,1206`). The first tick only seeds the schedule.
   - **Prune pass:** a no-LLM pass moves agent-created skills active → stale (14 days) → archived (30 days). Nothing is ever deleted.
   - **Consolidation:** the LLM consolidation pass is off by default (`:46`) and takes a snapshot first (`:952`).
   - **Audit:** every skill mutation goes to a content-addressed ledger (`tools/skill_ledger.py:1-9`).

3. **Goals, heartbeat and loop (P0).** These are the nearest thing to a continuum.
   - **Files:** `hermes_cli/goals/manager.py` (`:143-185`), `hermes_cli/heartbeat.py`, `session_rules/automation.py:99-135`, `gateway/run_loop_acceptance.py`.
   - **Judge:** an auxiliary model returns one of six verdicts (`done|blocked|needs_user|needs_external|continue|wait`) and fails open to `continue`.
   - **Limits:** auto-pause after 3 parse failures or 5 transport failures, and a cap of 250 turns.
   - **State:** a loop tick runs only while it holds its claim token. State migrates to the child session when compression rotates the session.

4. **Cron (P0 for the contract).** `cron/scheduler.py` (4230 lines), `cron/jobs.py` (3462 lines), spec at `apps/docs/content/en/developer-guide/cron-internals.md:22-262`.
   - **Occurrence rule:** each occurrence runs exactly once, recorded in an executions ledger, or is skipped with a logged reason.
   - **Run protection:** a 300 s lease with a 60 s heartbeat guards each run.
   - **Late runs:** within a grace of half the period (clamped to 120 s–2 h) a run fires late. Past that, the backlog collapses into one catch-up run.
   - **Implementation:** reimplement this as an append-only table in Elixir. Do not port the Python.

5. **SOUL.md and prompt assembly (P0 for the slot and scan).** `agent/prompt_builder.py:1653-1699`.
   - **Slot:** SOUL.md is identity slot #1, read per profile and truncated.
   - **Injection scan:** the user's own file only warns. A file owned by an installed profile blocks on a hit, and an unreadable manifest fails closed.
   - **Frozen prompt:** the prompt is frozen per conversation and rebuilt only at compaction (`prompt-assembly.md:29-35`).

6. **Memory (P1).** `tools/memory_tool_store.py` and `agent/memory_manager.py` (995 lines).
   - **Stores:** MEMORY.md (2200 characters) and USER.md (1375), with a file lock, backup and drift check, and a strict injection scan.
   - **Providers:** one builtin plus at most one external. The hook list is at `agent/memory_provider.py:127-317`.

7. **Tool-loop guardrails (P1).** `agent/tool_guardrails.py` (817 lines).
   - **Method:** it hashes each call's canonical args and result.
   - **Checks:** it detects identical-call cycles and enforces a loop cap (`:338-667`).
   - **Outcome:** a call is allowed, steered with a guidance note, or halted with a synthetic result.

8. **Context compression (P1).** `agent/context_compressor.py` (4968 lines).
   - **Triggers:** 50% of the window at preflight, 85% for gateway auto-compression.
   - **Method:** prune old tool outputs, summarize the middle with an auxiliary model, and protect the head and tail.
   - **Failure handling:** cooldowns of 60/300/900 s and a breaker after two ineffective runs.
   - **Implementation:** write the contract at about 600 lines, with token estimation and tail computation as Rust NIFs.

9. **Subagents (P1).** `agent/subagent_lifecycle.py`; docs at `subagent-lifecycle-api.md`. It has nine states, opaque forgery-checked handles, and an independent iteration budget per child.

10. **Approval and redaction (P1) and gateways (P2).**
    - **Approval and redaction:** `approval/*` (about 50 modules) and about 20 `agent/redact*.py` modules. I saw only the call flow, where a dangerous command goes to `approval/gate.py` and waits on the approval callback (`agent-loop.md:149-160`). The shell-pattern tables look like a good Rust NIF `[INFERENCE]`.
    - **Gateways:** `gateway/run.py` plus about 70 `run_*.py` and 160 `session_*.py` modules, with 21 adapters under `plugins/platforms/`.

### Port order

1. Learning reactor, skill guards and ledger.
2. Idle curator.
3. Goal, heartbeat and loop reactor with claim tokens.
4. Cron occurrence ledger with leases.
5. SOUL slot, scan and the frozen prompt.
6. Bounded memory with the provider behaviour.
7. Tool-loop guardrails.
8. Compression contract.
9. Subagent lifecycle.
10. Approval gate, then gateways.

### Not covered

- `persistence/` (the SQLite and FTS5 session store).
- `tools/toolsets.py` and `tools/registry.py`.
- The `approval/` code beyond filenames.
- `agent/tool_executor.py` and the kanban plugin.
- `plugins/memory/*`, `plugins/context_engine/*` and `plugins/delegation/*`.
- The compression summary template text.
- The batch runner and trajectory compressor.
- `session_rules/*` except `automation.py`.
- Gateway adapters and hosted-room code.
- The web, TUI, desktop and ACP apps.
