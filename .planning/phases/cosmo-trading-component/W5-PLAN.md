# W5 Plan — Cosmo integration (Cosmo Trading Component)

**Wave:** W5 (build plan §9-W5) + W4 receipt addendum-9 named carry list (a)–(f)
**Branch:** `feat/trading-w5-cosmo-integration` off origin/main `414292e3`
**Date:** 2026-12-25 (Australia/Sydney)
**Mode:** paper only; no live trading; no real funds; no strategy promotion; no PumpDesk restart. Realm OFF by owner ruling.
**Swarm:** correlation `muse-cosmo-trading-component-20261224`, task CT-w5 → IN_PROGRESS at open.

## Sub-steps (ordered so the owner-policy item never blocks the rest)

1. **S1 — Rust host seam (`trading_core::host`)** — carry (a), (c), (d):
   key provisioning seam (secret file / env-var name / labelled dev default,
   detectable posture, key fingerprint, secret never stored or logged);
   custody split (`MintAuthority` mints ids + run attestations, `GateVerifier`
   exposes verify/gate only — no mint or capture methods); run attestation
   (HMAC under the custody key over run id + data hash + origin + attested_ts)
   and `capture_attested`, the capture path that refuses unattested or
   mismatched runs (F-33 residue closed at the capture path; F-22 residue
   bounded: attested_ts must be >= every receipt timestamp it covers).
2. **S2 — Live gate policy decision surface** — carry (b): `LiveGatePolicy`
   (Undecided | TrustAll | PaperOnly). Undecided is the default and the live
   gate wrapper refuses fail-closed while undecided. The CHOICE is the
   owner's: prepared as a named owner item in W5-RECEIPT.md with
   consequences; this seat does not choose.
3. **S3 — Dispositions** — carry (e): F-19 (exact-replay revival kept —
   conservative direction; scope-based revival rejected, rationale recorded)
   and F-22 (residue bounded by S1 attestation; independent wall-clock
   attestation remains a host-runtime act, stated honestly). Carry (f):
   F-47 docs wording on the key seam in `lib.rs` + `learning.rs` docs.
4. **S4 — Skills** — trading skills as SKILL.json under new pack `trading`
   (component-status, risk-report, backtest-results, lessons-list);
   manifest regenerated via `mix skills.build --force`.
5. **S5 — Status/report surfaces (read-first)** — `CosmoHost.Trading.Reports`:
   component status, risk report, backtest results, lessons list as pure
   structured maps over a supplied snapshot, each rendered through the
   existing structured-output envelope (`Dispatch.xml_tool_envelope/2`) so
   component outputs carry the same hook coverage as served tools; no
   action methods exist in the module.
6. **S6 — ROADMAP write-back** — the W0-era line updated: W0–W4 landed
   (W4 via PR #255, merged 414292e3, owner score-skip on green CI, no 5/5
   claimed), W5 in progress, record path unchanged.
7. **S7 — Verification + leverage pass** — cargo test + clippy + rustfmt on
   trading_core; mix test (full host suite); every Reports surface sampled
   and schema-checked in tests; leverage pass via custom.cosmo helper
   (qua_gates_run, qua_secret_scan, qua_supply_chain_check, lead_roster_status)
   with receipts recorded in W5-RECEIPT.md. PR to main under estate gate law:
   genuine 5/5 + green CI, or escalate with evidence — no self-approved skip.

## Acceptance

mix + cargo gates green; every served/sampled output schema-checked;
owner item (b) prepared, not decided; paper-first lines intact throughout.
