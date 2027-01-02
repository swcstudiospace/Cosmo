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
