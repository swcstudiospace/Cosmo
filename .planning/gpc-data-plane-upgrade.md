# GPC Data-Plane Upgrade - repo-side programme record

Build plan: ~/workspace/programmes/cosmo-gpc-data-plane-upgrade-2027-01-02/BUILD-PLAN.md
(Design landed 2027-01-02, Ultrathink session 4c9458cf, verdict planned; build commissioned 2027-01-02 23:14 AEDT.)

## Wave 0 - telemetry seed

- Landed: CosmoHost.Telemetry.OtelBridge - an OpenTelemetry bridge at the existing CosmoHost.Telemetry emission point. One OTLP span per successful Telemetry.record/4 (every kept-tool invocation and continuum transition receipt), carrying the receipt id as the cosmo.invocation_id / cosmo.receipt_id span attributes; span shape version 1 (cosmo.span_shape_version); trace id derived deterministically from the invocation id.
- Collector: Texas-local OpenTelemetry Collector (otelcol-contrib 0.142.0 in the proof), config at cosmo_host/priv/otel/collector.yaml - OTLP receiver on loopback (4317/4318), file exporter under /data, no egress. A direct file transport exists for tests and as the seed-grade fallback receiver.
- Failure isolation: bridge and collector errors are logged and dropped at the emission point; telemetry degrades to receipt-only and never blocks a tool call or a transition. continuum_receipts remains the receipt of record.
- PR: #517 (branch gpc/w0-telemetry-seed).
- Tests: cosmo_host/test/telemetry_otel_bridge_test.exs - 5 tests (span/invocation-id match, dead export path, dead collector, record isolation, deterministic trace id), all passing locally.
- Proof: post-merge booted-host proof (span in collector export + receipt row with the same invocation id in Databend kanbanos_bridge.continuum_receipts via the HTTP API). Proof ids and artefacts are recorded in the programme deliverable wave0/WAVE0-TELEMETRY.md and under /data/administrator/cosmo-gpc/w0-telemetry/ on Texas; the proof-id line is appended to this file by the next wave that touches it.

Later waves append their sections below.

## Wave 0 - telemetry seed: closeout (2027-01-03 AEDT)

PR #517 merged (merge commit 4031928841ecf4a24f18bac245064d34cc0f8ec2) after host-ci went green on rerun attempt 4 of run 53301673579 (Bazel green throughout; Ultrathink Muse Review red report-only per the green-ci-skip-muse disposition in .planning/STATE.md; final review score as achieved 3/5 driver, 0 blocker / 0 major). Post-merge proof PASS: host booted from merged main in the Texas scratch clone, otelcol-contrib 0.142.0 running the shipped priv/otel/collector.yaml, one driven tool call (lead_roster_status, correlation gpc-w0-telemetry-proof-20270103) - span in the collector file export and receipt row in Databend kanbanos_bridge.continuum_receipts share invocation id tele-1798899153022-48b7f5. Canonical ~/src/repos/Cosmo fast-forwarded to the merge commit and verified against origin/main. Full record: programme WAVE0-TELEMETRY.md + /data/administrator/cosmo-gpc/w0-telemetry/proof/RECORD.md on Texas.


---

<!-- Appended by the GPC Wave 1 PR of record: the shared-planes conventions document (programme record wave1/SHARED-PLANES-CONVENTIONS.md). -->

# Shared-Planes Conventions — GPC Data Plane (Wave 1 handover artefact)

**Status:** landed at the data plane 2027-01-02/03 (GPC Data-Plane Upgrade Wave 1, COSMO-299..303). These conventions are permanent: consuming waves may make additive, convention-conforming changes directly; only convention-breaking changes return to the shared-planes unit. The evidence-path rules (§4) are never delegated.
**Prepared for:** append to the Cosmo repo's `.planning/gpc-data-plane-upgrade.md` via the Wave 1 PR of record (see WAVE1-PLANES.md collision note).

## 1. Schema conventions (Databend, `kanbanos_bridge`)

1. **Additive only.** New tables are `CREATE TABLE IF NOT EXISTS`. Extensions of another module's table are `ALTER TABLE … ADD COLUMN IF NOT EXISTS` with nullable columns. Nothing is dropped, renamed or retyped by a data-plane migration. (One recorded exception: this wave dropped its own empty, writer-less duplicate table `continuum_mesh_registry` minutes after creating it in a parallel-run collision — see WAVE1-PLANES.md.)
2. **Migrations are rehearsed before production** — the full DDL set plus sample INSERT/SELECT runs against in-database copies (the `omega_plane` role has no CreateDatabase privilege, so a scratch database is not available to the host identity). Copies are dropped after evidence capture.
3. **Every migration is recorded** in `schema_migrations` (file name, e.g. `0002_gpc_wave1_shared_planes.sql`) and per-table in `schema_versions` (name, version, applied_at). Wave 1 = migration 0002.
4. **Verification is by the Databend HTTP API** (127.0.0.1:8000, role omega_plane) — the path of record. BendSQL is an operator convenience only; no gate depends on it.
5. **Registries are insert-only.** A corrected registration is a new row, never an edit (the DataMesh.Registry K2 convention).

## 2. The mesh registry (Data Mesh)

- The registry of record is **`continuum_data_products`**, extended in Wave 1 with `schema_version` and `read_path`, so it carries every §3.1 field: product_id, owner, domain, description, graph_id (`data-mesh/<product_id>`, derived), registered_at, schema_version, read_path.
- Contracts stay in `continuum_data_contracts` (contract_ref = artefact path + sha256, never taken on trust).
- Wave 1 registered products: `capacity-baseline`, `telemetry-span-index`, `anchoring-checkpoints` (all owner `gpc-wave1`, schema_version `1`).
- The telemetry span index is **`continuum_telemetry_span_index`** (span_id, trace_id, invocation_id, receipt_id, tool, outcome, correlation_id, span_shape_version, started_at, duration_ms, recorded_at). A span and its `continuum_receipts` row share one **invocation id** — that is the join key (§3.7).

## 3. Anchoring checkpoints

- The checkpoint table is **`continuum_anchors`** (owned by `CosmoHost.Anchor.Worker`): `root` is the canonical hash of the window, `signature` is the Solana devnet transaction reference, status `confirmed` when verified.
- Wave 1 added: **`prev_root`** (the previous checkpoint's canonical hash — the chain link §3.6 requires), **`network`** (recorded per row, e.g. `devnet`, so a network decision is a data change), **`devnet_tx_ref`** (explicit tx reference for writers that carry one separately from `signature`).
- Checkpoint n+1 is never constructed before checkpoint n's verification is recorded (§3.6, Wave 4's rule, stated here because the schema carries it).

## 4. Evidence-path protection (never delegated)

1. **Evidence appends are synchronous and never queued** — a `continuum_receipts` insert executes in the caller. Never shed, never batched, never behind anything.
2. **Non-evidence writes yield to evidence**: span-index and checkpoint writes pass through bounded queues whose drain **pauses while any evidence append is in flight**.
3. **Shed order: telemetry first, checkpoints second, evidence never.** A full telemetry queue sheds telemetry; checkpoints shed only when their own queue is full; the checkpoint queue drains before the telemetry queue.
4. **The bound:** evidence append p95 ≤ 500 ms and max ≤ 2,000 ms with zero failures under synthetic telemetry + checkpoint load (Wave 1 measurement, run `gpc-w1-load2-71214804`: p95 334 ms, max 871 ms, 30/30 rows landed; the same test without the priority pause measured p95 1,102 ms / max 3,001 ms and failed — the pause is the mechanism, not an optimisation).
5. Shedding is always counted and queryable — silent shedding is a defect.

## 5. JetStream subject taxonomy (Event Currents), v1

- Additive under existing captures — no stream config changes, **retention is never shortened on an existing family**. CONTINUUM_MACHINES captures `continuum.>` (limits, max_age 7d, discard old); KANBANOS_BRIDGE captures `kb.>` (max_age 30d).
- Families: `continuum.v1.transitions.<graph>.<node>` · `continuum.v1.telemetry.<tool>` · `continuum.v1.checkpoints.<kind>` · `continuum.v1.mesh.<product>` · `continuum.v1.actors.<actor>` · `kb.v1.events.<dispatch>`. Registrations live in `continuum_current_streams` with schema_ref `gpc-taxonomy-v1`.
- **Idempotency key** = sha256 hex of `v1|<family>|<identity>` (transition identity: `<graph>|<node>|<seq>|<event>`), carried in the payload as `idempotency_key` and as the JetStream `Nats-Msg-Id` header (the stream deduplicates a republish: Wave 1 demo, seq 864519, republish acked `duplicate: true`).
- **Consumer rule:** a message whose key was already applied is a duplicate and changes nothing — a replay re-applies a transition exactly once (demonstrated live, taxonomy-demo.json).
- Header publishing requires the NATS CONNECT frame to declare `"headers": true`.

## 6. Capacity product

- `capacity-baseline` is a registered mesh product whose readings live in **`continuum_mesh_capacity_readings`** (product_id, measured_at, metric, value, unit, source) — a recurring measurement, not a snapshot. Every wave that re-measures appends rows with its source named.
- Wave 0 baseline (2027-01-02T12:30:00Z) and the Wave 1 fresh measurement (2027-01-02T14:39:54Z) are the first two reading sets. Watch item: Texas load (195–222 at Wave 1 measurement) exceeded the 185 ceiling in the Wave 0 verdict's re-measure condition; disk headroom (~458 GiB free) is not the binding constraint.
