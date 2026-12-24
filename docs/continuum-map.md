# Continuum map — where the continuum logic is

State moves through the continuum: a node is in one of five phases (`proposed`, `active`, `gated`, `held`, `landed`), and only a recorded transition moves it. The host has no agent loop. See [Graph Phase Continuum](graph-phase-continuum.md) and [Continuums, not loops](continuums-not-loops.md) for the design rules.

`file:line` points at the entry point. Line numbers move as the code changes.

## The path of one transition

`Harness` (or a domain module) → `Continuum.Driver.transition/2` → `Node` → `Machine` → `Ledger` (row) → `Flow` (publish) → `Ledger` (snapshot). `Reconciler` checks afterwards that the records agree. For `LAND` the driver resolves the evidence ref before it touches the node. A refused event is never mirrored.

Paths below are under `cosmo_host/lib/cosmo_host/`.

## Kernel

| Module | Owns | Entry points |
|---|---|---|
| `Continuum` | Versions, ledger timestamp format, node → graph key | `continuum.ex:18`, `continuum.ex:25`, `continuum.ex:32` |
| `Continuum.Machine` | Pure phase machine: states, events, guards, history, snapshot shape | `continuum/machine.ex:49` `new/3`, `continuum/machine.ex:73` `send/2`, `continuum/machine.ex:167` `persisted_snapshot/1`, `continuum/machine.ex:178` `from_persisted_snapshot/1` |
| `Continuum.Node` | One process per node; on-demand start and restore | `continuum/node.ex:54` `ensure_node/3`, `continuum/node.ex:82` `send_event/2`, `continuum/node.ex:85` `machine/1` |
| `Continuum.Driver` | Ordered transition-to-record discipline; scenario driving | `continuum/driver.ex:31` `seed_receipt/5`, `continuum/driver.ex:54` `transition/2`, `continuum/driver.ex:129` `drive/1` |
| `Continuum.Ledger` | Databend `continuum_*` tables and evidence checks | `continuum/ledger.ex:116` `register_graph/3`, `continuum/ledger.ex:150` `resolve_evidence/1`, `continuum/ledger.ex:183` `insert_transition/5`, `continuum/ledger.ex:199` `upsert_snapshot/3`, `continuum/ledger.ex:291` `held_gated/1`, `continuum/ledger.ex:355` `receipt_check/1` |
| `Continuum.Flow` | JetStream connection, acked publishes | `continuum/flow.ex:42` `publish_transition/3`, `continuum/flow.ex:59` `publish_event/2`, `continuum/flow.ex:71` `publish_bridge_event/2` |
| `Continuum.Reconciler` | Proves ledger == flow == machine; reports divergence as a held graph | `continuum/reconciler.ex:41` `reconcile_now/1`, `continuum/reconciler.ex:46` `last_report/0`, `continuum/reconciler.ex:85` `do_reconcile/1` |

The registry, node supervisor, `Flow` and `Reconciler` start at `application.ex:20`–`application.ex:23`.

## Modules that drive graph phases

| Module | Owns | Entry points |
|---|---|---|
| `Harness` | Operations surface: propose, steer, gate answers, evidence-guarded land | `harness.ex:53` `propose/5`, `harness.ex:77` `activate/2`, `harness.ex:95` `gate/3`, `harness.ex:134` `answer_gate/4`, `harness.ex:194` `land/3`, `harness.ex:249` `steer_intent/3` (not a transition), `harness.ex:314` `steer/4` |
| `Harness.Relay` | Human-in-the-loop gate questions and answers | `harness/relay.ex:33` `raise_question/2`, `harness/relay.ex:47` `pending/1`, `harness/relay.ex:68` `answer/3` |
| `DispatchWait` | Supervised watch on a bridge dispatch, recorded as node events; holds on failure or window expiry | `dispatch_wait.ex:61` `start_wait/2`, `dispatch_wait.ex:75` `classify/1`, `dispatch_wait.ex:142` tick |
| `Workpool` | A Swarm correlation as a graph, one node per unit; lands only on `DONE`, verdict, receipt and resolvable evidence | `workpool.ex:59` `state_map/1`, `workpool.ex:85` `validate_manifest/1`, `workpool.ex:153` `open_pool/1`, `workpool.ex:199` `claim/2`, `workpool.ex:216` `block/3`, `workpool.ex:242` `release/3`, `workpool.ex:280` `complete/3` |
| `Learning` | Facade: episodes, outcome contract, efficacy | `learning.ex:34` `open_episode/1`, `learning.ex:35` `close_episode/2`, `learning.ex:79` `record_outcome/1` |
| `Learning.Episodes` | Episode lifecycle and companion graph `lc-episode-<id>` | `learning/episodes.ex:44`, `learning/episodes.ex:56`, `learning/episodes.ex:338` `drive_satellite/2` |
| `Learning.Suggest` | Capability-gap nodes on `lc-suggest-<id>`; nothing auto-promotes | `learning/suggest.ex:135` `detect/5`, `learning/suggest.ex:335` `raise_for_episode/2` |
| `Forge` | One outcome-typed graph per artefact, `lc-forge-<kind>-<name>` | `forge.ex:150` `propose_job/2`, `forge.ex:296` `approve_propose/3`, `forge.ex:340` `write/3`, `forge.ex:485` `verify/2`, `forge.ex:569` `register/2` |
| `EventCurrents` | Streams, subscriptions, epochs and relays as kernel nodes; no new state or event | `event_currents.ex:214` `define_stream/2`, `event_currents.ex:439` `open_epoch/3`, `event_currents.ex:493` `transition/2`, `event_currents.ex:514` `land/2`, `event_currents.ex:726` `verify_and_land_epoch/3`, `event_currents.ex:1171` `retire_stream/2` |
| `EventCurrents.Checkpoint` | Independent verifier that writes epoch evidence | `event_currents/checkpoint.ex:107` `monotonicity_check/3`, `event_currents/checkpoint.ex:179` `verify/1` |
| `EventCurrents.Registry` | Additive ledger tables | `event_currents/registry.ex:78` `ensure_tables/0`, `event_currents/registry.ex:109` `stream_row/1`, `event_currents/registry.ex:129` `checkpoint_row/1` |
| `Cognitiveos` | Records emergence about an already-taken `GATE`/`LAND`; a refused transition writes nothing | `cognitiveos.ex:66` `runtime_transition/4`, `cognitiveos.ex:108` `emerge_at_gate_live`, `cognitiveos.ex:139` `emerge_at_land_live` |
| `Cognitiveos.Runtime` | One superposition across a node's life; off by default, not wired into the supervised host | `cognitiveos/runtime.ex:133` `enabled?/0`, `cognitiveos/runtime.ex:196` `open_phase/4`, `cognitiveos/runtime.ex:349` `transition/4` |
| `Connections.Continuum` | One node per estate connection on `omega-host-connections-w4` | `connections/continuum.ex:39` `record/2`, `connections/continuum.ex:102` `actions/3` |

## HTTP and LiveView callers

Paths under `cosmo_host/lib/cosmo_host_web/`; routes are in `router.ex`.

| Surface | Entry points |
|---|---|
| Continuum HTTP | `controllers/continuum_controller.ex:14`, `controllers/continuum_controller.ex:24`, `controllers/continuum_controller.ex:33` |
| Harness HTTP | `controllers/harness_controller.ex:20` `op`, `controllers/harness_controller.ex:65` `gate_answer`, `controllers/harness_controller.ex:142` `workpool_open`, `controllers/harness_controller.ex:168` `dispatch_wait` |
| Harness console | `live/harness_live.ex:61` propose, `live/harness_live.ex:96` gate answer |
