<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (5/6)","sourcesHash":"cbe86c435fdb9c0a0473d754a4c9c1e357b74fa683467f814883e83e17fb2732","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/quality.rs","cosmo_host/native/trading_core/src/session.rs","cosmo_host/native/trading_core/src/source.rs","cosmo_host/native/trading_core/src/sqd_series.rs"]} -->
# cosmo_host/native/trading_core/src (5/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides pure data-quality gates, recorded-payload source adapters, SQD archive-series materialisation and health checks, and the governed paper-session lifecycle over `MarketEvent` streams.

## Interface

- `cosmo_host/native/trading_core/src/quality.rs` exports `freshness_bound_secs`, `DEFAULT_PRICE_TOLERANCE_BPS` (500), `DEFAULT_PRICE_WINDOW_SECS` (300), `FlagKind`, `DqFlag`, and gates `check_staleness`, `check_block_gaps`, `check_price_disagreement`, `check_chain_linkage`, `check_duplicate_blocks`; `check_all` calls all five with the defaults.
- `cosmo_host/native/trading_core/src/source.rs` exports trait `SourceAdapter { name, parse }`, adapters `SqdPortalAdapter`, `DiaAdapter`, `PythHermesAdapter`, `CmcAdapter`, `all_adapters()`, constants `SQD_CONFIDENCE_BPS`, `DIA_CONFIDENCE_BPS`, `CMC_CONFIDENCE_BPS`, `PYTH_FEEDS`, and `CMC_PLUME_ID`.
- `cosmo_host/native/trading_core/src/sqd_series.rs` exports `GapRange`, `ContinuityReport`, `continuity_report`, `SeriesProvenance`, `SqdSeries`, `SeriesReceipt`, `build_series`, `write_series`, `series_files`, `PortalYieldShape`, `PortalYieldObservation`, `PortalHaltReceipt`, `PortalHealthPass`, `observe_head_payload`, `observe_stream_payload`, and `portal_health_check_step`.
- `cosmo_host/native/trading_core/src/session.rs` exports `FeedState`, `FeedInput`, `FeedStatus`, `SessionConfig`, `KeyPostureReport`, `WitnessSummary`, `SessionMetrics`, `SessionReport`, `SESSION_LIMITATIONS`, and `run_session`; no external callers are shown in the given source.

## Contracts

- `quality.rs`: staleness applies only to `PriceTick` events from `pyth_hermes` (120s), `dia` (900s), or `coinmarketcap` (1800s), using `saturating_sub` and `age > bound`. Block gaps and linkage sort chain blocks per chain; gaps flag `nb > na.saturating_add(1)`, linkage checks only `checked_add(1) == nb` pairs, flags missing or mismatched `parent_hash`, and skips pairs lacking `block` data. Duplicate blocks group by `(chain, block_number)`, skipping events without a number. Price disagreement compares different-source, same-instrument pairs within the window, computes spread relative to the lower positive price, and flags pairs where either price is missing, unparseable, non-finite, or non-positive.
- `source.rs`: every `parse(raw, ingest_ts)` returns `Result<​Vec<​MarketEvent>, String>` and performs no IO in the shown code. Prices must be finite and positive; volumes finite and non-negative; required identity strings must be non-empty; wrongly-typed optional provenance, non-array SQD `transactions`/`logs`/`topics`, unknown Pyth feed ids, out-of-range `expo`, and non-positive Pyth prices are errors. SQD `parentHash` is optional only for the first block in the parse stream.
- `sqd_series.rs`: `build_series` rejects inverted ranges and ranges over 10,000,000 blocks, propagates adapter errors, and rejects zero-event payloads. `continuity_report` counts only `sqd_portal` chain blocks in range, deduplicates presence via `BTreeSet`, and derives gaps from the present set. `portal_health_check_step` returns `Err(PortalHaltReceipt)` and prints to stderr on zero events or on `Some(status != 200)` with events; `None` status does not halt a non-empty yield.
- `session.rs`: `run_session` rejects an empty `run_id`, propagates `spec.validate()` errors, contributes events only from `Present` feeds, errors on an empty combined event set, errors if ledger and standalone lesson captures diverge, and records `trial_balance_zero` as a computed boolean rather than returning an error when identities fail.

## Connections

- All four files depend on `crate::event::MarketEvent` and `EventKind`; `quality.rs` also uses `std::collections::BTreeMap`.
- `source.rs` depends on `serde_json::Value` and `crate::event::{scaled_decimal, BlockData, LogData, PriceData, TxData}`.
- `sqd_series.rs` depends on `crate::archive::{build_archive_with_completeness, sha256_hex, Manifest, SourceCompleteness}`, `crate::source::SqdPortalAdapter`, `serde`, and `std::fs` in `write_series`.
- `session.rs` depends on `crate::archive::sha256_hex`, `crate::backtest::{run_backtest, BacktestResult, BacktestSpec}`, `crate::broker::Side`, `crate::governor::RISK_LIMITS_JSON`, `crate::learning::{capture_from_receipts, EvidenceOrigin, Lesson, LessonKeyring, LessonLedger}`, `crate::money::Decimal`, and `crate::witness::{hash_hex, leaf_hash, merkle_root_of_hashes}`.

## Review notes

- Check `block_number().unwrap_or(0)` in the gap and linkage gates against duplicate or missing numbers: distinct blocks can collapse to 0 and affect sorting, gap, and contiguity verdicts.
- Check the quadratic pairwise loop in `check_price_disagreement`, including duplicate event pairs and the `round() as u32` spread conversion, for large inputs.
- Check that SQD adapter `blocks_seen` order (payload order) and the gates' sorted order give the same first-block exemption.
- In `session.rs`, verify checked `Decimal` failures only set `trial_balance_zero = false`, the drawdown string parsing path, and the sorted lesson-id comparison when duplicate ids occur.
- In `sqd_series.rs`, verify `write_series` file-write ordering, `blocks_expected` saturation at `usize::MAX`, and gap derivation when the maximum block is `u64::MAX`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/quality.rs`
- `cosmo_host/native/trading_core/src/session.rs`
- `cosmo_host/native/trading_core/src/source.rs`
- `cosmo_host/native/trading_core/src/sqd_series.rs`
