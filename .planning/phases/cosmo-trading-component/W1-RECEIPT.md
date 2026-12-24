# W1 Receipt — Data Foundation (Cosmo Trading Component)

**Wave:** W1 — Data foundation (build plan §4 module 1, §5, §9-W1)
**Branch:** `feat/cosmo-trading-component` (rebased onto W0 merge `ba29f223`, PR #245)
**Date:** 2026-12-24 (Australia/Sydney)
**Mode:** paper only; no wallet keys; no exchange credentials; Rust + Elixir only.

## What landed

- **Rust crate `cosmo_host/native/trading_core/`** — the normative market-event
  schema (`MarketEvent`: source, instrument, chain, event timestamp, ingest
  timestamp, `confidence_bps`, plus one typed payload per kind — chain block /
  tx / log, price tick; prices as decimal strings; deterministic serialisation
  with pinned field order).
- **Four source adapters behind one trait** (`SourceAdapter::parse` over
  recorded payloads; tests run on committed fixtures, CI keyless):
  SQD Portal, DIA, Pyth Hermes, CoinMarketCap.
- **Data-quality gates** (pure functions): staleness vs per-feed freshness
  bounds (Pyth 120s, DIA 900s, CMC 1800s, SQD archive unbounded), block-gap
  detection, cross-source price disagreement (default tolerance 500 bps over a
  300s window).
- **Archive + replay**: canonical-order JSONL + manifest (event count +
  SHA-256 + per-source completeness attestation and a `verified`
  verdict — the F-6 form, see the fix pass below); rebuild from the
  recorded envelopes reproduces the archive byte-for-byte (below).
- **Wiring**: `trading_core` is a path dependency of `cosmo_native` (built by
  the host gates), has its own `cargo test` step + clippy in `host-ci.yml`,
  and `qua_gates_run` now also runs its test suite (`cargo_test_trading`).
- **Elixir mirror**: `cosmo_host/lib/cosmo_host/trading/market_event.ex` —
  `CosmoHost.Trading.MarketEvent` struct mirroring the Rust fields (Rust crate
  stated normative in the moduledoc) + `CosmoHost.Trading.Manifest.verify/2`
  (count + SHA-256, pure Elixir), with tests.

## Live sample build (Texas, not CI)

Envelope recorded by `build_sample fetch` at ingest_ts **1798112429**
(2026-12-24T11:40:29Z); archive built twice from the same envelope.

| Source | What was asked | What it actually returned |
| --- | --- | --- |
| SQD Portal (Plume archive) | 1,000 blocks ending at head: **114380947–114381946**, blocks + txs + logs | **10/10 chunks, 30 attempts** (the public endpoint intermittently answers `rate_limit_error / overloaded`; the fetcher retries with backoff). 3,074 events: 1,000 blocks, 2,003 txs, 71 logs. **0 block gaps.** |
| DIA | `GET /v1/quotation/PLUME` | HTTP 200. PLUME **0.008801313828148482 USD** @ 2026-12-24T11:39:59Z (event_ts 1798112399), 24h vol 3,743,407.6 USD. 1 event. |
| CoinMarketCap | Keyless public route `pro-api.coinmarketcap.com/public-api/v3/cryptocurrency/quotes/latest?id=35364` (PLUME UCID 35364) | First attempt **HTTP 429** (rate limited); retried after a pause → HTTP 200. PLUME **0.008791538349317207 USD**, last_updated event_ts 1798112465, 24h vol 11,637,211.3 USD. 1 event. |
| Pyth Hermes | Feed catalogue + `v2/updates/price/latest` for BTC/ETH/SOL/PLUME | Catalogue HTTP 200; **price-updates route HTTP 401 `unauthorized`** for keyless requests (reproduced from both the estate server and a second network). 0 live events from this source. |

**PLUME-on-Pyth verdict: PLUME *is* published on Pyth.** The catalogue lists
`Crypto.PLUME/USD`, feed id
`ded84d57dbf810bf86b97936f12e1f01b8d6d01c251a4d6eac592147988d475c`. What is
unavailable keyless today is the Hermes price-updates route itself (401), so
no live Pyth ticks (BTC/ETH/SOL included) could be recorded; the adapter is
implemented and tested against a schema-faithful synthetic fixture (labelled
as such in `fixtures/README.md`), and the 401 body is itself covered by the
`pyth_rejects_error_body` test.

**Cross-check on live data:** DIA vs CMC PLUME prices are 66s apart and
~11 bps apart — inside the 500 bps tolerance, so the disagreement gate does
not fire on the live sample.

### Archive rebuild proof

- Archive event count: **3,076**
- Build #1 SHA-256: `cf4a6a3562e62f9a0aa557c08cc156928e69311c52d9d473603edf5a92d5040d`
- Build #2 SHA-256: `cf4a6a3562e62f9a0aa557c08cc156928e69311c52d9d473603edf5a92d5040d`
- Byte-identical (`cmp` clean); `build_sample verify` OK.

**Manifest completeness (added by the PR #246 F-6 fix; archive rebuilt
from the same recorded envelope after the fix — archive bytes and hash
are unchanged, the manifest gained the attestation below):** the
manifest now records a per-source completeness entry (expected vs
received, chunk attempts, gaps) and a `verified` verdict that is true
only when every source is complete and no block gap exists.

| Source | Expected | Received | Complete |
| --- | --- | --- | --- |
| SQD Portal | 1,000 blocks | 1,000 blocks (chunks 10/10, 30 attempts) | yes |
| DIA | 1 | 1 (HTTP 200) | yes |
| Pyth Hermes | 4 feeds | 0 (HTTP 401, payload unparseable) | **no** |
| CoinMarketCap | 1 | 1 (HTTP 200) | yes |

- Manifest `verified`: **false** — honestly so: the Pyth fetch was
  incomplete (the 401 above), so this sample archive is **not**
  verified, and the manifest now says so itself instead of letting a
  self-consistent hash imply trust the fetch never earned.

## Data-quality gate demonstration (corrupted-feed fixture)

In-crate tests build one stream carrying all three corruptions — a DIA tick
3,600s old (bound 900s), blocks 102–103 missing from a 100–104 sequence, and
PLUME prices 25% apart across two sources inside the window — and each gate
flags exactly its corruption:

- `quality::tests::dq_flags_stale_event`
- `quality::tests::dq_flags_block_gap`
- `quality::tests::dq_flags_price_disagreement`

Plus `dq_clean_stream_passes` and `dq_same_source_spread_is_not_disagreement`
guarding against false positives.

## Test results (Texas)

- `cargo test` (trading_core): **exit 0 — 27 passed, 0 failed** (16 at
  W1 landing + 11 regression tests from the PR #246 fix pass below);
  clippy `--all-targets -- -D warnings` clean.
- `cargo test` (cosmo_native, now depending on trading_core): exit 0.
- `mix test` (full host suite, estate toolchain Elixir 1.20.5 / OTP 29):
  **exit 0 — 607 passed** (604 baseline + 3 new trading mirror tests).

## PR #246 review fixes (driver 2/5 — all six findings fixed at root)

- **F-1 (major)** `archive::canonical_order` was not a total order:
  price ticks sharing (event_ts, source, instrument, event_id) — the id
  is derived from exactly those fields — could order by input
  permutation. The full canonical JSON is now the final tie-breaker.
  Regression: `f1_canonical_order_total_for_ticks_sharing_event_id`.
- **F-2** `scaled_decimal` trusted a caller-supplied exponent; a huge
  positive expo was a memory DoS (`'0'.repeat(expo)`). It now returns
  `Result` and rejects |expo| > 100. Regression:
  `f2_scaled_decimal_rejects_absurd_exponent`.
- **F-3** `rfc3339_to_unix` range-validates month/day (leap-year aware),
  hour/minute/second and the UTC offset; invalid fields return `None`.
  Regression: `f3_rfc3339_rejects_out_of_range_fields`.
- **F-4** SQD adapter silently defaulted block hash, tx hash and log
  transactionHash/address/logIndex to empty/0. All identity fields now
  error when missing or empty, like number/timestamp always did.
  Regression: `f4_sqd_missing_identity_fields_error`.
- **F-5** Pyth adapter defaulted missing/unparseable/negative `conf`
  to 0, scoring the tick a perfect 10,000 bps. All three are now hard
  errors — the behaviour consistent with the adapter's treatment of
  `price`/`expo`/`publish_time` and the schema's provenance rule (a
  number without lineage does not trade). Regression:
  `f5_pyth_missing_or_invalid_conf_errors`.
- **F-6** The manifest now carries a per-source completeness
  attestation (expected vs received, chunk counts/attempts, HTTP
  outcomes, failure details) and a `verified` verdict that requires an
  all-complete attestation plus zero block gaps; `verify_archive`
  polices any `verified: true` claim against that backing. The live
  sample above is `verified: false` (Pyth incomplete). Regressions:
  `f6_unattested_archive_is_not_verified`,
  `f6_complete_attestation_marks_verified`,
  `f6_incomplete_source_blocks_verified`,
  `f6_block_gap_blocks_verified`,
  `f6_verify_rejects_verified_claim_without_backing`,
  `f6_legacy_manifest_deserialises_unverified`.

## Leverage pass (via `custom.cosmo` helper, production host)

- `qua_gates_run`: **ok: true** (mix_test exit 0 — 604 passed; cargo_test exit 0).
- `qua_secret_scan`: **ok: true**, zero findings.
- `qua_supply_chain_check`: **verdict: ok**, no unpinned dependencies.

## Honest limits

- Pyth live prices are blocked by the 401 above — an upstream availability
  finding, not hidden: the sample archive contains no Pyth ticks.
- SQD's public endpoint is best-effort (overload responses); the bounded
  sample needed 30 attempts for 10 chunks. Fine for archive replay; it is
  not a real-time feed (plan §11 already records this).
- Freshness bounds and the 500 bps tolerance are W1 defaults in the crate;
  the W3 governor is where they get loaded from `risk_limits.json`.
