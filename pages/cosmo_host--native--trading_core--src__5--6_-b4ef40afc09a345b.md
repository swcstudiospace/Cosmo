<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (5/6)","sourcesHash":"c3a46046be98138697df219094ef0d553ee7f1f8067cdbbbc8313f4d38398d32","sourceSha":"9a3a07cb8cd2c79d48c112a192df15d56e13b662","sources":["cosmo_host/native/trading_core/src/quality.rs","cosmo_host/native/trading_core/src/session.rs","cosmo_host/native/trading_core/src/shadow_session.rs","cosmo_host/native/trading_core/src/source.rs"]} -->
# cosmo_host/native/trading_core/src (5/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides data-quality checks over market events, governed paper and shadow session runners, and parsers that convert recorded source payloads into normalised events.

## Interface (exported names and what calls them)

- In `cosmo_host/native/trading_core/src/quality.rs`: `freshness_bound_secs`, `DEFAULT_PRICE_TOLERANCE_BPS`, `DEFAULT_PRICE_WINDOW_SECS`, `FlagKind`, `DqFlag`, `check_staleness`, `check_block_gaps`, `check_price_disagreement`, `check_chain_linkage`, `check_duplicate_blocks`, and `check_all`. Within the supplied sources, `check_all` calls the five individual checks; other calls are from its test module.
- In `cosmo_host/native/trading_core/src/session.rs`: `FeedState`, `FeedInput`, `FeedStatus`, `SessionConfig`, `KeyPostureReport`, `WitnessSummary`, `SessionMetrics`, `SessionReport`, `SESSION_LIMITATIONS`, and `run_session`. `run_shadow_session` in `cosmo_host/native/trading_core/src/shadow_session.rs` calls `run_session` once per evaluation prefix.
- In `cosmo_host/native/trading_core/src/shadow_session.rs`: `P3_ARTEFACT_TREE`, `SeriesKind`, `SeriesIdentity`, `EvaluationRecord`, `ShadowReport`, `MAX_SHADOW_TICKS`, `SHADOW_LIMITATIONS`, `resolved`, `refuse_p3_path`, `load_series`, `permit_ref`, and `run_shadow_session`. Within the supplied sources, callers are its tests.
- In `cosmo_host/native/trading_core/src/source.rs`: the `SourceAdapter` trait (`name`, `parse`), `SqdPortalAdapter`, `DiaAdapter`, `PythHermesAdapter`, `CmcAdapter`, `all_adapters`, `PYTH_FEEDS`, `CMC_PLUME_ID`, and the `SQD_CONFIDENCE_BPS`, `DIA_CONFIDENCE_BPS`, and `CMC_CONFIDENCE_BPS` constants. Within the supplied sources, adapters are called by tests.

## Contracts (invariants and failure behaviour the code enforces)

- `quality.rs` returns flags and does not modify the input slice. Staleness applies only to `PriceTick` events whose source has a bound: `pyth_hermes` 120s, `dia` 900s, `coinmarketcap` 1800s; age uses `saturating_sub` and must exceed the bound. Block-gap and chain-linkage checks group `ChainBlock` events by chain, sort by `block_number().unwrap_or(0)`, and use saturating or checked addition. Price disagreement compares only different-source ticks for one instrument within the window; unusable, non-finite, or non-positive prices produce a `PriceDisagreement` flag, and usable spreads are computed relative to the lower price. Chain linkage checks only contiguous pairs and flags missing or mismatched parent hashes; pairs where either event lacks block data are skipped. Duplicate detection groups only events with `Some(block_number())` and emits one flag per duplicated `(chain, number)`.
- `session.rs::run_session` returns `Err` for an empty `run_id`, a failed `spec.validate()`, no contributed events, a failed backtest, or divergence between ledger-recorded and standalone-captured lesson ids. Only `FeedState::Present` feeds contribute events; every feed produces a `FeedStatus`. `trial_balance_closes` returns `false` if checked cash or fee arithmetic fails, rather than returning an error.
- `shadow_session.rs::load_series` refuses paths resolving inside `P3_ARTEFACT_TREE`, then verifies the archive against its manifest before reading events or, for `SqdSeries`, `series.json` gaps. `run_shadow_session` returns `Err` for an empty `run_id`, invalid spec, more than `MAX_SHADOW_TICKS` ticks, or fewer ticks than `long_window`. Prefixes are selected by position in canonically ordered events, not by timestamp comparison.
- `source.rs` parsers return `Result<​_, String>` and error on malformed JSON, error bodies, missing required identity fields, wrongly typed present fields, non-array `transactions`/`logs`, invalid prices, and invalid volumes. SQD `parentHash` is optional only for the first parsed block; later blocks require a non-empty string parent hash. Pyth requires known feed ids, integer price/confidence/exponent fields, an exponent convertible to `i32`, non-negative confidence, and positive raw price.

## Connections (what it depends on)

- `quality.rs` depends on `crate::event::{EventKind, MarketEvent}` and `std::collections::BTreeMap`.
- `session.rs` depends on `crate::archive::sha256_hex`, `crate::backtest`, `crate::broker::Side`, `crate::event::MarketEvent`, `crate::governor::RISK_LIMITS_JSON`, `crate::learning`, `crate::money::Decimal`, `crate::witness`, and `serde`.
- `shadow_session.rs` depends on `crate::archive`, `crate::backtest::BacktestSpec`, `crate::broker::Side`, `crate::event`, `crate::learning::LessonKeyring`, `crate::ledger`, `crate::money::Decimal`, `crate::session`, `crate::sqd_series::GapRange`, `serde`, and filesystem path handling.
- `source.rs` depends on `serde_json::Value` and `crate::event::{scaled_decimal, BlockData, LogData, MarketEvent, PriceData, TxData}`.

## Review notes (what to check when it changes)

- Check changes to freshness bounds, tolerance, window, or spread rounding, because outcomes change by source name and instrument grouping.
- Check the `unwrap_or(0)` handling in block-gap and linkage checks against duplicate or missing block numbers, since duplicate detection excludes missing numbers but the other two do not.
- Check `session.rs` hash inputs and lesson-id comparison when serialisation, keyring, receipt, or lesson shapes change, because divergence is an error.
- Check shadow stepping when event ordering, duplicate timestamps, or duplicate event ids change; attribution diffs outcomes against the previous prefix and outcome precedence is filled, then rejected, then final-step expired, then signal, then hold.
- Check `refuse_p3_path` and `resolved` for relative, `..`, and symlink routes, and check adapter changes field by field for required-versus-optional and present-but-wrongly-typed behaviour.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/quality.rs`
- `cosmo_host/native/trading_core/src/session.rs`
- `cosmo_host/native/trading_core/src/shadow_session.rs`
- `cosmo_host/native/trading_core/src/source.rs`
