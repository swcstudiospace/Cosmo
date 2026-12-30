# The Graph Phase Continuum

All governed work in Cosmo is a **graph of nodes**. A node is a unit of work
with a title, an owner and a history. It is always in exactly one of seven
phases:

| Phase | Meaning |
| --- | --- |
| `proposed` | Written down, not started |
| `active` | Being worked, under a heartbeat lease naming its holder |
| `gated` | Waiting on a named question someone else must answer |
| `held` | Stopped or blocked, with a reason and the phase it came from |
| `landed` | Done, with evidence. Terminal: nothing leaves it |
| `orphaned` | The executor is gone — the lease lapsed and nobody chose to hold the node |
| `dormant` | Intentionally idle and armed — a named wake condition and a check-in cadence are recorded. Never read as running, never as stopped |

## The machine

`CosmoHost.Continuum.Machine` (version 1.3.0) is the host's statement of the
machine: seven states, eighteen events — `ACTIVATE`, `GATE`, `GATE_APPROVE`,
`GATE_REJECT`, `HOLD`, `BLOCK`, `RESUME`, `REPROPOSE`, `LAND`, `HEARTBEAT`,
`EXPIRE`, `ADOPT`, `STOP`, `TRANSFER`, `REPARENT`, `DORMANT`, `WAKE`,
`CHECKIN`. The legal
transitions are:

| From | Event | To |
| --- | --- | --- |
| proposed | `ACTIVATE` | active |
| active | `GATE` | gated |
| active | `LAND` | landed |
| active | `HOLD` or `BLOCK` | held |
| gated | `GATE_APPROVE` | active |
| gated | `GATE_REJECT` | held |
| gated | `HOLD` or `BLOCK` | held |
| held | `RESUME` | the phase it was held from |
| held | `REPROPOSE` | proposed |
| active | `HEARTBEAT` | active (lease renewal by the named holder) |
| active | `EXPIRE` | orphaned (the lease lapsed) |
| orphaned | `ADOPT` | active (new holder, fresh lease) |
| orphaned | `STOP` | held, with reason |
| proposed / active / gated | `STOP` | held, with reason (the reaper's close) |
| orphaned | `HOLD` or `BLOCK` | held |
| active / gated | `TRANSFER` | the same phase (recorded succession) |
| proposed / active / gated / orphaned | `REPARENT` | the same phase (recorded parent change) |
| proposed / active | `DORMANT` | dormant (only with a named wake condition and a check-in cadence) |
| dormant | `CHECKIN` | dormant (the cadence window renews) |
| dormant | `WAKE` | the phase it slept from (active re-issues the lease) |
| dormant | `EXPIRE` | orphaned (the check-in cadence lapsed) |
| dormant | `HOLD` or `BLOCK` | held |
| dormant | `STOP` | held, with reason |
| dormant | `REPARENT` | dormant (recorded parent change) |

No other transition exists. Whether a transition is legal is computed by the
native layer — `CosmoHost.Native.phase_step`, the Rust twin of the kernel's
`phase` programme (see [The Rattle kernel](kernel.md)) — not by the Elixir
machine itself. A refused transition changes nothing and is never mirrored
to the ledger or the flow.

`BLOCK` is a hold with kind *blocked*: a held state, never a terminal one.

## Leases, orphaning and the reaper (1.2.0)

`ACTIVATE` issues a **heartbeat lease** naming the holder, with an SLA
declared per node at ACTIVATE for long operations (default 2 h). The holder
renews by `HEARTBEAT`; only the named holder may. When the lease lapses the
supervised sweeper fires `EXPIRE` and the node becomes `orphaned` — visibly,
on the ledger and every surface that reads it, never as still-running. From
orphaned, `ADOPT` seats a new holder (recorded, fresh lease) or `STOP` holds
the node with a reason. A continuation takes a live node only by `TRANSFER`
(old holder, new holder, reason); a second live claim is refused with the
holder named. A node with live children cannot `LAND` until they are
reparented (`REPARENT`, or `reparentTo` on the LAND itself).

Agent/runtime records carry a **terminal TTL** of 7 days without activity.
The reaper (`CosmoHost.Continuum.Reaper`) may close a stale record
cross-scope — its close is a `STOP` transition whose ledger row is the
evidence. A close is never a delete: the record and its history remain.

## Evidence-guarded landing

`LAND` is guarded twice. In the machine itself, an empty evidence reference
never lands. Before the driver ever sends the event, it adds the second
layer: the reference must resolve in the ledger to something that happened —
a test run, a build, an observed response. A statement that something works
is not evidence.

The guard has no bypass (W2): the node's unmirrored `send_event` path, which
never reaches the driver, applies the same ledger resolution itself before
the machine sees a `LAND` — and refuses a `RESUME` on a budget-held node
identically to the driver, so the budget's only-return rule holds on every
path. Missing and unresolvable references are both
refused, and a refusal changes nothing.

## Attempt budgets, sticky held and closure (W2)

A step that keeps failing identically must not spin. `CosmoHost.Continuum.Attempts`
records every failed attempt of a step against a node as a ledger receipt,
keyed by a **failure fingerprint** — step + error, never step alone (the same
construction the Muse-side layers use, so one failure names one fingerprint
estate-wide). At the budget (default 25 identical failures) the node is forced
into `held` through the driver, with the fingerprint in the recorded reason.
A budget hold returns only via `REPROPOSE` with a changed approach: the
driver refuses `RESUME` on it, and the counters are ledger history that is
never cleared — a "changed approach" that reproduces the identical
fingerprint re-holds on its next failure.

`held` and `landed` are **sticky**: terminal against every writer. The
ledger's snapshot write — the one chokepoint every projection passes
through — refuses any write that would mutate a terminal node
(`Ledger.terminal_write_check/2`): only the identical resave, or for a held
node a continuation whose appended records stand in the ledger as transition
rows — the host's own recorded `RESUME`/`REPROPOSE`, never a locally
fabricated extension — is accepted. Writers
that meet a held or landed node skip it entirely; the attempt recorder does
the same (`{:skipped, state}`, nothing incremented), so a drain that keeps
meeting a held node cannot move its counters.

Each node's phase has exactly one writer of record — this host, through the
driver. Everything else is a projection (snapshot, flow, board) that must
converge within one reconcile cycle; the reconciler reports divergence as a
held graph instead of silently picking a winner. The **closure invariant**
completes the picture: a parent whose children are all landed must land on
their evidence or hold with a reason within one cycle.
`CosmoHost.Continuum.Closure`, run by the sweeper beside the lease and
reaper legs, lands an active parent on a seeded closure receipt naming
every child and its evidence ref (or holds it, with the refusal recorded,
when the LAND is refused), and holds a proposed or orphaned parent with
the closure reason.

A gate is likewise a question, not a formality: `GATE` records the question
on the node, and the node waits. The machine has no event by which a node
approves its own gate.

## Dormancy and gates that can die (1.3.0, W3)

**Dormancy (EC-7).** Some work is idle *by design*: a waiter armed for a
load window, a paper-run between its daily sessions. Before 1.3.0 that
idleness was recorded as absence of activity — the same signature as a
dead executor, so a census could not tell the two apart and had to leave
both alone. A node may now enter `dormant` (`CosmoHost.Continuum.Dormancy`),
but only as a claim with evidence: `DORMANT` names a **wake condition**
and a **check-in cadence** (default 24 h, declared per node, clamped to
1 s..30 days), and optionally the **monitor** — a hook or cron whose
existence is the heartbeat — that checks in on the node's behalf. The
machine refuses a `DORMANT` that names no wake condition, exactly as it
refuses a `LAND` without evidence. `CHECKIN` renews the cadence window;
`WAKE` — driven by whatever judged the wake condition fired — returns
the node to the phase it slept from (to `active` with a fresh lease
under its recorded holder, or to `proposed`). A dormant node whose
cadence lapses is orphaned by the sweeper's dormancy leg with the same
`EXPIRE` as a lapsed lease: dormancy without its heartbeat is death,
and the record says so. Dormant is displayed as dormant on every host
surface — the console's state list, badge and detail line carry it
with its wake condition — never as running, never as stopped. The
reaper does not close dormant records (their silence is explained by
the cadence; the dormancy leg owns them), and closure judges a dormant
parent when it wakes, not while it sleeps.

**Gates that can die (EC-4).** A `GATE` record is now the whole gate:
question, **owner** (default: the node's owner), **expiry** and
**subject** — the node the gate is about, when it is about one. The
sweeper's gate leg (`CosmoHost.Continuum.Gates`) gives gates their two
deaths. When the subject has landed, or its graph has been retired in
the ledger's retirement journal, the gate auto-transitions to `held`
by `STOP` with the reason **"gate subject gone"**, naming the subject
and its fate — the owner's disposition item, on the board, instead of
a question nobody can answer standing forever. And a gate past its
declared expiry **re-surfaces exactly once** as a Decision: a ledger
receipt under a deterministic id (over the gate node and its GATE
seq), whose detail carries the question, owner, expiry and subject.
The receipt's existence is the already-surfaced mark — however many
ticks pass, the gate re-surfaces once; a gate answered and re-asked is
a new GATE record and re-surfaces under a new id when *it* expires.
Expiry escalates the question; it never answers it. No host surface
renders `gated` as running: the board carries gated rows as gated, and
the console renders the state with its question, expiry and subject.

## The driver, the ledger, the flow

The machine is pure. Around it:

- **The driver** (`CosmoHost.Continuum.Driver`) applies events to nodes,
  enforcing the ledger-resolution layer of the LAND guard.
- **The ledger** (`CosmoHost.Continuum.Ledger`) persists graphs, transitions,
  snapshots and receipts to Databend — see [The dataplane](dataplane.md).
  A node's current state is also kept as a snapshot in the XState
  persisted-snapshot shape, so the machine's state is portable.
- **The flow** (`CosmoHost.Continuum.Flow`) publishes committed transitions
  to JetStream after the ledger write, so other consumers see the same
  history the ledger holds.
- **The reconciler** (`CosmoHost.Continuum.Reconciler`) compares the ledger,
  the flow and the host's snapshots and reports divergence as a held graph,
  with the discrepancy named — divergence is surfaced, never silently
  repaired.

Because the record is append-only and complete, a node can be continued by
another session or agent from the record alone: the history is the handoff.

## Queue waits and the load gate (W5)

The Texas concurrency governor's queue is a continuum surface too, and
since W5 it is made of nodes. A governor wait is a node-shaped record
in the governor's own state — phase, named holder, a lease the waiting
seat renews by heartbeat, a dedupe key of `(programme, wave)`, and a
terminal check: a wait whose programme or wave has stopped or landed,
whose lease has lapsed, or which duplicates a live wait's dedupe key
expires immediately, as a recorded transition into an archive, never
a delete. The records live governor-side rather than in this host on
purpose: the gate guards access to the host, so its own state cannot
depend on the host being up.

The load gate is likewise a node, and its threshold is
baseline-relative. The gate publishes, in every snapshot, the measured
always-on service baseline, the current load, the headroom over that
baseline, and the time since the window last opened; its open/held
state is its phase. A gate whose threshold is an absolute constant
calibrated below the service baseline is a hold with no exit — the
census specimen (EC-6) that starved real lanes while reading as
patience.
