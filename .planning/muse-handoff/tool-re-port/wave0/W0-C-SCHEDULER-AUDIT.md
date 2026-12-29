# W0-C — Scheduler audit: does `Agent.Scheduler` already do Prime heartbeat?

- **Date:** 2026-12-29. **Mode:** read-only. Current host source read on Texas at
  `/home/administrator/src/repos/Cosmo` (HEAD `6d942c32`); Python-era contract read via
  `git show` at tag `python-build-final-2026-12-23` only. No working-tree changes made.
- **Question (from TRIAGE §4, `cosmo-tool-report-scoping-2026-12-29/TRIAGE.md`):**
  `heartbeat_set` / `heartbeat_list` / `heartbeat_clear` are DEFER, blocked on whether
  `Agent.Scheduler`'s tick re-enters named sessions with a prompt (the Prime heartbeat
  semantics).

## Verdict: SUPERSEDED

The current Elixir scheduler already re-enters a **named, existing session** and
delivers a **stored prompt** into it on an interval — that is exactly the Prime
heartbeat semantics, and the Elixir code itself calls the mechanism a heartbeat.
`heartbeat_*` needs no engine build. The one thing that does not exist is a
model-facing roster tool *named* `heartbeat_*` (see "Surface" below) — that is the
same missing write surface already triaged separately as the `cron_job_create` /
`cron_job_remove` RESTORE (TRIAGE §1), not a scheduler capability gap.

## 1. The Elixir scheduler — job shape

Source: `cosmo_host/lib/cosmo_host/agent/scheduler.ex` (484 lines, read in full).
`CosmoHost.Agent.Scheduler` is a supervised GenServer
(`cosmo_host/lib/cosmo_host/agent/supervisor.ex` lines 28 and 44 start
`Scheduler.Store.Memory` and `Scheduler`).

Its own moduledoc states the semantics up front:

> "Durable schedules of agent sessions: a heartbeat every `n` milliseconds, or once
> at a UTC time… A fired prompt is submitted in lane `continuation`, source `runtime`."

Creation API: `Scheduler.add(session_id, spec, prompt, opts)` where
`spec :: {:every, pos_integer()} | {:at, DateTime.t()}`. `add/4` refuses an unknown
session (`session(session_id)` checks `Agent.status(session_id)` first), an invalid
prompt (non-blank, valid UTF-8, ≤ 16,000 bytes — `@max_prompt`), and an interval
below the minimum (`@min_every_ms 60_000`, overridable via `:agent_schedule_min_ms`).
Caps: `@max_per_session 20` live schedules per session.

The persisted record (`new_schedule/4` in scheduler.ex) is a string-keyed map:

| Field | Meaning |
|---|---|
| `"id"` | `"sch-" <> 16 hex chars` |
| `"session_id"` | the **named target session** (`agt-…`) |
| `"every_ms"` | interval in ms, or `nil` for a one-shot |
| `"next_at"` | next due instant, unix ms |
| `"prompt"` | the prompt text delivered each beat |
| `"tag"` | optional engine-owner tag (used by `Agent.Goals`) |
| `"state"` | `"active"` / `"paused"` / `"done"` |
| `"occurrences"` | last 20 firings: `instant`, `fired_at`, `missed`, `result` |
| `"created_at"` | unix ms |

So a scheduled job carries **a prompt addressed to a named session** — not a
function/module call, not a shell command.

## 2. The store

`CosmoHost.Agent.Scheduler.Store` (same file): keyed records in collection
`"schedules"`. `Store.default()` picks the configured `:agent_store`, else
`Store.Ledger` when the continuum ledger is enabled (each record is a ledger receipt
`rcpt-agentstore-schedules-<id>`, tool `agent.store`, correlation
`agent-store/schedules`), else `Store.Memory` (an Agent process). Delete is a
tombstone put (`%{"deleted" => true}`); `all/1` filters tombstones out. The same
store also persists session goals (the moduledoc: "schedules, goals").

## 3. Tick behaviour — session re-entry, not a fresh session, not a bare task

`arm/1` runs a single timer to the earliest active `next_at` (sleep capped at
`@max_sleep_ms` = 1 h). On `{:timeout, timer, :due}`:

1. **`fire/3` claims before it delivers.** The schedule is persisted with `next_at`
   advanced past the fired instant *before* the prompt is submitted, so an instant
   fires at most once across restarts; instants missed while down collapse into one
   catch-up for the latest (`missed` count recorded). One-shots transition to
   `"done"` (last 10 kept per session, `prune/2`).
2. **`submit/1` re-enters the named session.** For recurring schedules it first
   checks `Agent.status(session_id)` and skips the beat if an input is already
   queued (`{:error, :input_queued}` — comment in source: "A heartbeat does not pile
   up behind an input still queued"). Otherwise `send_prompt/1` calls
   `Agent.submit(session_id, prompt, lane: "continuation", source: "runtime")`.
3. `CosmoHost.Agent.submit/3` (`cosmo_host/lib/cosmo_host/agent.ex` line 43) queues
   an input on the **existing** session id; the `Agent` moduledoc adds that "a
   session that is not running is started again from the journal on first use" —
   i.e. the same named session is resumed from its journal, not replaced by a fresh
   conversation. The outcome (`submitted` / `skipped: …` / `failed: …`) is written
   back onto the occurrence record.

Behavioural tests exist at `cosmo_host/test/agent/scheduler_test.exs`, including
"a one-shot fires once, also across a restart", "missed heartbeats collapse into
one catch-up and no instant repeats", "refuses a short interval and an unknown
session", and "a heartbeat waits while an input is already queued" (test names read
from the file; the test bodies were not re-run for this audit).

Internal consumer proving the path is live in-engine: `Agent.Goals` calls
`Scheduler.add(session_id, {:at, at}, reminder(goal), tag: @tag)`
(`cosmo_host/lib/cosmo_host/agent/goals.ex` line 283) for goal reminders.

## 4. Surfaces that exist today

- **Operator HTTP JSON surface** — `CosmoHostWeb.AgentScheduleController`
  (`cosmo_host/lib/cosmo_host_web/controllers/agent_schedule_controller.ex`),
  routed in `cosmo_host/lib/cosmo_host_web/router.ex` lines 117–121 behind the
  operator bearer: `GET /agent/schedules` (optionally `?session_id=`),
  `POST /agent/schedules` (`session_id`, `prompt`, `every_seconds` 60–31,536,000 or
  `at` ISO-8601 UTC), `DELETE /agent/schedules/:id`, `POST …/:id/pause`,
  `POST …/:id/resume`. This is a full set/list/clear(+pause/resume) surface over
  exactly the heartbeat record shape.
- **KeptTool read** — `cron_jobs_list` (`cosmo_host/lib/cosmo_host/kept_tools.ex`
  line 1249) merges the host reconciler and curator entries with `schedule_jobs()`
  (line 1705): every **active** schedule appears as
  `{"name": "agent-schedule <id>", "schedule": "every <n> s" | "once at <iso>",
  "source": "agent session <session_id>"}`.
- **No roster/agent tool surface:** no schedule/heartbeat tool exists in the agent
  engine's builtin tools (`grep Scheduler` in
  `cosmo_host/lib/cosmo_host/agent/tools/builtin.ex` returns nothing), and
  KeptTools has no schedule write tool. The only programmatic callers of
  `Scheduler.add` are the controller above and `Agent.Goals`.

## 5. The Python-era heartbeat contract (tag `python-build-final-2026-12-23`)

- **Tools** — `omega_prime/tools/heartbeat.py`: `heartbeat_set(session, prompt,
  interval_seconds, due_at?)`, `heartbeat_list()`, `heartbeat_clear(job_id)`.
  Schema description for `heartbeat_set`, verbatim in substance: "Schedule a
  recurring heartbeat that re-enters a named session with a prompt on an interval";
  `session` = "The named session to re-enter", `prompt` = "The prompt delivered
  each beat". Writes required approval; the whole family was gated on config
  `prime.heartbeat.enabled`, **default off** (absent from the roster when disabled).
- **Driver** — `omega_prime/cron/heartbeat.py` (1,012 LOC per TRIAGE): module
  docstring — "Session heartbeat — a cron job kind that re-enters a named session…
  The heartbeat prompt carries the target session name so the runner re-enters that
  session rather than starting a fresh conversation." `schedule_heartbeat(store,
  session, prompt, interval_seconds, due_at)` stores a JobStore job of kind
  `session_heartbeat` with `session` + `prompt` + interval; `tick_heartbeats` runs
  each due job once, serialised, calling `session_runner(job["session"],
  job["prompt"])` — one turn in the named session. A heartbeat **required** a
  positive interval ("a heartbeat with no interval is a single reminder, not a
  heartbeat").
- **Runtime** — `omega_prime/cron/heartbeat_runtime.py` (858 LOC per TRIAGE):
  `HeartbeatRuntime` owns `cron/jobs.json` (file persistence) plus an APScheduler
  `BackgroundScheduler`, with claim/finish bookkeeping per job.

### Contract points the Elixir scheduler would need to match — and does

| Prime heartbeat contract | Elixir `Agent.Scheduler` |
|---|---|
| Job = named session + prompt + interval | Record = `session_id` + `prompt` + `every_ms` ✔ |
| Tick re-enters the named session with the prompt; no fresh conversation | `Agent.submit(session_id, prompt, lane: "continuation", source: "runtime")`; dormant sessions resume from journal ✔ |
| Set / list / clear by job id | `add` / `list` / `remove` (+ `pause` / `resume` / `remove_tagged`) ✔ |
| Durable job store surviving restarts | Ledger-backed `Scheduler.Store` (or memory fallback) ✔ |
| At-most-once per instant; missed beats don't storm | Claim persisted before submit; missed instants collapse to one catch-up ✔ |
| Serialised firing | Single GenServer, one timer, due set fired in `next_at` order ✔ |

### Differences (none of them a missing capability)

1. **Interval floor:** Elixir enforces ≥ 60 s (`:agent_schedule_min_ms`); Python
   accepted any positive interval.
2. **First fire:** Python took an explicit `due_at` (default now); Elixir's
   `{:every, ms}` first fires at now + interval, and a separate `{:at, DateTime}`
   one-shot covers the single-reminder case Python excluded from "heartbeat".
3. **Anti-pileup:** Elixir skips a beat while the session already has queued input;
   no equivalent guard was found in the Python driver's tick (based on the sections
   read above).
4. **Gating/posture:** Python heartbeat was default-off behind
   `prime.heartbeat.enabled`. The Elixir scheduler is always supervised, but its
   write surface is operator-HTTP only — there is no model-facing `heartbeat_*`
   (or any schedule-write) roster tool. Separately, RULING.md for this programme
   records the owner's ruled default that "host-initiated autonomous runs +
   heartbeat stay estate-side" — consistent with no roster surface being built.

## 6. Verdict reasoning

**SUPERSEDED.** The audit question was whether the scheduler's tick re-enters named
sessions with a prompt. It does — by design, in its moduledoc's own words, with the
full set/list/clear lifecycle, durable ledger persistence, at-most-once claiming and
catch-up collapse, plus pause/resume the Python family never had. The Python
drivers' 1,870 LOC (1,012 + 858) bought APScheduler/file-store machinery that OTP +
the continuum ledger replace natively. Nothing in the heartbeat *mechanism* is left
to build.

**Named caveat for the parent seat (not part of the verdict):** if a future wave
wants the *model-facing tool names* `heartbeat_set/list/clear` served to sessions,
that is a thin surface addition over `Scheduler.add/list/remove` — the same class
of work as the already-triaged `cron_job_create` / `cron_job_remove` RESTORE
(TRIAGE §1, ELIXIR) — and it sits against the owner's ruled default that heartbeat
stays estate-side (RULING.md). It is a surface/naming decision, not a scheduler
gap, and this audit does not recommend building it under Wave 0.
