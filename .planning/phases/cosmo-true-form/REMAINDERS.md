# Cosmo True Form — Remainders Register

Recorded at WZ close-out (2026-12-24). Each remainder names its holder
and next step. None of these block the programme's completion; each is
owned by the programme or surface named.

## R-TF-1 — Console server stored-record keys 'omega-prime'

- Console server stored-record keys 'omega-prime' (console/server/src/actions.ts TOOL_REGISTRY toolKey ~L541 + SLASH_LIBRARY_SOURCE_KEYS ~L592; console/server/src/schema.ts SlashLibrarySource.key union ~L588) — renaming needs a coordinated stored-record migration (tool_status/slash_library records validate against these keys). Consequence on record: stored slash_library snapshots with source 'omega-prime' render the designed "No vendored pin for source" fallback since PR4 renamed the registry key to 'cosmo'.
- Holder: a future console programme.
- Next step: that programme designs and runs the coordinated stored-record migration, then renames the keys.

## R-TF-2 — Skills content omega-era names

- 18 files under cosmo_host/priv/skills/ carry omega-era names in content (list in W2 worklog / PR5 report) — cosmo-superlean-deepening programme's surface (its skills waves); deconflicted, not edited here.
- Holder: cosmo-superlean-deepening programme (its skills waves).
- Next step: rename/rewrite on that programme's skills waves; no action in this programme.

## R-TF-3 — Gated docs rewrites owed

- docs/quantum-rainforest.md + docs/structured-output.md carry not-yet-landed markers; both are owed rewrites against landing receipts when deepening W5 (QR) and W4 (structured-output hook) land. As of W6 verification (2026-12-24): deepening W4 running, W5 pending.
- Holder: cosmo-superlean-deepening programme (W4/W5 landing seats), with the doc rewrite following its landing receipts.
- Next step: on each landing, rewrite the corresponding doc against the landing receipt and remove its not-yet-landed marker.

## R-TF-4 — session-provider seat contract integration run

- session-provider/tests/seat_contract_test.py full integration run requires a live bridge with a real queued dispatch — runnable only in the bridge's own environment; rename-relevant pin checks were verified directly in PR4.
- Holder: the bridge / session-provider environment.
- Next step: run the full integration test in the bridge's own environment when a real queued dispatch is available.

## R-TF-5 — No systemd supervision for Cosmo production

- Cosmo production has no systemd supervision (nohup mix phx.server; pre-existing fragility) — a future unit should pin the /data/dev OTP 29 toolchain. Flagged, not commissioned.
- Holder: uncommissioned — a future operations programme.
- Next step: commission a systemd unit pinning the /data/dev OTP 29 toolchain.

## R-TF-6 — Session-provider runtime checkout vendored copy

- The session-provider runtime checkout (~/workspace/Omega-Prime-provider on the Muse VM) keeps its own vendored contracts/assembled-logic/OMEGA_PRIME.xml — a separate tree from this repo; renaming it is the bridge seat's call, not this programme's.
- Holder: the bridge seat.
- Next step: the bridge seat decides whether its vendored copy renames; this programme makes no change there.

## R-TF-7 — Spike evidence and external-root paths keep omega names deliberately

- Spike evidence JSONs (cosmo_host/priv/spike/**) and KSEAT_OMEGA_ROOT external-root paths keep omega names deliberately — historical evidence / external contracts, per the provenance note in docs/README.md.
- Holder: none — deliberate, closed by design.
- Next step: none. Do not rename; these are historical evidence and external contracts.
