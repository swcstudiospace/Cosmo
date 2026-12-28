# The dataplane

Cosmo's data plane is three stores with distinct jobs: **Databend is the
ledger, JetStream is the flow, Iceberg is the archive.** Nothing synchronous
is built on the archive, and no store answers for another.

## The ledger — Databend

`CosmoHost.Continuum.Ledger` binds the host to Databend over its HTTP query
API at the plane's loopback endpoint, against the `kanbanos_bridge`
database. The ledger family is the `continuum_*` tables, among them:

- `continuum_graphs` — the graphs (programmes of work) themselves;
- `continuum_transitions` — every transition ever taken, with its event,
  evidence reference and note, per node, in sequence;
- `continuum_snapshots` — each node's current machine snapshot;
- `continuum_receipts` — receipts: who called what, when, with what outcome
  (receipt id, timestamp, correlation id, caller, tool, outcome, detail);
- the learning and governance tables — `continuum_episodes`,
  `continuum_lessons`, `continuum_lesson_links`, `continuum_teachables`,
  `continuum_efficacy`, `continuum_outcomes`, `continuum_graph_policies`,
  `continuum_graph_retirements`, `continuum_words`;
- the forge's tables — `continuum_forge_registry`, `continuum_forge_runs`;
- the CognitiveOS and event-current tables — `continuum_cognitiveos_*`,
  `continuum_current_*`, `continuum_data_contracts`,
  `continuum_data_products`.

Receipts are the unit of evidence: a `LAND` event's evidence reference
resolves to a receipt (or another ledger row) or the landing is refused —
see [The Graph Phase Continuum](continuum.md). Delegated calls (to Wanda,
to sessions) are receipted the same way as native ones, with their origin
marked.

The Databend credential is read from a mode-restricted file on the host
(the ledger's configured password path); no credential lives in the
repository or in configuration committed with it.

## The flow — JetStream

`CosmoHost.Continuum.Flow` publishes to NATS JetStream on the same plane,
through the Gnat client:

- stream **`CONTINUUM_MACHINES`** carries the continuum's own events,
  published *after* the ledger commit they record;
- the bridge stream **`KANBANOS_BRIDGE`** carries origination events in its
  `kb.>` subject space, with per-stream acknowledgements and an
  idempotency window on message ids.

`CosmoHost.EventCurrents` models the streams themselves — streams,
subscriptions, epochs, relays — as continuum graphs, so the flow's own
health is governed by the same machinery it carries.

JetStream is pub/sub flow, never a synchronous row store: consumers that
need the truth read the ledger.

## The archive — Iceberg

Long-term, the estate archives the ledger into Apache Iceberg tables
(warehouse on object storage, catalogued by Polaris) and reads them back
through Databend external catalogs. That wiring — the Polaris catalog, the
archive writer, the lakehouse verification — lives in the estate's substrate
services, **not in this repository**, and is documented there.

What this repository holds is the archive's consumer: `trading_core`'s
`iceberg_replay` binary, which replays archived market events from the
Iceberg tier for the trading component (see [Trading](trading.md)). Cosmo
documents the boundary rather than absorbing a neighbour's machinery into
its own description.
