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
  (pure Elixir; since the round-2 fix pass it applies the *same* verdict
  rules as the Rust verifier — count + SHA-256 + DQ-summary recomputation +
  completeness cross-checks + the `verified`-claim rules), with tests.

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
- Build #1 SHA-256: `4b9ec16c574a96243c4cf763eaf62f0df87342120afb5793cef1d740b9848146`
- Build #2 SHA-256: `4b9ec16c574a96243c4cf763eaf62f0df87342120afb5793cef1d740b9848146`
- Byte-identical (`cmp` clean on both archive and manifest);
  `build_sample verify` OK.
- (The hash changed in the round-2 fix pass: the `price_tick` event id
  now incorporates chain + canonical price — finding F-1 — so the
  canonical archive bytes legitimately differ from the round-1 build
  of the same envelope. Event count and per-source counts are
  unchanged.)

**Manifest completeness (F-6 form, hardened by the round-2 pass —
see below):** the manifest records a per-source completeness entry
(expected vs received vs contributed events) and a `verified` verdict.
Since F-13 the build derives every completeness count **from the
payload files themselves** (parse outcomes, the SQD payload's own
contiguous block range, event counts) — `meta.json` is an operator
note and is not an input to the verdict.

| Source | Expected | Received | Complete |
| --- | --- | --- | --- |
| SQD Portal | 1,000 blocks | 1,000 blocks (payload range 114380947..114381946, contiguous) | yes |
| DIA | 1 | 1 (payload parses) | yes |
| Pyth Hermes | 4 feeds | 0 (payload unparseable — the HTTP 401 body) | **no** |
| CoinMarketCap | 1 | 1 (payload parses) | yes |

**Data-quality outcome recorded in the manifest (F-14):** stale 0,
block_gap 0, price_disagreement 0, chain_link_break 0 — the live
sample's 1,000 SQD blocks link parent-to-hash cleanly and the DIA/CMC
ticks are fresh and in agreement.

- Manifest `verified`: **false** — honestly so: the Pyth fetch was
  incomplete (the 401 above), so this sample archive is **not**
  verified, and the manifest now says so itself instead of letting a
  self-consistent hash imply trust the fetch never earned.
- **Trust boundary (F-13):** verification proves the archive's
  internal consistency against its payloads — not the authenticity of
  the payloads' origin (nothing is signed). Origin trust rests on
  per-source provenance plus the DQ gates above.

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

- `cargo test` (trading_core): **exit 0 — 38 passed, 0 failed** (16 at
  W1 landing + 11 round-1 regression tests + 11 round-2 regression
  tests — 37 in the lib, 1 in the `build_sample` bin);
  clippy `--all-targets -- -D warnings` clean.
- `cargo test` (cosmo_native, now depending on trading_core): exit 0.
- `mix test` (full host suite, estate toolchain Elixir 1.20.5 / OTP 29):
  **exit 0 — 612 passed** (604 baseline + 8 trading mirror tests, 5 of
  them added by the round-2 pass).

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

## PR #246 review fixes — round 2 (re-review 0/5, 11 findings)

- **F-1 residual (major)** The canonical-JSON tie-breaker made the
  *order* total, but two distinct ticks could still share an
  `event_id`. The `price_tick` id now incorporates chain + canonical
  price (`<source>:<chain>:<instrument>:price:<ts>:<price>`), so
  distinct ticks have distinct ids; the tie-breaker remains for
  residual named-key ties. Regression:
  `f1r_price_tick_event_id_includes_chain_and_price` (event.rs); the
  round-1 archive test was updated to the new id semantics.
- **F-2 residual / F-11** `scaled_decimal` still *stripped* non-digit
  characters (so `"12a3"` silently became 123) and rendered zero with
  a positive exponent as leading zeros (`"0"`, expo 2 → `"000"`). It
  now validates strict integer syntax (optional `-`, digits only) and
  renders zero as `"0"` at any exponent. The ±100 expo bound (F-2)
  stands. Regression: `f11_scaled_decimal_strict_syntax_and_zero`.
- **F-3 residual** Range checks stood, but parsing was still lax:
  extra date/time segments were ignored, signed/unpadded fields and
  junk fractional seconds slipped through, five-digit years accepted.
  The parser now enforces exact RFC 3339 field widths, digit-only
  fields, exact segment counts, digit-only fractional seconds, and
  checked final arithmetic. Regression:
  `f3r_rfc3339_rejects_lax_syntax`.
- **F-7 (major)** `verify_archive` trusted the attestation's flags.
  Every entry is now cross-checked against the archive itself
  (stamped per-source event counts, received units, complete ⇒
  expected == received), and a `verified` claim additionally requires
  coverage of every source in the archive. Flipping `verified` + a
  source's `complete` over a recorded shortfall is detected.
  Regressions: `f7_verify_rejects_flipped_complete_over_shortfall`,
  `f7_verify_rejects_doctored_counts`.
- **F-8** Pyth `expo` was cast `as i32` before the bound check, so
  4294967296 wrapped to 0 and was accepted with wrong scaling. Now a
  checked `i32::try_from` with an error on overflow. Regression:
  `f8_pyth_expo_out_of_i32_range_errors`.
- **F-9 / F-12 (major)** The Elixir `Manifest.verify/2` checked only
  count + SHA-256 — a split-brain verifier that accepted archives the
  Rust verifier rejects. It now applies the same rules in the same
  order (count, hash, DQ-summary recomputation, attestation
  cross-checks, `verified`-claim rules incl. coverage and DQ-clean).
  Regressions (Elixir): `f9_manifest_claiming_verified_without_attestation_is_rejected`,
  `f12_falsely_verified_manifest_is_rejected_like_rust`,
  `f12_verified_claim_over_block_gap_is_rejected`,
  `f12_doctored_dq_summary_is_rejected`,
  `f12_honest_verified_and_unverified_manifests_pass`.
- **F-10** DIA (and CMC, same pattern) stored `Price` via
  `Value::to_string()` with no validation — string prices kept their
  JSON quotes; zero/negative/non-numeric passed. Both adapters now
  validate at the boundary (numeric, finite, > 0) and store the
  canonical decimal string. Regression:
  `f10_dia_cmc_prices_validated_and_canonical`.
- **F-13 (major)** The `verified` verdict was self-attested from the
  unsigned, editable `meta.json`. `build_sample build` now derives
  completeness from the payloads themselves (parse outcomes, SQD
  block-range contiguity computed from the payload, event counts);
  `meta.json` remains only as the ingest-ts carrier and an operator
  note. The trust boundary is stated in the `build_sample` and
  archive module docs and in the Live sample section above.
  Regression: `f13_completeness_derived_from_payloads_not_meta`
  (a lying meta changes nothing in the manifest — byte-identical).
- **F-14 (major)** DQ gates and chain integrity are now wired into
  build + verify. Chosen behaviour: flagged events stay in the
  archive, the manifest records the DQ outcome (`dq` counts by flag
  type), and a `verified` verdict requires zero flags of every kind —
  block gaps, chain-link breaks, stale and disagreeing ticks alike;
  `verify_archive` recomputes the summary and rejects a doctored one.
  SQD parent linkage is validated by the new
  `quality::check_chain_linkage` gate. Regressions:
  `f14_chain_linkage_flags_broken_parent` (quality),
  `f14_verified_requires_clean_dq`, `f14_chain_link_break_blocks_verified`
  (archive).

## Leverage pass (via `custom.cosmo` helper, production host)

- `qua_gates_run`: **ok: true** (mix_test exit 0 — 604 passed on the
  production main tree; cargo_test exit 0). Re-run for the round-2
  pass with the same result; the worktree's own suites (612 mix /
  38 cargo) are recorded under Test results above.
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
