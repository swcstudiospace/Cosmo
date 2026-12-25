<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (1/5)","sourcesHash":"daa0af8e4decd5c809a95ce7228811fd500e6d3ff1765cea8ea605b73bd09221","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/native/trading_core/src/archive.rs","cosmo_host/native/trading_core/src/backtest.rs","cosmo_host/native/trading_core/src/broker.rs"]} -->
# cosmo_host/native/trading_core/src (1/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides canonical market-event archives with verification, a deterministic moving-average backtest replay, and a paper broker that records simulated fills in a ledger.

## Interface

In `cosmo_host/native/trading_core/src/archive.rs`, the exported types are `SourceCompleteness`, `DqSummary`, and `Manifest`; the exported functions are `summarise_dq`, `canonical_order`, `archive_sha256`, `canonical_archive_len_capped`, `archive_bytes`, `sha256_hex`, `build_archive`, `build_archive_with_completeness`, `read_archive`, `read_archive_bounded`, and `verify_archive`, plus crate-visible `canonical_indices_and_json`. In `cosmo_host/native/trading_core/src/backtest.rs`, the exported items are `MAX_MOVING_AVERAGE_WINDOW`, `BacktestSpec` with `validate`, `OrderStatus`, `OrderOutcome`, `EquityPoint`, `BacktestResult`, and `run_backtest`. In `cosmo_host/native/trading_core/src/broker.rs`, the exported items are `Side`, `OrderIntent`, `BrokerConfig` with `validate`, `OrderRejection`, `Fill`, `Position` with `average_cost`, `PositionReport`, `PortfolioReport`, and `PaperBroker` with `new`, `config`, `ledger`, `cash`, `position_quantity`, and `report`. Within the shown code, `run_backtest` calls `canonical_indices_and_json`, `Governor::from_embedded_config`, `Governor` execution and halt methods, and `PaperBroker`; `PaperBroker::execute` and `ExecutionPermit::from_governor_token` are crate-visible, and `PaperBroker::buy_pricing` is also crate-visible.

## Contracts

`canonical_order` sorts by `event_ts`, `source`, `instrument`, `event_id`, and canonical JSON. `build_archive_with_completeness` overwrites each attestation entry's `events` count from the supplied events, computes `summarise_dq`, and sets `verified` only when the attestation is non-empty, every entry is `complete`, `attestation_consistent` succeeds, every event source is covered, and `DqSummary::is_clean` is true. `verify_archive` returns `Err` on event-count or SHA-256 mismatch, schema-version or first/last timestamp mismatch, non-canonical parsed order, recomputed `DqSummary` mismatch, or inconsistent attestation; when `manifest.verified` is true it additionally requires a non-empty all-complete covering attestation and a clean DQ summary. `read_archive_bounded` returns `Err` during line parsing once the event count exceeds the bound. `BacktestSpec::validate` rejects empty identifiers, non-positive or misordered windows, windows above `MAX_MOVING_AVERAGE_WINDOW`, non-positive quantity or cash, zero latency, tolerance above 10000, and tolerance below `slippage_bps`; it also delegates to `BrokerConfig::validate`, which rejects `fee_bps > 10000` or `slippage_bps >= 10000`. `run_backtest` rejects ticks for the selected instrument that lack a price payload, are not quoted in `USD`, or parse to a non-positive price, and records unresolved pending orders as `OrderStatus::Expired`. `PaperBroker::new` rejects invalid config and non-positive initial cash. `PaperBroker::execute` rejects permit binding mismatch, non-price-tick or wrong-instrument execution events, non-positive quantity, execution at the signal event or with an earlier timestamp, non-USD quotes, non-positive or zero-after-slippage sell prices, arithmetic failures, insufficient cash, and insufficient held quantity.

## Connections

`cosmo_host/native/trading_core/src/archive.rs` depends on `crate::event::{EventKind, MarketEvent}`, `crate::quality::check_all` and `FlagKind`, `serde`, `serde_json` in the bounded reader path shown by error conversion, and `sha2`. `cosmo_host/native/trading_core/src/backtest.rs` depends on `crate::archive::canonical_indices_and_json`, `crate::broker`, `crate::event`, `crate::governor`, `crate::money::Decimal`, `crate::quality`, `serde`, `serde_json`, and `sha2`. `cosmo_host/native/trading_core/src/broker.rs` depends on `crate::event`, `crate::ledger::{Account, Ledger, Posting}`, `crate::money::Decimal`, and `serde`. Tests in all three files construct `MarketEvent` values through `MarketEvent::price_tick` and `MarketEvent::chain_block` with `PriceData` and `BlockData`.

## Review notes

Check any change to canonical ordering, `to_canonical_json` use, or hash input framing against byte-identical rebuilds from permuted and re-read event sets. Check `received_units` for `sqd_portal`, which counts distinct `(chain, block_number)` pairs, against non-SQD sources, which count matching events. Check serde defaults on `Manifest::verified`, `Manifest::completeness`, `Manifest::dq`, `DqSummary::duplicate_block`, and `SourceCompleteness::events`, because `verify_archive` recomputes several of these values. Check the streamed `run_hash` field order and per-field serialization in `run_backtest`, the `saturating_add` latency calculation, governor halt clearing, and the marking-overflow path that reuses the last marked equity. In the broker, check ceiling versus truncating arithmetic, precomputation before `Ledger::append_transaction`, partial-sell cost removal, and every bound field compared in `PaperBroker::execute`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/archive.rs`
- `cosmo_host/native/trading_core/src/backtest.rs`
- `cosmo_host/native/trading_core/src/broker.rs`
