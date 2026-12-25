<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (1/5)","sourcesHash":"47439d15e2938393b847af064f26b66701c0c016114f6d0bdd85bac8f7c4c70b","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/trading_core/src/archive.rs","cosmo_host/native/trading_core/src/backtest.rs","cosmo_host/native/trading_core/src/broker.rs","cosmo_host/native/trading_core/src/event.rs"]} -->
# cosmo_host/native/trading_core/src (1/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module defines normalised market events, their canonical archive and verification, a paper broker, and a deterministic moving-average backtest over archived ticks.

## Interface

- `cosmo_host/native/trading_core/src/event.rs`: `SCHEMA_VERSION`, `EventKind`, `BlockData`, `TxData`, `LogData`, `PriceData`, `MarketEvent` with constructors `chain_block`, `chain_tx`, `chain_log`, `price_tick`, plus `block_number`, `price_f64`, `to_canonical_json`, `scaled_decimal`, `rfc3339_to_unix`, `MAX_EXPO_MAGNITUDE`.
- `cosmo_host/native/trading_core/src/archive.rs`: `SourceCompleteness`, `DqSummary` (`is_clean`, `total`), `Manifest`, `summarise_dq`, `canonical_order`, `archive_sha256`, `canonical_archive_len_capped`, `archive_bytes`, `sha256_hex`, `build_archive`, `build_archive_with_completeness`, `read_archive`, `read_archive_bounded`, `verify_archive`; `canonical_indices_and_json` is `pub(crate)` and used by `backtest.rs`.
- `cosmo_host/native/trading_core/src/broker.rs`: `Side`, `OrderIntent`, `BrokerConfig::validate`, `OrderRejection`, `Fill`, `Position::average_cost`, `PositionReport`, `PortfolioReport`, `PaperBroker` (`new`, `config`, `ledger`, `cash`, `position_quantity`, `report`), `ExecutionPermit::from_governor_token` (`pub(crate)`); `PaperBroker::execute` and `buy_pricing` are `pub(crate)`.
- `cosmo_host/native/trading_core/src/backtest.rs`: `MAX_MOVING_AVERAGE_WINDOW`, `BacktestSpec` (`validate`), `OrderStatus`, `OrderOutcome`, `EquityPoint`, `BacktestResult`, `run_backtest`. Within the shown code, `run_backtest` calls `Governor::execute`; direct `PaperBroker::execute` calls appear only via `ExecutionPermit::for_tests` in tests.

## Contracts

- `event.rs`: serialisation emits fields in declaration order; `price_tick` IDs embed source, chain, instrument, `event_ts`, and price string. `scaled_decimal` rejects exponents outside ±100 and non-strict integer input, returns `"0"` for zero. `rfc3339_to_unix` returns `None` for malformed width, out-of-range calendar/clock/offset fields, or leap seconds.
- `archive.rs`: canonical order sorts by `event_ts`, `source`, `instrument`, `event_id`, then canonical JSON. `build_archive_with_completeness` overwrites each attestation `events` count from the event set; `verified` requires non-empty, all-complete, consistent, source-covering attestation and clean `summarise_dq`. `received_units` counts distinct `(chain, block_number)` for `sqd_portal`, otherwise event count. `verify_archive` errors on count mismatch, SHA-256 mismatch, recomputed `DqSummary` mismatch, inconsistent attestation when present, and any `verified` claim lacking backing. `read_archive_bounded` errors during parsing once `max_events` is exceeded; empty lines are skipped in both read and count paths.
- `broker.rs`: `execute` rejects on permit binding mismatch across order, strategy, instrument, side, quantity, and execution event; non-price-tick or wrong-instrument execution; non-positive quantity; execution strictly before signal or identical to signal event; non-USD quote; non-positive or zero-after-slippage sell price; insufficient cash; insufficient position. Post-ledger values are computed before `append_transaction` in both buy and sell paths.
- `backtest.rs`: `validate` rejects empty IDs, non-positive or misordered/oversized windows, non-positive quantity/cash, `latency_events == 0`, tolerance above 10000, and tolerance below `slippage_bps`. `run_backtest` rejects non-USD, missing, or non-positive tick prices; schedules execution at `index.saturating_add(latency_events)`; unresolved pending orders become `Expired`.

## Connections

- `archive.rs` depends on `crate::event`, `crate::quality::check_all`, `serde`, `sha2`.
- `backtest.rs` depends on `crate::archive`, `crate::broker`, `crate::event`, `crate::governor`, `crate::money::Decimal`, `crate::quality`, `serde_json`, `sha2`.
- `broker.rs` depends on `crate::event`, `crate::governor::GovernorToken`, `crate::ledger`, `crate::money::Decimal`.
- `event.rs` depends only on `serde` in the shown code.

## Review notes

- Check any change to field order, `event_id` construction, or canonical ordering in `event.rs`/`archive.rs` against archive hash stability and `verify_archive`.
- Check `DqSummary` additions against both `summarise_dq` recomputation and legacy manifest defaults, and `received_units` against attestation stamping.
- Check rounding direction (`checked_add`, `mul_ratio_ceil`, `proportional_ceil`, `div_u64_ceil`) in `broker.rs`/`backtest.rs` fills, fees, and cost removal.
- Check permit binding fields and the `pub(crate)` visibility of `PaperBroker::execute` whenever governor or broker signatures change.
- Check legacy `BacktestSpec` deserialisation: absent tolerance migrates to `slippage_bps` with `legacy_slippage_tolerance_defaulted`; explicit `0` is preserved.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/archive.rs`
- `cosmo_host/native/trading_core/src/backtest.rs`
- `cosmo_host/native/trading_core/src/broker.rs`
- `cosmo_host/native/trading_core/src/event.rs`
