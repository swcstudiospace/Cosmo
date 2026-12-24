# The Graph Phase Continuum

The Graph Phase Continuum is Cosmo's state model and design
pattern: a persisted, **append-only graph of phases**. The defining
inversion is that **the state moves through the continuum; the
continuum does not move**. Work is not a loop that iterates — it is
a set of nodes whose phase state advances through a fixed kernel
vocabulary, with every transition written to a ledger and a flow
before it is considered to have happened.

![Graph Phase Continuum phase graph: five states (proposed, active, gated, held, landed) and the nine events on their transitions — ACTIVATE, GATE, GATE_APPROVE, GATE_REJECT, HOLD, BLOCK, RESUME, REPROPOSE and the evidence-guarded LAND; landed is the only terminal state](assets/graph-phase-continuum-phase-graph.png)

*Phase-graph render. SVG source: [assets/graph-phase-continuum-phase-graph.svg](assets/graph-phase-continuum-phase-graph.svg).*

[![State-movement video poster — the phase-graph render: five states (proposed, active, gated, held, landed); the continuum stays static while one work-item token's state moves through it](assets/graph-phase-continuum-phase-graph.png)](assets/graph-phase-continuum-state-movement.mp4)

*Video: [assets/graph-phase-continuum-state-movement.mp4](assets/graph-phase-continuum-state-movement.mp4) — MP4 (H.264), 1920×1080, 24 fps, 27 s, no audio. Click the poster to open the file view. The token travels proposed → active → gated → (GATE_APPROVE) → active → held → (RESUME, recorded origin) → active → landed, with each event label appearing as its transition fires. Rendered with Blender (EEVEE) from the committed scene script [assets/video-src/graph-phase-continuum-state-movement.py](assets/video-src/graph-phase-continuum-state-movement.py).*

## Provenance and versions

The implementation in `cosmo_host/lib/cosmo_host/continuum/` is a
semantic port of the estate kernel's XState machine
(`@continuum/kernel`): identical states, events, guards,
history-record shapes and context updates, so the record this host
writes is indistinguishable from the reference implementation's.

| Artefact | Version (in code) |
|---|---|
| Kernel SPEC | 1.0.0 (`CosmoHost.Continuum.kernel_version/0`) |
| Phase machine | 1.1.0 (`CosmoHost.Continuum.Machine.version/0`) |

## The machine

`CosmoHost.Continuum.Machine` is the phase machine as a pure Elixir
value. As read in `cosmo_host/lib/cosmo_host/continuum/machine.ex`
(the five-states/nine-events vocabulary is asserted by
`cosmo_host/test/continuum/machine_test.exs` — "vocabulary is exactly
the kernel's: five states, nine events, machine 1.1.0"; that test was
not re-run for this PR, so treat the claim as unverified from the PR
alone):

**Five states** — `landed` is the only terminal state; no event
exits it:

| State | Meaning |
|---|---|
| `proposed` | A node exists and has been proposed; not yet active |
| `active` | Work is underway |
| `gated` | Work waits on a gate question (`gateQuestion` in context) |
| `held` | Work is held — including blocked (a hold with kind blocked); never terminal |
| `landed` | Work has landed on resolving evidence. Terminal |

**Nine events:**

| Event | Transition |
|---|---|
| `ACTIVATE` | `proposed → active` |
| `GATE` | `active → gated` (records the gate question) |
| `GATE_APPROVE` | `gated → active` (clears the gate question) |
| `GATE_REJECT` | `gated → held` (origin `gated`; the gate was answered, so the question is cleared) |
| `HOLD` | `active`/`gated → held` (records the origin state) |
| `BLOCK` | `active`/`gated → held` — a hold with kind blocked |
| `RESUME` | `held →` the recorded origin state only (a node held out of a gate returns to its gate, question preserved) |
| `REPROPOSE` | `held → proposed` — the only backward edge |
| `LAND` | `active → landed`, evidence-guarded (below) |

Semantics that are load-bearing:

- **Holds record their origin.** `RESUME` returns to the recorded
  origin only — there is no resume-to-anywhere.
- **Blocked is a hold, not a death.** `BLOCK` enters `held` with
  kind blocked; a held node can be resumed or reproposed.
- **Landing is evidence-guarded in the machine itself** (layer 1):
  an empty `evidenceRef` never lands. The driver adds layer 2 —
  the ref must resolve in the ledger — before the event is sent.
- **A refusal changes nothing and is never mirrored.** An illegal
  transition for the current state, or a failed LAND guard, returns
  `:refused`; history does not grow.
- The context is string-keyed, so a node's persisted snapshot has
  exactly the XState persisted-snapshot shape the kernel ledger
  carries.

## The modules as implemented

| Module | Path | Role |
|---|---|---|
| `CosmoHost.Continuum` | `continuum.ex` | Facade: kernel/machine versions, graph id derivation (`<graph>/<node>`), the ledger timestamp format |
| `CosmoHost.Continuum.Machine` | `continuum/machine.ex` | The pure phase machine (above) |
| `CosmoHost.Continuum.Node` | `continuum/node.ex` | One OTP process per node (`CosmoHost.Continuum.NodeSupervisor`, a DynamicSupervisor; registered in `CosmoHost.Continuum.Registry`). The process owns its machine and nothing else; the ledger snapshot is the restore truth — a restarted node adopts the ledger's snapshot whenever it is newer |
| `CosmoHost.Continuum.Driver` | `continuum/driver.ex` | The SPEC §6 discipline that turns transitions into record (below) |
| `CosmoHost.Continuum.Ledger` | `continuum/ledger.ex` | Databend binding: the `continuum_*` tables |
| `CosmoHost.Continuum.Flow` | `continuum/flow.ex` | JetStream binding: publishes to `continuum.machine.<node_id>` on stream `CONTINUUM_MACHINES` |
| `CosmoHost.Continuum.Reconciler` | `continuum/reconciler.ex` | Proves the three records agree (below) |

One writer per node: the owning host drives a node through the
Driver, which serialises through the node's process.

## The driver discipline (SPEC §6)

For each transition, in order:

1. For `LAND`, resolve the evidence ref in the ledger **before**
   touching the node process — refuse without sending if it does
   not resolve.
2. Send the event to the node's process.
3. If the machine's history did not grow, stop: a refusal, named in
   the run record, never mirrored.
4. Insert the transition row into the ledger.
5. Publish the transition to the flow.
6. Persist the node's snapshot.

`drive/1` runs a whole scenario and is idempotent by ledger check —
a node that already has transitions in the ledger is skipped, never
double-driven. Events marked `expect_refusal` are attempted,
verified refused, and recorded as refusals; one that lands is a
conformance violation and fails the drive loudly.

## Ledger and flow

- **Ledger (Databend):** append-only `continuum_*` tables in the
  `kanbanos_bridge` database on the Texas plane. The ledger is the
  restore truth and the evidence store: receipts are seeded as
  ledger rows (`continuum_receipts`) and evidence refs resolve
  against it (`ledger://receipts/<id>`).
- **Flow (JetStream):** transitions are published **after** the
  ledger insert (ack-after-persist, in order). The payload is the
  transition record exactly as written to the ledger, plus `node_id`
  and `seq`; consumers dedupe on `(node_id, seq)`. A publish that is
  not acked fails loudly to the caller: the driver retries the
  publish, never the transition; there is no dead-letter for
  transitions.

## The reconciler

For every node, three records must agree exactly — same count, same
`(from, to, event)` sequence, same final state:

1. the **machine history** (from the persisted snapshot),
2. the **ledger rows** (`continuum_transitions`),
3. the **flow events** (JetStream `CONTINUUM_MACHINES`).

Where a node process is alive on this host, its in-memory history
must also equal the snapshot's — a fourth leg the reference
reconciler cannot check from outside the host.

Divergence is **reported as a held graph, with the evidence, never
silently**: the report is written to a file, ledgered as a receipt
(outcome `ok` or `divergence`), announced on the flow
(`continuum.graph.<graph_id>`, kind `reconciliation`), logged, and
kept as `last_report/0`. The reconciler never rewrites history to
force agreement — a divergent graph waits in place, held, until its
owning lane repairs the record. It runs on a supervised schedule
and on demand.

## The pattern in use

The continuum is not only the host's internal state model; it is
the shape of the work built on it:

- **Connections** — one graph, one node per connection; a live read
  lands the node on its receipt, a failed read holds it
  (`CosmoHost.Connections.Continuum`).
- **Forge artefacts** — one graph per artefact:
  `propose → write → verify → register (shadow) → promote / retire`,
  with `promote` and `retire` as gate nodes over evidence
  (`CosmoHost.Forge`).
- **Learning** — episodes, outcomes and efficacy records are kernel
  graphs and ledger receipts (`CosmoHost.Learning`).

See also: [Continuums, not loops](continuums-not-loops.md),
[Architecture](architecture.md).
