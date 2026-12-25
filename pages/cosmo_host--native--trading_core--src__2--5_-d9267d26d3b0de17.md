<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/5)","sourcesHash":"7c99de82b42eaba43a34f1333109a1ad96cc478e7cb7695b09ca122c3dba8f0a","sourceSha":"ab1cd935e107ff09ef9cd90f98abebf86ffc20ad","sources":["cosmo_host/native/trading_core/src/event.rs","cosmo_host/native/trading_core/src/governor.rs"]} -->
# cosmo_host/native/trading_core/src (2/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase defines the normalised market-event schema and enforces paper-trading risk limits before orders reach the broker.

## Interface

In `cosmo_host/native/trading_core/src/event.rs`: `SCHEMA_VERSION`, `EventKind` (`ChainBlock`, `ChainTx`, `ChainLog`, `PriceTick`), payload structs `BlockData`, `TxData`, `LogData`, `PriceData`, and `MarketEvent` with public fields. `MarketEvent::chain_block`, `chain_tx`, `chain_log`, and `price_tick` construct events; `block_number`, `price_f64`, and `to_canonical_json` read them. Free functions are `scaled_decimal` and `rfc3339_to_unix`, with `MAX_EXPO_MAGNITUDE`. Within the supplied sources these constructors are called by the module tests and by `cosmo_host/native/trading_core/src/governor.rs` tests; no other production call site is shown.

In `cosmo_host/native/trading_core/src/governor.rs`: `RISK_LIMITS_JSON`, `GovernorToken`, `RiskLimits` with getters, `from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, and `drawdown_threshold_for`; `HaltKind`, `LessonCandidate`, `HaltReceipt`, and `Governor`. `Governor::from_embedded_config` is the public constructor; `Governor::new` and `pre_trade` are `pub(crate)`. Public operations are `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, `trip_global_kill`, `trip_strategy_kill`, `trip_stale_data_kill`, `reset_kill_switches`, `execute`, plus `limits`, `receipts`, `is_daily_halted`, `is_drawdown_latched`, and `is_instrument_halted`. `Governor::execute` calls the private `pre_trade_with_modelled`, which mints `ExecutionPermit::from_governor_token` after checks pass, then calls `PaperBroker::execute`.

## Contracts

`MarketEvent` constructors stamp `schema_version = SCHEMA_VERSION`, set exactly one payload field, and leave the others `None`. Event IDs are formatted strings: blocks by block number, transactions by hash, logs by transaction hash and log index, price ticks by source, chain, instrument, `event_ts`, and the price string. `to_canonical_json` uses `serde_json::to_string` with `expect`, so serialisation failure panics.

`scaled_decimal` returns `Err(String)` when `expo` is outside ±`MAX_EXPO_MAGNITUDE` (±100) or when `raw` is not an optional `-` followed by ASCII digits; zero renders as `"0"` at any exponent, trailing fractional zeros are trimmed, and no float is used. `rfc3339_to_unix` returns `None` for non-`T`/`t` separators, missing offset, wrong field widths or segment counts, non-digit or empty fractional seconds, out-of-range month/day (leap-year aware), hour, minute, second (60 rejected), or offset beyond 23:59; it truncates fractional seconds and uses checked arithmetic. `price_f64` returns `None` for unparseable or non-finite prices.

`RiskLimits::from_json` and its hand-written `Deserialize` reject a non-positive `paper_book`, percents outside 1..=100, negative-percent thresholds outside -100..=-1, disagreement tolerance above 10_000, and non-positive window; integer fields reject spellings containing `.`, `e`, or `E`. `expand_exponent_notation` rejects exponents whose shift magnitude exceeds 4096.

`Governor::on_tick` treats any `ts <​ last_ts` as non-monotonic: it trips `stale_data_kill` once, receipts `NonMonotonicStream`, and does not update day, peak, or equity state. Day rollover re-bases `day_start_equity` from the previous `last_equity` and clears only `daily_halted`. Daily-loss and drawdown checks receipt and halt when loss or drawdown is positive and at least the threshold; arithmetic failure in either also halts and receipts. Drawdown latches until `owner_reset_drawdown`, which returns `None` for an empty owner, when not latched, or when the reset day precedes `current_day`; it re-bases peak to `last_equity` and does not clear `daily_halted`.

`pre_trade_with_modelled` rejects, in order, with `OrderRejection` codes: global kill, stale-data kill, strategy kill, drawdown latch, daily halt, instrument halt, negative `current_position`, non-positive quantity, modelled slippage above tolerance, execution tick not a `PriceTick` for the intent instrument or lacking price, non-positive price, and for buys a slippage-adjusted projected value above `position_cap` computed via `PaperBroker::buy_pricing`. `check_stale` dedups receipts by kind, instrument, and event IDs; `check_disagreement` dedups by kind and instrument only and attaches a `LessonCandidate` stamped at the latest flagged tick. `clear_instrument_halt` and `reset_kill_switches` return `None` for an empty `owner_id`. `execute` retains price ticks, runs `check_stale` at `execution.event_ts` and `check_disagreement` over retained ticks for the intent instrument, then gates using `broker.position_quantity` and `broker.config().slippage_bps` rather than the governor's own slippage value.

## Connections

`cosmo_host/native/trading_core/src/governor.rs` depends on `crate::broker` (`ExecutionPermit`, `Fill`, `OrderIntent`, `OrderRejection`, `PaperBroker`, `Side`), `crate::event`, `crate::money::Decimal`, `crate::quality` (`check_staleness`, `check_price_disagreement`, `DEFAULT_PRICE_TOLERANCE_BPS`, `DEFAULT_PRICE_WINDOW_SECS`), `serde`, `serde_json`, and `std::collections::{BTreeMap, BTreeSet}`. It embeds `../../../priv/trading/risk_limits.json` via `include_str!` as `RISK_LIMITS_JSON`. `cosmo_host/native/trading_core/src/event.rs` depends only on `serde` and `serde_json` in the supplied code. `retain_ticks` keeps one tick per `(source, instrument)`, replacing a retained tick only when the incoming one is not older, or when the retained one is more than 3600 seconds ahead.

## Review notes

Check any change to `MarketEvent` field order, `#[serde(skip_serializing_if)]`, or `SCHEMA_VERSION`, since `to_canonical_json` output is byte-compared in tests. Check event-ID formats for collisions across chain, price, and timestamp. Check `scaled_decimal` exponent bounds and strict-digit rejection before any allocation sized by the exponent. Check `rfc3339_to_unix` field widths and offset parsing against extra segments and trailing junk. Check that `RiskLimits` cannot be constructed except through `from_json`, `embedded`, or the validating `Deserialize`. Check `GovernorToken::mint` visibility and that `pre_trade` stays crate-private while `execute` prices checks at the broker's slippage. Check receipt deduplication keys, receipt sequence increments, day-boundary handling in `day_of`, and that drawdown reset never clears the daily halt.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/event.rs`
- `cosmo_host/native/trading_core/src/governor.rs`
