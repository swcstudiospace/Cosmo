# Conformance — Muse session-provider adapter + peer bridge vs CONTRACT.md §13

Subject: the `muse-session-provider` plugin record (the Muse side of the
dual-harness) and its bridge service, `~/workspace/harness/kanbanos-bridge/`.
Contract: `~/workspace/programmes/kanbanos-dual-harness/CONTRACT.md` v1.0.0,
checklist §13 (C-01..C-16). Run 2026-12-21. Evidence lives in
`tests/SELFTEST-REPORT.json`, the Databend `kanbanos_bridge` database, and
the JetStream stream `KANBANOS_BRIDGE`.

| # | Verdict | Evidence / reasoning |
| --- | --- | --- |
| C-01 Manifest validates | **PASS** | `provider-manifest.json` validated against `plugin-manifest.schema.json` with python jsonschema: zero errors. |
| C-02 Registration is permanent | **ADAPTED** | The env/flag disable seams are KanbanOS-host behaviours (W3–W5 plugin side). Adapter side: the manifest declares no disable path and the bridge exposes no disable route; the only stops are operator controls (systemd unit, kill switch), which are outside the plugin lifecycle by design. KanbanOS-side half remains for the plugin waves. |
| C-03 Discovery is live | **ADAPTED** | The provider's invocable set is one declared tool, `session.dispatch`; there is no upstream MCP catalogue to diff. The descriptor is served live by the running service (`GET /provider`, via `tools/host.py provider`) and matches the manifest. |
| C-04 Fingerprint recorded | **NOT-APPLICABLE** | No discovered catalogue exists to fingerprint (single fixed tool). Open observation for W7 closeout: if the KanbanOS side wants a fingerprint, the canonical `/provider` payload is hashable under `sha256-canon-v1`; not silently improvised here. |
| C-05 Drift fails closed | **NOT-APPLICABLE** | No catalogue, no drift surface. Contract-version drift IS enforced per invocation (see C-13). |
| C-06 Blocked list subtracted | **PASS (vacuous)** | `blocked_surfaces` is empty for this provider and the invocable set equals the declared set; the diff is exactly the manifest's blocked list (empty). Bounds refusals are gate refusals, not blocked surfaces. |
| C-07 Blocked attempt is a security event | **NOT-APPLICABLE** | No blocked surfaces are declared for the session provider. Nearest analogue, proven: kill-switch and bounds attempts refuse `GATE_REFUSAL` before any session work, with a receipt and a bridge log line (self-test Leg A). |
| C-08 Gate inheritance — surface gate | **PASS** | The adapter's gates refuse before any session is spawned: kill switch (dispatch + claim), in-flight bound (3), hourly bound (10), wonder-without-reason, first-claim-wins, claimant-only event posting. All receipted `GATE_REFUSAL`; the session pool untouched. Leg A checks 12–16. |
| C-09 Session-required honesty | **NOT-APPLICABLE** | The manifest declares `session_required: false` — this provider IS the session layer. (C-09 binds the Realm plugin, Wave 3.) |
| C-10 Receipts complete | **PASS** | Databend `receipts` holds all three kinds: ok ×43, refused ×9 (each with its §9 code), parked ×1 (`PARKED_HITL` from the Leg B HITL raise). Every receipt carries correlation id, caller (token-derived principal), plugin_id, tool, outcome, duration_ms, error_code, detail. Mirror: `run/receipts.jsonl`. |
| C-11 Identity is surface-derived | **PASS** | Spoof probe: a dispatch whose body claimed caller `spoofed-identity` was recorded with caller `kanbanos` — identity comes from the presented token alone (Leg A). |
| C-12 Degraded honesty | **PASS** | Exercised live during the build: with the Databend leg down at first boot, `/health` answered `DEGRADED` with per-leg plane state, never a clean READY; health flips to READY only when both legs answer. |
| C-13 Version mismatch disables | **PASS (adapted form)** | A dispatch with `contract_version` 2.0.0 was refused `VERSION_MISMATCH` naming both versions; zero sessions attempted. The "plugin DISABLED" registration form is the KanbanOS host's behaviour; the bridge enforces per-invocation refusal, which is the same fail-closed outcome on this side of the wire. |
| C-14 Failure isolation | **ADAPTED** | Forcing the bridge's plane leg down degraded only the bridge's own health; NATS, Databend, and the herdr bridge were unaffected and the bridge kept answering `/health`. The two-plugin form runs on the KanbanOS host at its plugin waves. |
| C-15 Async stage timeout | **PASS** | §12 semantics implemented: no caller deadline kills a session; stage state is readable at all times (`GET /dispatch/<id>` carries status + stage + version). Leg B is the living proof: the dispatch parked at `WAITING_HITL`, stayed answerable, was answered, and completed. (The Ultrathink-plugin probe form is Wave 4's.) |
| C-16 No secrets in artefacts | **PASS** | Scan run over 8 artefacts (receipts mirror, bridge log, manifest, bridge + tools + test sources) × all 3 token values: no token value appears anywhere. Tokens live only in `run/*-token` (mode 600). |

**Residue carried to W7 closeout (KanbanOS-side dependent):** C-02/C-14's
host-side halves, the C-04 fingerprint question, the divergence drill
against a real second writer, and the CoWork-originated acceptance
scenario (plan clarify q3) — all need the KanbanOS client, which Omp is
building from the W3–W5 briefs.

**Addendum (2026-12-21 03:17 AEDT) — transport reversed.** The W6
transport design named in the build record (Tailscale Serve on this VM)
is superseded by Ove's reverse-the-dial ruling: Serve cannot run on this
VM (platform client is outbound-only), so KanbanOS hosts the endpoint on
the Mac and the bridge dials out (bridge 1.1.0 link manager). No §13
verdict changes — the link carries the same §5 envelopes and §5.4
receipts (link invokes are receipted identically; the self-test's
receipt check re-proves C-10/C-11 for the link path). New evidence:
`tests/LINK-SELFTEST-REPORT.json` (10/10, fake-peer level). The
end-to-end form of C-14/C-15 against the real KanbanOS client joins the
W7 closeout residue above. See RESTORE.md §"Peer transport" and
`briefs/kanbanos-endpoint-spec.md`.
