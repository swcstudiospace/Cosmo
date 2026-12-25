# Agent engine

`CosmoHost.Agent` runs agent sessions on the host. The proved turn kernel
(`kernel/docs/PROTOCOL.md`, served by the Rust twin) decides what each turn does
next; the session process only carries its effects out, in order.

## Turns are continuum nodes

Each turn is a node `turn-<n>` on graph `agent-<session>`: proposed and
activated when it opens, gated while a call waits for approval, held while the
journal or the model is unavailable, landed with a receipt when it completes.
Rows are journalled before the kernel is told they are durable.

## Model

Muse is the only backend. One model request is one bridge dispatch; at most three
are in flight. A refusal for capacity (in-flight or hourly bound) holds the turn
and retries with backoff — with the bridge's hourly bound, expect long turns to
pace themselves rather than fail.

## Tools and approvals

The built-in tools wrap the served kept tools plus `skill_read`. Read tools run
unasked; execute and external tools wait for the operator, who answers through
the API or the console. Nothing approves itself.

`memory` and `lesson_mint` also wait for the operator, because what they save
reaches later sessions; this includes the writes of a review session, which
stays open until answered. `lead_brief` and `ult_ship_assess` ask first and run
only for a primary session, like the reads they compose.

## Guards

The kernel asks the host's guards before each model request, before each call
and before a turn stops. `:agent_hooks` lists the guard modules
(`CosmoHost.Agent.Hook`); the first deny wins. A guard that crashes denies the
call it was asked about. A denied call's result reads
`not executed: denied — <reason>`.

- Policy: shell and job commands that delete the filesystem root, format disks,
  write raw devices or fork-bomb are denied, as are workspace writes under
  `.git/` or to `.env*`; writes under `.github/` are asked. `:agent_policy` adds
  rules `%{tool: name | :any, arg: key, match: ~r/.../, action: :deny | :ask,
  reason: text}`. A malformed rule list denies every call that is not a read.
- Stall: a call that already returned the same result twice in the turn, or that
  continues an A-B-A-B alternation with identical results, is denied.
- Budget: a turn stops before a model request once `max_turn_tokens`,
  `max_session_tokens` or `max_turn_ms` is exceeded (session options, else
  `:agent_budgets`; unset is unlimited). The turn's detail names the budget.
  Tokens are the provider's count, else estimated at four bytes each. Planning
  an input counts toward the session's total and stops asking the model at
  `max_turn_tokens` or at what is left of `max_session_tokens`. A child session
  gets its parent's own limits.
- Verify: a primary session about to stop after a change it has not looked at
  since is sent back once (`:agent_verify`, default on).
- Open plan: a session about to stop with open plan steps is sent back once.

Neither sends a turn back that has no model call or budget left.

Without an explicit `max_model_calls`, a turn's model calls follow the size of
the request: 8 (low), 32 (medium) or 64 (high). Status shows the effort.

## Plan mode, plans and questions

The operator switches a session between `execute` and `plan`
(`POST .../:id/mode {"mode": "plan"}` or the console toggle). In plan mode only
reads, `plan_write` and `ask_operator` run.

`plan_write` and `plan_read` keep a step list (`pending`, `in_progress`, `done`)
that status and the console show.

`ask_operator` records a question and ends the turn. Answer it with
`POST .../:id/questions/:qid {"answer": "..."}` or on the console; the answer
arrives as a new input. Status lists the unanswered questions.

## Provider outages

Timeouts, unavailability and 5xx refusals hold the turn like capacity, with
exponential backoff, for at most `:agent_outage_max_ms` (30 minutes); then the
turn ends with the provider's error. Status shows `held` and why.

## Workspace and shell tools

Set `COSMO_AGENT_WORKSPACE` (or `:agent_workspace`) to a directory to give
sessions file and shell tools inside it. Unset, or set to `/`, they are absent.

`workspace_read`, `workspace_list` and `workspace_search` run unasked.
`workspace_read` shows numbered lines and the file's sha256 (files up to
256 KiB, 2,000 lines by default). Paths are relative to the workspace; `..`,
symlinks and anything under `.git` are refused, and search skips binaries and
files over 1 MiB. A pattern or glob that backtracks too much is refused.

`workspace_edit` and `workspace_write` wait for the operator. An edit is
`[start, end, text]` with 1-based inclusive lines (`end = start - 1` inserts),
and may only touch lines the session was shown for that hash, as decided by the
kernel's edit check. The file must still have that hash; it is replaced by
rename and keeps its mode. `workspace_write` creates a file (`hash: "absent"`)
or replaces one that was read whole. After a
change or a session restart, read the file again.

`shell` and `job_start` also wait for the operator, and exist only when `bwrap`
(`:agent_bwrap`, else found on `PATH`) can build the jail, and the workspace
does not contain the system temp directory. The jail has the workspace bound
read-write with its top `.git` read-only, made empty when there is none (so
commands cannot commit or plant hooks; a `.git` that is a symlink stops them),
`/usr` read-only, an empty
`/tmp`, no network, a cleared environment. Repositories nested below the root
are writable like other files: do not run git in them on the host without
looking. There is no unsandboxed fallback. `shell` waits for the command
(2 minutes by default, at most 10). `job_start` runs it in the background (1
hour by default, at most 24); `job_wait` returns its status and unread output,
`job_kill` ends it. A session runs at most 8 commands, and each stream keeps its
last 256 KiB, saying how much was dropped. When a background job ends on its
own, the session receives its exit status and output tail as a new input. Jobs
die with a crashed session, a finished child's turn, or the host.

## Restarts

Sessions are temporary processes. A crashed one is revived from its journal
after a backoff, with the options it was opened with; after five crashes in a row
it stays stopped until something calls it. At boot, sessions with unfinished work
resume with only the tools they were granted.

A call that was waiting for approval cannot be asked about again: it is reported
as not run, and the session gets one input naming it, so the model can repeat it
and the operator is asked again. An input that was being planned starts without
its plan.

## Learning

Every primary turn is an episode in the learning continuum, so the existing
session review drafts lessons and forge proposals behind the forge's gates.
Every tenth primary turn a review session (tools: `memory`, `lesson_mint`; six
model calls) saves what will matter later. Two bounded note stores, `user` and
`memory`, are shown to the model as data, each entry labelled with the session
that wrote it; secrets and instruction-like text are refused.

## Between turns

- Schedules: a heartbeat (at least a minute apart) or a one-shot per session,
  each instant firing at most once.
- Goals: after each completed turn the model judges the goal and continues,
  waits or stops, within a turn budget.
- Curator: weekly, opens the forge's retire gate for artefacts that measure
  badly or have gone unused for 90 days; only the operator retires.
- Compaction: past 40,000 bytes the older transcript is summarised; the latest
  input is never dropped.

## Delegation and search

`delegate` runs a task in a child session and returns its reply: two levels deep,
four per parent, never more tools than the parent and never `memory`,
`lesson_mint` or `ask_operator`. `session_search` finds past
inputs, replies and summaries. Idle sessions stop after ten minutes and are
revived by the next call.

## Planning, words and traces

An operator input with a `#word`, or starting `/ultrathink`, is planned before
its turn starts; status shows `planning`, and later operator follow-ups wait
behind it. The host model answers the Ultrathink connection's planning
prompts and the plan is appended to the input as `<ultrathink_plan>`. Planning
is bounded by `:agent_planning_timeout_ms` (15 minutes) and
`:agent_planning_max_prompts` (60); a bound keeps only the accepted uplift,
labelled incomplete, and a failure starts the turn without a plan.

Registered Magic Words in an operator input are appended as `loaded_word`
sections: spelling, capability, governed clause and, when the capability names a
carried skill, its description. If the registry cannot be read they are skipped.

`GET /agent/sessions/:id/trace` returns the session's spans (turns, model
requests, tool calls, journal writes) from the last 2,000 the host keeps in
memory; `/console/telemetry` shows the newest ones. A restart clears them.

## Superposition

`superpose {task, candidates?, context?}` answers one task three to nine ways
(three by default). Each candidate is a child session with its own approach
(direct, robust, contrarian, evidence, complete, minimal, first-principles,
user, adversarial), and a judge child with no tools scores each on Truth, Beauty
and Power from 0 to 10. A candidate that fails Truth, scores below 5 on it, or
is not scored cannot win. The result is the winner's answer, the scores and a
shortened archive of the others; if none survives it says there is no winner.
Children run under `delegate`'s limits: two levels deep and at most four
running. A candidate gets only the parent's `read` tools, so it cannot change
anything or open children of its own. Each may run for 30 minutes.

## Readiness and metrics

`GET /ready` needs no token and returns `{ready, checks}` for
`agent_supervisor`, `ledger`, `nats_flow` and `connections`, each `ok`, `down` or
`disabled`; it answers 503 while any is `down`. The checks run side by side, at
most two seconds each, and the report is reused for one second.

`GET /metrics` needs the operator token (`Authorization: Bearer`) and returns
Prometheus text: `cosmo_agent_sessions_running`, `cosmo_agent_turns_total{reason}`,
`cosmo_agent_tool_calls_total{outcome}`,
`cosmo_agent_model_requests_total{outcome}`, `cosmo_dispatch_in_flight` (no
sample when the ledger is off or unreachable), `cosmo_beam_memory_bytes` and
`cosmo_beam_processes`. Counters start at zero with the host.

## Operator surface

Behind the operator token: `POST /agent/sessions`, `GET /agent/sessions[/:id]`,
`GET .../:id/transcript`, `POST .../:id/input`,
`POST .../:id/approvals/:call_id`, `POST .../:id/cancel`,
`POST .../:id/mode`, `POST .../:id/questions/:qid`, and the console page
`/console/agents`. Schedules and goals: `GET|POST /agent/schedules`,
`DELETE /agent/schedules/:id`, `POST .../:id/pause|resume`, and
`PUT|GET|DELETE /agent/sessions/:id/goal`.

## Configuration (`:cosmo_host`)

`:agent_provider`, `:agent_tools`, `:agent_backoff_ms`, `:agent_revive_ms`,
`:agent_muse_window_ms` (default 30 minutes), `:agent_muse_poll_ms`,
`:agent_learning`, `:agent_review_every` (10), `:agent_compact_bytes`,
`:agent_idle_stop_ms`, `:agent_hooks`, `:agent_policy`, `:agent_budgets`,
`:agent_verify`, `:agent_outage_max_ms`, `:agent_planning_timeout_ms`,
`:agent_planning_max_prompts`.
