<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/6)","sourcesHash":"e1f644e3724f333c0ee08fcf3f2b70eabd0765a0aa5c9d818640a964f555af93","sourceSha":"31d85db51d05e57e782d31f8ca83a397b37d41c3","sources":["cosmo_host/native/trading_core/src/dia_series.rs","cosmo_host/native/trading_core/src/event.rs","cosmo_host/native/trading_core/src/governor.rs"]} -->
# cosmo_host/native/trading_core/src (2/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the normalized market-event schema, builds a DIA PLUME price series from an append-only poll log, and gates paper-broker execution through configurable risk limits.

## Interface

In `cosmo_host/native/trading_core/src/event.rs`: `SCHEMA_VERSION`, `EventKind`, `BlockData`, `TxData`, `LogData`, `PriceData`, and `MarketEvent` with constructors `chain_block`, `chain_tx`, `chain_log`, and `price_tick`, plus `block_number`, `price_f64`, and `to_canonical_json`. Free functions are `scaled_decimal` and `rfc3339_to_unix`, bounded by `MAX_EXPO_MAGNITUDE`. Only constructors shown create events with the private `base` helper; payload fields are otherwise public.

In `cosmo_host/native/trading_core/src/dia_series.rs`: constants `DIA_PLUME_URL`, `POLL_SCHEMA_VERSION`, `MAX_PAYLOAD_BYTES`, `MAX_POLL_RECORDS`, `MAX_LOG_BYTES`, `POLL_LOG_FILE`, `ARCHIVE_FILE`, and `MANIFEST_FILE`; `PollRecord::new` and `PollRecord::to_line`; and functions `parse_poll_log`, `append_poll_record`, `read_poll_log`, `series_events`, and `rebuild_series` returning `SeriesBuild`. `rebuild_series` calls `series_events` and `build_archive_with_completeness`; tests exercise all public functions.

In `cosmo_host/native/trading_core/src/governor.rs`: embedded `RISK_LIMITS_JSON`, validated `RiskLimits` with accessors, `from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, and `drawdown_threshold_for`; types `HaltKind`, `LessonCandidate`, and `HaltReceipt`; and `Governor` with `from_embedded_config`, `limits`, `receipts`, state queries, `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, kill-switch methods, `reset_kill_switches`, and `execute`. `Governor::new` and `pre_trade` are crate-visible only. `GovernorToken` has a private `mint`, with `mint_for_tests` under `cfg(test)`.

## Contracts

`cosmo_host/native/trading_core/src/dia_series.rs` rejects poll logs with wrong schema version or URL, out-of-order `seq`, regressing `ingest_ts`, payloads over `MAX_PAYLOAD_BYTES`, more than `MAX_POLL_RECORDS`, or a record after a blank line. `read_poll_log` checks file size against `MAX_LOG_BYTES` before reading. `append_poll_record` repeats envelope, sequence, timestamp, and record-cap checks, opens with `O_NOFOLLOW` on Unix, repairs a missing trailing newline, and writes line plus newline in one `write_all`. `series_events` counts non-200 records, unparseable bodies, and bodies parsing to other than one event as `http_failed` with no event; missing price returns `Err`. Duplicate `(event_ts, price, volume_24h)` increments `refetches` and adds no event, retaining the first event. `completeness.complete` requires zero failures and a non-empty log.

`cosmo_host/native/trading_core/src/event.rs` serializes fields in declaration order; `price_tick` IDs include source, chain, instrument, timestamp, and price string. `price_f64` returns only finite parses. `scaled_decimal` requires strict integer syntax and exponent within ±100, rendering zero as `"0"`. `rfc3339_to_unix` requires fixed-width digit fields, `T`/`t`, an explicit `Z`/`z` or `HH:MM` offset, valid calendar and clock ranges, and rejects leap seconds and naive timestamps.

`cosmo_host/native/trading_core/src/governor.rs` validates limits on parsing and deserialization: positive book, percentages in `1..=100` with halt thresholds supplied negative, tolerance `0..=10000`, and positive window. `on_tick` trips the stale-data kill once on any timestamp regression without mutating day, peak, or equity state; next-day rollover rebases from prior `last_equity` and clears only the daily halt. Daily-loss and drawdown thresholds use checked `Decimal` arithmetic; computation errors set the corresponding halt and emit a receipt. Drawdown remains latched until `owner_reset_drawdown` with a non-empty owner and non-regressing day, which rebases peak but does not clear the daily halt. `pre_trade_with_modelled` rejects, in order, global kill, stale-data kill, strategy kill, drawdown latch, daily halt, instrument halt, negative position, non-positive quantity, excessive modelled slippage, mismatched or priceless execution tick, and non-positive price; buys also check projected value via `PaperBroker::buy_pricing` against the position cap. Only after these checks does it mint an `ExecutionPermit`. `execute` retains the execution tick, runs stale and disagreement checks for that instrument, then gates using the broker's position and configured slippage before calling `broker.execute`.

## Connections

`cosmo_host/native/trading_core/src/dia_series.rs` depends on `crate::archive` for `build_archive_with_completeness`, `Manifest`, and `SourceCompleteness`, on `crate::event::MarketEvent`, and on `crate::source::{DiaAdapter, SourceAdapter}`.

`cosmo_host/native/trading_core/src/governor.rs` depends on `crate::broker::{ExecutionPermit, Fill, OrderIntent, OrderRejection, PaperBroker, Side}`, `crate::event::{EventKind, MarketEvent}`, `crate::money::Decimal`, and `crate::quality` staleness and disagreement checks. It embeds `cosmo_host/priv/trading/risk_limits.json` via `include_str!`. All three files use `serde`; `dia_series.rs` additionally uses `std::collections::BTreeSet`, filesystem, and path types.

## Review notes

Check schema-version bumps and field-order changes in `cosmo_host/native/trading_core/src/event.rs` and `cosmo_host/native/trading_core/src/dia_series.rs`, since serialization affects archive bytes and hashes. Verify any change to caps, sequence, timestamp, blank-line, or symlink handling preserves refusal before unbounded reads or writes. Review changes to the deduplication key, failed-poll accounting, and completeness derivation together. In `cosmo_host/native/trading_core/src/governor.rs`, check halt ordering, receipt deduplication keys, retained-tick replacement including the 3,600-second future-tick exception, owner-identity checks on resets, and that no new path can construct `Governor` with arbitrary limits or mint an `ExecutionPermit` outside `pre_trade_with_modelled`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/dia_series.rs`
- `cosmo_host/native/trading_core/src/event.rs`
- `cosmo_host/native/trading_core/src/governor.rs`
