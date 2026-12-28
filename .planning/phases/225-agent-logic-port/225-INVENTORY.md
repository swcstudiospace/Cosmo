# Phase 225.1: agent-logic porting inventory (ALP-01)

The W1 19-row porting table is not in this repository (it is on the Muse VM), so
these rows are rebuilt from a source census. Paths without a repo prefix are
under `cosmo_host/`.

## Sources and licences

| Source | Where | Licence | Rule |
| --- | --- | --- | --- |
| hermes-agent | `../hermes-agent` (`110042b2e12`) | MIT, Nous Research | ideas or code, with notice |
| prime-agent | `../prime-agent` (`1e2bfc6b2`) | MIT, Prime Intellect | ideas or code, with notice |
| oh-my-pi | agent source not on this host; `../kanbanos/.reference/oh-my-pi` holds `ai` and `catalog` only | MIT | ideas only here |
| evot | `../evot` (`cebe8a5e`) | no licence text; README and crate manifest disagree | patterns only, no code (ALP-03) |

Rows marked `omp*` rest on the v23 port record and on harness behaviour, not on a
reading of omp agent source.

## Landed by

| Tag | PR | Commit |
| --- | --- | --- |
| P207 kernel | #233 | `241244a2` |
| P208 engine | #237 | `8baf4023` |
| P209 improvement | #242 | `8127a6b2` |
| superpose | #266 | `b9753a27` |
| workspace, shell, jobs | #267 | `1c9210de` |
| hooks, plan, questions, preparation, tracing | #268 | `414519ff` |
| v24 212 / 213 / 214 | #296 / #294 / #295 | `fb7658f0` / `d2ba7663` / `2e6478a9` |
| v24 215-216 / 219 / 217-218 | #319 / #320 / #321 | `3488f59b` / `3ae1fa0c` / `92359bcc` |
| v25 verified calls | phases 220-223 | `282a6797` |

## Rows

| Row | Behaviour | Source | Disposition | Evidence or reason |
| --- | --- | --- | --- | --- |
| R01 | Proved turn state machine, steering lanes, interrupt of reads | all four | landed P207, P208 | `native/cosmo_kernel/src/turn/mod.rs`, `lib/cosmo_host/agent/session.ex` |
| R02 | Adjacent read-only calls run together, others alone, results in call order | evot `runner/tool_exec.rs`, hermes | landed P207 | `turn/mod.rs` `Machine::run` |
| R03 | A reply cut for length runs none of its calls; empty replies are nudged a bounded number of times | evot `runner/tool_plan.rs` | landed P207, #296 | `turn/mod.rs` `Machine::reply` (`ReplyCut`, `MAX_NUDGES`) |
| R04 | Hook pipeline: before model, before tool, before stop | evot `runner/hooks.rs`, omp* | landed #268 | `agent/hooks.ex` |
| R05 | Repeated-call and A-B-A-B loop guard | hermes `agent/tool_guardrails.py`, evot `doom_loop.rs` | landed #268 | `agent/guards/stall.ex` |
| R06 | Token and time budgets, model-call limit by effort | hermes `agent/iteration_budget.py` | landed #268 | `guards/budget.ex`, `agent/effort.ex`. `max_turn_ms` stays wall clock and is unset by default |
| R07 | Verify-before-stop and open-plan nudge | evot `incomplete_steps_guard.rs` | landed #268 | `guards/verify.ex`, `guards/plan_open.ex` |
| R08 | Capacity and outage backoff, bounded | prime `session_engine/auto_retry`, hermes, evot `retry.rs` | landed P208 | `session.ex` `model_failed/2`, `park/2` |
| R09 | Provider failover and credential pool | prime, hermes | refused | one provider (the Muse bridge); v26 228 keeps provider and retry window unchanged |
| R10 | Approvals, operator rules, dangerous-command policy | hermes `approval/*`, omp* | landed #319, #268 | `agent/policy.ex`, `agent/policy/rules.ex` |
| R11 | Plan mode, plan list, operator questions | omp*, hermes | landed #268 | `tools/plan.ex`, `tools/ask.ex`, `guards/plan_mode.ex` |
| R12 | Durable journal, crash recovery, warden | evot transcript store, prime | landed #294, #319 | `agent/journal/file.ex`, `agent/recovery.ex`, `agent/warden.ex` |
| R13 | Edit safety: read-before-edit, compare-and-swap, per-file serialisation | omp* hashline, evot `edit.rs` | landed #267, #321 | `agent/workspace.ex`, `agent/shown.ex` |
| R14 | Tiered fuzzy edit matching | evot `tools/file/edit.rs` | refused | conflicts with the proved line-and-hash edit check |
| R15 | Jailed shell and background jobs with completion notice | hermes `tools/process_registry.py`, evot `tools/process/` | landed #267, #295 | `agent/jobs.ex`, `tools/shell.ex` |
| R16 | One microVM guest per session | wanda | landed #320 | `agent/guests/` |
| R17 | Compaction keeps call with result and a stable prefix | hermes `context_compressor.py`, prime `compaction.rs`, evot | landed #321 | `agent/compaction.ex` |
| R18 | Search of what left the context; search across sessions | evot `search_transcript`, hermes | landed #321, P209 | `agent/history.ex`, `tools/session_search.ex` |
| R19 | Post-turn learning review on a cadence | hermes `agent/background_review.py`, prime `refinement/` | landed P209 | `agent/learning.ex` |
| R20 | Curator of unused or poor artefacts, never deleting | hermes `agent/curator.py` | landed P209 | `agent/curator.ex` |
| R21 | In-place skill editing with a content-addressed rollback ledger | hermes `tools/skill_ledger.py` | refused | the agent cannot edit skills: forge output is quarantined and gated (#262), carried skills are generated |
| R22 | Bounded user and environment notes with injection and secret refusal | hermes `tools/memory_tool_store.py` | landed P209, #270 | `agent/memory.ex` |
| R23 | Heartbeat and one-shot schedules, missed instants collapse to one | hermes `cron/`, prime `cron/`, `rlm-heartbeat` | landed P209 | `agent/scheduler.ex` |
| R24 | Standing goals with a judge and a turn budget | hermes `goals/`, prime `goals.rs` | landed P209 | `agent/goals.ex` |
| R25 | Child agents with bounded depth and count; judged fan-out | hermes `delegate_task`, prime `factory`, evot subagents | landed P209, #266 | `tools/delegate.ex`, `tools/superpose.ex` |
| R26 | Background delegation, parent steering, agent-to-agent messages | hermes lifecycle API, prime `agent-message`, omp* | refused | `delegate` waits for its child (`agent/tools/delegate.ex:142-143`); `superpose` and background jobs cover the need for parallel work |
| R27 | System identity file in the prompt | hermes `SOUL.md` | landed #232 | `lib/cosmo_host/soul.ex`, `agent/provider/prompt.ex` (compiled in, so no runtime scan is needed) |
| R28 | Loading workspace instruction files (AGENTS.md) into the prompt | hermes `agent/context_file_sources.py`, prime, omp* | refused | new injection surface in the system prompt; the agent can read the file with `workspace_read` |
| R29 | **Secrets in tool output are redacted before they are journalled or sent to the model** | hermes `agent/redact*.py`, evot `app/privacy/`, omp* | **open** (plan 225-01) | `session.ex` `finish_call` journals raw output; `jobs.ex` `slice/3` and `workspace.ex` `read/4` and `match_lines/3` cut it before that; `jobs.ex` `notify/1` submits it; the only scanners detect (`kept_tools.ex` `scan_content`, `memory.ex` `refusal/1`) |
| R30 | Full spill of oversized tool output to disk | evot `spill/`, omp* | refused | workspace reads page, job streams keep a ring, results are capped at 64 KiB by the delivery relation (`agent/frame.ex`) |
| R31 | Reversible masking of secrets at the provider boundary | evot `privacy/vault.rs` | refused | restoring values would put model-chosen placeholders into tool arguments the verifier compares byte for byte; R29 is one-way |
| R32 | Repair or coercion of malformed tool calls | evot `json_repair.rs`, `tools/validation.rs` | refused | guessed arguments break exact-argument verification; a bad call is reported to the model |
| R33 | Workspace checkpoints and rewind | hermes `tools/checkpoint_manager.py`, omp* | refused | writes need approval, are compare-and-swap, and the workspace is under git |
| R34 | Generic MCP client, web search and fetch tools | prime `mcp/`, `websearch`, hermes `tools/web_tools.py` | refused | the served action surface is bounded by design and the shell jail has no network |
| R35 | Token-stream rules, language server, eval kernels | omp*, prime runtime | refused | the Muse provider is not streaming, and there is no code-intelligence requirement |
| R36 | Messaging gateways, TUI, HTML export, image input | hermes gateway, prime `pa-tui`, `attach-image` | refused | not agent logic of this host; LiveView is the surface and the provider is text only |
| R37 | Request words, pre-turn planning, tracing spans | omp* | landed #268 | `agent/words.ex`, `agent/preparation.ex`, `agent/planning.ex` |
| R38 | Untrusted tool output fenced as data against prompt injection | hermes `agent/tool_dispatch_helpers.py:624-634` | refused | hermes fences web and MCP results; there are no web or MCP tools here (R34). Job notices, which arrive as inputs, are already fenced (`agent/jobs.ex:782`) |
| R39 | Reads of credential files blocked by name | hermes `agent/file_safety.py:601` | refused | workspace paths cannot leave the root (`agent/workspace.ex` `resolve/1`) and R29 masks known shapes in what is read. hermes calls its block no security boundary (`file_safety.py:3-5`); `agent/policy.ex:67-68` keeps denying `.env*` writes |

Open rows: R29 only. A refusal can be reversed by an owner ruling.
