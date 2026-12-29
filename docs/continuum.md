# The Graph Phase Continuum

All governed work in Cosmo is a **graph of nodes**. A node is a unit of work
with a title, an owner and a history. It is always in exactly one of six
phases:

| Phase | Meaning |
| --- | --- |
| `proposed` | Written down, not started |
| `active` | Being worked, under a heartbeat lease naming its holder |
| `gated` | Waiting on a named question someone else must answer |
| `held` | Stopped or blocked, with a reason and the phase it came from |
| `landed` | Done, with evidence. Terminal: nothing leaves it |
| `orphaned` | The executor is gone — the lease lapsed and nobody chose to hold the node |

## The machine

`CosmoHost.Continuum.Machine` (version 1.2.0) is the host's statement of the
machine: six states, fifteen events — `ACTIVATE`, `GATE`, `GATE_APPROVE`,
`GATE_REJECT`, `HOLD`, `BLOCK`, `RESUME`, `REPROPOSE`, `LAND`, `HEARTBEAT`,
`EXPIRE`, `ADOPT`, `STOP`, `TRANSFER`, `REPARENT`. The legal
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

A gate is likewise a question, not a formality: `GATE` records the question
on the node, and the node waits. The machine has no event by which a node
approves its own gate.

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
