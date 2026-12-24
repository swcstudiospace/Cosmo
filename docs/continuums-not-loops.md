# Continuums, not loops

A design rule of this system: **there are no agent loops in the
host. There are continuums.**

> Visual documentation planned: none assigned to this document in
> the visual wave list; the continuum renders live in
> [Graph Phase Continuum](graph-phase-continuum.md).

## The rule

A loop iterates: it runs a body repeatedly, keeps its state in the
iteration, and when the process stops the state is gone or must be
reconstructed. A continuum persists: the graph, the ledger and the
flow hold the state outside any single process, and work advances
by recorded phase transitions. The state moves through the
continuum; the continuum does not move.

Concretely, in this host:

- Work is a **node in a graph**, not an iteration counter.
- Progress is a **phase transition** (`proposed → active → landed`
  on the main path; `gated` is an `active ↔ gated` detour via
  `GATE`/`GATE_APPROVE`), not a loop iteration. `LAND` is only
  `active → landed`; `HOLD`/`BLOCK`/`GATE_REJECT` enter `held` off
  the main path, and a held node exits only by `RESUME` to its
  recorded origin or `REPROPOSE` to `proposed` — there is no
  `held → landed` transition.
- Every transition is **written before it counts**: ledger insert,
  flow publish, snapshot persist, in that order (SPEC §6).
- A stopped process loses nothing: a node process restarts from the
  ledger snapshot, which is the restore truth.
- A blocked piece of work is a **held node** — a state in the
  graph, resumable to its recorded origin — not an exception thrown
  out of a loop.
- Disagreement between the records is a **held graph with
  evidence**, surfaced by the reconciler — never a silent retry
  until things look right.

## The evidence in the tree

The `continuum/` module map is the rule made concrete
(`cosmo_host/lib/cosmo_host/continuum/`):

| Module | Why it exists in a continuum (and not in a loop) |
|---|---|
| `Machine` | Phase state is an explicit, pure value with a closed event vocabulary — five states, nine events (asserted in `cosmo_host/test/continuum/machine_test.exs`, not re-run for this PR) |
| `Node` | One OTP process per node; the process is disposable, the state is not |
| `Driver` | Transitions become record under a fixed discipline, idempotent by ledger check |
| `Ledger` | Append-only history in Databend — the past is never rewritten |
| `Flow` | Transitions are announced on JetStream after they persist, so other systems follow the same history |
| `Reconciler` | Agreement between machine, ledger and flow is proved continuously, and divergence is held, not hidden |

There is no agent-loop module in the host's `lib/`. The patterns
that other agent systems implement as loops appear here in
continuum form:

| Loop-shaped pattern | Continuum form in this host |
|---|---|
| Retry-until-done | A `held` node, `RESUME`d to its recorded origin or `REPROPOSE`d — the only backward edge |
| Work queue worker | The Driver + Node supervision: nodes are started on demand and driven one writer at a time |
| Polling for agreement | The Reconciler, on a supervised schedule and on demand |
| Pipeline stages | Forge graphs: `propose → write → verify → register → promote / retire`, each stage a node |
| Learning feedback loop | The Learning Continuum: episodes and outcomes as graphs and ledger receipts, efficacy as a ledger record |

## What the rule forbids

- Rewriting history to force agreement (the reconciler never does).
- Treating a hold or a block as terminal (only `landed` is
  terminal).
- Landing work without resolving evidence (the machine and the
  driver both refuse).
- State that lives only inside a running process.

Full mechanics: [Graph Phase Continuum](graph-phase-continuum.md).
