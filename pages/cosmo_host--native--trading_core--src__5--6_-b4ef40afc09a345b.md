<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (5/6)","sourcesHash":"5b965ce868182dca91b9ef6deafa823a43bd242fbb7f37f8ae053fe9f9590799","sourceSha":"4c31085bdc0a2df1c4aaf1134505fca5159ba40c","sources":["cosmo_host/native/trading_core/src/quality.rs","cosmo_host/native/trading_core/src/session.rs","cosmo_host/native/trading_core/src/shadow_session.rs","cosmo_host/native/trading_core/src/source.rs"]} -->
# cosmo_host/native/trading_core/src (5/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part provides data-quality checks, governed paper and shadow session runners, and recorded-payload source adapters for normalised market events.

## Interface

- `cosmo_host/native/trading_core/src/quality.rs` exports `freshness_bound_secs`, `DEFAULT_PRICE_TOLERANCE_BPS` (500), `DEFAULT_PRICE_WINDOW_SECS` (300), `FlagKind`, `DqFlag`, `check_staleness`, `check_block_gaps`, `check_price_disagreement`, `check_chain_linkage`, `check_duplicate_blocks`, and `check_all`, which calls the five gates in that order.
- `cosmo_host/native/trading_core/src/session.rs` exports `FeedState`, `FeedInput`, `FeedStatus`, `SessionConfig`, `KeyPostureReport`, `WitnessSummary`, `SessionMetrics`, `SessionReport`, `SESSION_LIMITATIONS`, and `run_session(config, feeds, keyring) -> Result<​SessionReport, String>`.
- `cosmo_host/native/trading_core/src/shadow_session.rs` exports `P3_ARTEFACT_TREE`, `SeriesKind`, `SeriesIdentity`, `EvaluationRecord`, `ShadowReport`, `MAX_SHADOW_TICKS` (10,000), `SHADOW_LIMITATIONS`, `resolved`, `refuse_p3_path`, `load_series`, `permit_ref`, and `run_shadow_session`; within the given sources it calls `session::run_session` once per prefix.
- `cosmo_host/native/trading_core/src/source.rs` exports trait `SourceAdapter { name, parse(raw, ingest_ts) }`, adapters `SqdPortalAdapter`, `DiaAdapter`, `PythHermesAdapter`, `CmcAdapter`, `PYTH_FEEDS`, `CMC_PLUME_ID`, confidence constants, and `all_adapters()` returning all four boxed.

## Contracts

- Quality gates take `&[MarketEvent]` and return `Vec<​DqFlag>` without changing the input. `check_staleness` only flags `PriceTick` events whose source has a bound (`pyth_hermes` 120s, `dia` 900s, `coinmarketcap` 1800s; others none) and whose `now_ts.saturating_sub(event_ts)` exceeds it.
- `check_block_gaps` groups `ChainBlock` events by `chain`, sorts by `block_number().unwrap_or(0)`, and emits one flag per adjacent pair with `nb > na.saturating_add(1)`. `check_chain_linkage` only inspects pairs with `na.checked_add(1) == Some(nb)` where both blocks have `block` data: a missing `parent_hash` or one unequal to the previous `hash` yields `ChainLinkBreak`. `check_duplicate_blocks` groups only blocks with `Some(block_number)` by `(chain, number)` and emits one flag when count exceeds 1.
- `check_price_disagreement` only pairs different sources for the same instrument within `window_secs` using saturating timestamp differences. If either `price_f64()` is missing or not `> 0.0`, it emits a `PriceDisagreement` naming the unusable price; otherwise it computes `((hi-lo)/lo*10000).round() as u32` against the lower price and flags when greater than `tolerance_bps`.
- `run_session` returns `Err` for a blank `run_id`, for `config.spec.validate()` failure, when assembled `events.is_empty()`, or when ledger and standalone lesson-capture IDs diverge after sorting. Only `FeedState::Present` feeds contribute cloned events, but every feed produces a `FeedStatus`. It always sets `mode` to `"paper"`.
- `load_series` refuses P3 paths, reads `archive.jsonl` and `manifest.json`, calls `verify_archive` then `read_archive`, and for `SqdSeries` also requires parseable `series.json` continuity gaps. `run_shadow_session` returns `Err` for a blank `run_id`, failed `spec.validate()`, more than `MAX_SHADOW_TICKS` ticks, or fewer ticks than `spec.long_window`. Prefixes are cut by pointer position in canonically ordered events, not by timestamp.
- Adapters return `Err(String)` rather than partial events for error bodies, missing or empty required identity strings, non-array SQD `transactions`/`logs`, wrongly typed optional string fields or log topics, unknown Pyth feed IDs, out-of-`i32` Pyth `expo`, missing/negative/unparseable Pyth `conf`, and non-finite or non-positive prices. Volumes must be finite and non-negative. SQD `parentHash` is optional only for the first block in a parse stream and required non-empty thereafter.

## Connections

- All four files depend on `crate::event::{EventKind, MarketEvent}`; `quality.rs` also uses `std::collections::BTreeMap`.
- `session.rs` depends on `crate::archive::sha256_hex`, `crate::backtest::{run_backtest, BacktestResult, BacktestSpec}`, `crate::broker::Side`, `crate::governor::RISK_LIMITS_JSON`, `crate::learning`, `crate::money::Decimal`, `crate::witness`, and `serde`/`serde_json`.
- `shadow_session.rs` depends on `crate::archive::{read_archive, verify_archive, Manifest, canonical_order, build_archive in tests}`, `crate::ledger::{Account, Ledger, Posting}`, `crate::session`, `crate::sqd_series::GapRange`, and `std::path::Path`; its `load_series` performs filesystem reads.
- `source.rs` depends on `serde_json::Value` and `crate::event::{scaled_decimal, BlockData, LogData, MarketEvent, PriceData, TxData}` including `rfc3339_to_unix`.

## Review notes

- Check changes to saturating or checked arithmetic in `quality.rs` against `i64::MIN`/`MAX` timestamps and `u64::MAX` block numbers, and keep gap, duplicate, and linkage gates distinct for non-contiguous or duplicated blocks.
- Check that any new source string is consistently handled by `freshness_bound_secs`, adapters, and session feed records, since an unlisted source has no staleness bound.
- Check `session.rs` accounting changes against `trial_balance_closes`, which returns `false` on any checked-arithmetic failure, and against lesson-ID divergence detection.
- Check `shadow_session.rs` path changes through `normalise` and `resolve_existing_bounded` (40-hop bound), attribution changes against the previous-outcomes diff, and ledger posting changes against `Ledger::append_transaction` and `trial_balance()`.
- Check adapter changes for present-but-wrongly-typed fields, since several paths intentionally error instead of treating them as absent.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/quality.rs`
- `cosmo_host/native/trading_core/src/session.rs`
- `cosmo_host/native/trading_core/src/shadow_session.rs`
- `cosmo_host/native/trading_core/src/source.rs`
