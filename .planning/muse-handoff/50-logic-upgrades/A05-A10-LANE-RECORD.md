# Lane a5 — A-05 + A-10 build record — 2026-12-31

Authority: owner Unblock stamp, main chat 2026-12-31 16:09 AEDT (options
widget widget-df6fa77bc47c), lane a5 scratch clone only
(`/data/administrator/scratch/50upgrades-a5/Cosmo`, branch
`feat/a-series-a05-a10-goal-driver-cron`). Clone verified before building:
clean, branch at 956cacfd, rebased onto origin/main ca225370.

## A-05 — Goal continuation driver: BUILT

Finding first: `CosmoHost.Agent.Goals` already continues a goal session
across turns (judge verdict per completed turn, reminders/waits via the
scheduler, goal state persisted in the scheduler store) — the census gap
G-5 predates the v27 waves that landed it. What the register's build
shape specified and the host did not have is the continuum-native form.

Built: `CosmoHost.Agent.GoalDriver` (`agent/goal_driver.ex`). Each goal
is a continuum node; every lifecycle transition is a `goal_phase` record
appended to the session journal (append-only; the journal is the
persistence). The current phase is derived by folding the records
through the continuum transition table (proposed → active → gated/held →
landed; resume returns to the phase held from; repropose is the only way
back from held; landed is terminal). `land` refuses without evidence —
the landing record carries the judge verdict and turn. `needs_user`
moves the node to `gated` with the verdict reason as the gate question;
the driver exposes no `gate_approve` path — gates are answered by the
operator (via Goals set/clear), never self-approved. One transition per
lifecycle event, no loop construct. `Goals` calls in at set (propose +
activate under the goal's epoch), at every stop (done → land, blocked →
hold, needs_user → gate, paused/budget_exhausted → hold) and at clear
(hold, when the node can still be held); driver failures are logged and
never reach the goal itself. A goal stored before the driver existed is
bound on its closing transition so the record is complete.

Tests: `test/agent/goal_driver_test.exs` — table law (incl. evidence
refusal and held-from resume), fold derivation with epoch reset, and
journal-backed bound/gate/hold/resume/land walks, stale-epoch refusal,
new-epoch rebind of a landed node.

## A-10 — Cron missed-run catch-up + run incidents: VERIFIED, gap BUILT

Verify-then-build, per the item. Read in `CosmoHost.Agent.Scheduler`
(jobs.ex is the shell-job runner, not cron):

- Missed-run catch-up EXISTS and was not rebuilt: interval schedules
  collapse missed instants into one claim for the latest (missed count
  on the occurrence); cron schedules carry `catch_up` `:latest`
  (default) / `:skip` / `:all`. Claims are durable before submission —
  an instant fires at most once across restarts.
- Per-job incident records were ABSENT: failures only incremented a
  counter on the schedule and emitted telemetry; nothing durable or
  queryable recorded a collapsed catch-up, a pause at the failure
  limit, or a terminal failure.

Built: `CosmoHost.Agent.Scheduler.Incidents` (`agent/scheduler/incidents.ex`)
— incident records in the scheduler store (`incidents` collection, one
record per job, newest last, capped at 50). Kinds: `missed_catch_up`
(recorded once per claim, with the collapsed count — never a record
storm), `failure`, `paused`, `failed`. Wired at the two points that
know: `claim_occurrence` (missed > 0) and `record_result` (failure
outcomes; `:input_queued` skips are not failures). Recording is
best-effort: a store failure is logged, never stops a schedule.
Queryable via `Incidents.list/2` and `Incidents.for_session/2`.

Tests: `test/agent/scheduler_incidents_test.exs` — per-job record and
read-back, per-session gathering, the cap, best-effort note.

## Verification

- `mix compile --warnings-as-errors` clean; `mix format` applied.
- Targeted suites: goal_driver + scheduler_incidents + goals +
  gates_scheduler — 37/37 passed.
- Full `test/agent/`: branch 536/769 passed, 233 failed; pristine
  origin/main ca225370 in a clean clone: 522/755 passed, 233 failed —
  the identical failure count. The 233 are the standing load/baseline
  failures on main itself (membership varies run to run, per
  QUA-GATES-BATTERY-DISPOSITION-2026-12-31.md), not regressions of
  this lane; no failing module touches goals, the scheduler, the
  driver or incidents.
- Leverage pass (custom.cosmo helper, receipts in the programme
  folder): `qua_gates_run` — cargo legs all exit 0 (executor green
  this run); mix_test exit 124 (the suite outruns the gate's 420s
  cap; 1 sampled failure, Continuum.FlowTest, a disposition-named
  baseline member); overall ok:false on the mix leg, recorded as
  achieved, no pass claimed for it. Roster read-back: 138 tools;
  `lead_brief` answered live. Receipts:
  `qua-gates-a5-lane-2026-12-31.json`, `roster-a5-lane-2026-12-31.json`
  in ~/workspace/programmes/cosmo-50-logic-upgrades-resumption-2026-12-30/.

## Landing

PR + merge + canonical reconcile + registry/tracked/Space write-backs
are recorded in the programme folder's lane record
(LANE-A5-RECORD-2026-12-31.md) once executed; the register markings in
this file's REGISTER.md are updated by the markings commit after merge,
as with PR #481.
