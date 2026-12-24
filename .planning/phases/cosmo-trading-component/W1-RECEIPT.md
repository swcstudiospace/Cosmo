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
- (Round-3 re-check, 2026-12-24: rebuilt twice again from the same
  envelope — byte-identical, archive SHA-256 **unchanged** at
  `4b9ec16c…` (no event-format change in round 3). The manifest gained
  the `duplicate_block` DQ field (0 on this sample) and the SQD
  completeness detail now records the requested-range attestation
  (F-15). The Elixir mirror verifies the real sample archive +
  manifest: `:ok`.)

**Manifest completeness (F-6 form, hardened by the round-2 and
round-3 passes — see below):** the manifest records a per-source
completeness entry (expected vs received vs contributed events) and a
`verified` verdict. Since F-13 the build derives the completeness
counts **from the payload files themselves** (parse outcomes, event
counts) — `meta.json`'s fetch-outcome claims are an operator note and
are not an input to the verdict. The one deliberate exception since
round 3 (F-15): the SQD *expected* count is the **requested range**
recorded at fetch time (`sqd.from_block`/`sqd.to_block` in meta.json,
an operator-supplied build input like `ingest_ts`), because a payload
cannot state what was requested of it — deriving expected from the
payload's own span made the verdict tautological.

| Source | Expected | Received | Complete |
| --- | --- | --- | --- |
| SQD Portal | 1,000 blocks | 1,000 blocks (requested range 114380947..114381946 — since round 3 (F-15) expected is the *requested* range recorded at fetch time, and the received span matches it exactly) | yes |
| DIA | 1 | 1 (payload parses) | yes |
| Pyth Hermes | 4 feeds | 0 (payload unparseable — the HTTP 401 body) | **no** |
| CoinMarketCap | 1 | 1 (payload parses) | yes |

**Data-quality outcome recorded in the manifest (F-14):** stale 0,
block_gap 0, price_disagreement 0, chain_link_break 0, duplicate_block
0 (the fifth count added in round 3, F-19) — the live sample's 1,000
SQD blocks link parent-to-hash cleanly and the DIA/CMC ticks are fresh
and in agreement.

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

- `cargo test` (trading_core): **exit 0 — 47 passed, 0 failed** (38 at
  the round-2 head + 9 round-3 regression tests — 44 in the lib, 3 in
  the `build_sample` bin);
  clippy `--all-targets -- -D warnings` clean.
- `cargo test` (cosmo_native, now depending on trading_core): exit 0.
- `mix test` (full host suite, estate toolchain Elixir 1.20.5 / OTP 29):
  **exit 0 — 616 passed** (612 at the round-2 head + 4 round-3 trading
  mirror tests).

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

## PR #246 review fixes — round 3 (8 genuine findings; F-1/F-2/F-3/F-7/F-8 stale carries rebutted on the PR, untouched here)

- **F-15 (major)** SQD completeness was tautological: expected was
  derived from the payload's own min/max span, so any contiguous
  sub-range attested complete. Expected now comes from the **requested
  range** recorded at fetch time (`meta.json` `sqd.from_block` /
  `sqd.to_block` — operator-supplied build inputs, like `ingest_ts`),
  and complete requires the received span's endpoints to match the
  requested start/end exactly; an unrecorded range attests nothing.
  Regression: `f15_sqd_completeness_measured_against_requested_range`
  (build_sample). The live sample's requested range is
  114380947..114381946 and the payload covers it exactly — still
  complete, now meaningfully.
- **F-16 / F-25 (major)** `PythHermesAdapter` accepted zero/negative
  prices (zero merely zeroed confidence; negative rendered into a
  pushed tick). It now applies the same rule as DIA/CMC — a
  non-positive or unparseable price is an error. Regression:
  `f16_pyth_non_positive_price_errors`.
- **F-17 / F-24 (major)** The Elixir `Manifest.verify/2` accepted any
  JSON object per archive line (`{"event":1}` verified) while the
  Rust verifier rejects schema-invalid events. The mirror now
  validates the event schema essentials on decode: envelope fields
  with types, `kind` in the closed enum, and the kind's payload
  present with its required typed fields. The pre-existing Elixir
  test that asserted `{"event":1}` verifies was corrected to use real
  events (it encoded the bug). Regressions (Elixir):
  `f17_schema_invalid_event_lines_are_rejected_like_rust`; the mirror
  also verifies the real 3,076-event sample archive (`:ok`).
- **F-18 / F-23 (major)** SQD `parentHash` was optional, and the
  linkage gate skipped pairs whose next block had none — omitting it
  defeated linkage. Design chosen: the adapter knows each block's
  position in its own parse stream, so `parentHash` is a **required
  identity field for every block except the first block of the
  archived range** (missing/non-string/empty errors at parse), and
  the linkage gate now treats a missing parent hash inside a
  contiguous range as a **chain-link break**, never a skip. The
  Elixir mirror counts it identically. Regressions:
  `f18_sqd_parent_hash_required_after_first_block` (source),
  `f18_missing_parent_inside_range_is_a_break` (quality),
  `f18_missing_parent_hash_inside_contiguous_range_is_a_link_break`
  (Elixir). The round-2 `f14` gapped-pair case was updated to the new
  semantics (its "missing parentHash is uncheckable" expectation was
  the F-18 bug).
- **F-19 (minor)** `build_sample` counted SQD received deduplicated
  by block number while the archive counted chain_block events
  including duplicates — a repeated block line made them disagree.
  One rule now: `archive::received_units` deduplicates by (chain,
  block number), the Elixir mirror likewise, and the duplication
  itself surfaces as a new `duplicate_block` DQ count (new
  `FlagKind::DuplicateBlock` gate; `DqSummary.duplicate_block`,
  serde-defaulted for legacy manifests) that blocks `verified`.
  Regressions: `f19_received_units_dedupe_duplicate_blocks`
  (archive), `f19_duplicate_block_numbers_flagged` (quality),
  `f19_build_counts_distinct_blocks_and_flags_duplicates`
  (build_sample), `f19_duplicate_block_numbers_count_in_dq_summary`
  (Elixir).
- **F-20 (minor)** `SqdPortalAdapter` silently treated
  present-but-non-array `transactions`/`logs` as empty (dropping
  events, recording tx_count 0). Present-but-wrong-type is now an
  error; absent still defaults. Regression:
  `f20_sqd_non_array_transactions_or_logs_error`.
- **F-21 (minor)** Elixir `check_attestation` assumed every
  completeness entry is a map — a non-object entry raised instead of
  returning a verdict. Entries are now shape-validated (object with
  string `source`, non-negative integer `received`, boolean
  `complete`, typed `events`/`expected` when present); malformed
  entries yield `{:error, ...}`. Regression (Elixir):
  `f21_malformed_completeness_entries_yield_errors_not_raises`.
- **F-22 (minor)** The quality gates used unchecked arithmetic on
  deserialised values (`now_ts - event_ts`, `(a - b).abs()`,
  `na + 1`) — crafted i64::MIN/MAX / u64::MAX inputs could panic in
  debug or wrap in release. All gate arithmetic is now
  checked/saturating (staleness, block gaps, disagreement window,
  linkage contiguity); the audit of archive.rs/source.rs found no
  other unchecked arithmetic on deserialised data (Pyth confidence
  already used `saturating_mul`; `rfc3339_to_unix` already checked).
  Regression: `f22_gates_survive_extreme_values`.

## Leverage pass (via `custom.cosmo` helper, production host)

- `qua_gates_run`: **ok: true** (mix_test exit 0 — 604 passed on the
  production main tree; cargo_test exit 0). Re-run for the round-2
  pass with the same result; the worktree's own suites (612 mix /
  38 cargo) are recorded under Test results above. Re-run for the
  round-3 pass: **ok: true** again (mix_test exit 0 — 604 passed on
  the production main tree; cargo_test exit 0); the worktree's own
  suites (616 mix / 47 cargo) are recorded under Test results above.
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
