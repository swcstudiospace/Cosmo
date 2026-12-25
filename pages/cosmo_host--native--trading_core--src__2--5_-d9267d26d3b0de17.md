<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/5)","sourcesHash":"246ac8bc93adaf3cffc90307ce690c256c34c63ed89bdf864a65e31907316f7d","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/native/trading_core/src/event.rs","cosmo_host/native/trading_core/src/governor.rs"]} -->
# cosmo_host/native/trading_core/src (2/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part defines the normalised market-event schema and the risk governor that gates paper-broker execution.

## Interface

`cosmo_host/native/trading_core/src/event.rs` exports `SCHEMA_VERSION` (`1`), `EventKind` (`ChainBlock`, `ChainTx`, `ChainLog`, `PriceTick`, serialised `snake_case`), payload structs `BlockData`, `TxData`, `LogData`, `PriceData`, and `MarketEvent`. `MarketEvent::chain_block`, `chain_tx`, `chain_log`, and `price_tick` build the envelope, stamp `schema_version`, and format `event_id` as `{source}:{chain}:block:{number}`, `{source}:{chain}:tx:{hash}`, `{source}:{chain}:log:{tx_hash}:{log_index}`, and `{source}:{chain}:{instrument}:price:{event_ts}:{price}` respectively. `block_number()`, `price_f64()`, and `to_canonical_json()` are the accessors. Free functions are `scaled_decimal(raw, expo)` and `rfc3339_to_unix(s)`, with `MAX_EXPO_MAGNITUDE = 100`.

`cosmo_host/native/trading_core/src/governor.rs` exports `RISK_LIMITS_JSON`, `RiskLimits` (private fields, public getters, `from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, `drawdown_threshold_for`), `HaltKind`, `LessonCandidate`, `HaltReceipt`, `GovernorToken`, and `Governor`. Public `Governor` entry points are `from_embedded_config`, `limits`, `receipts`, `is_daily_halted`, `is_drawdown_latched`, `is_instrument_halted`, `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, `trip_global_kill`, `trip_strategy_kill`, `trip_stale_data_kill`, `reset_kill_switches`, and `execute`. `Governor::new` and `Governor::pre_trade` are `pub(crate)`; `pre_trade_with_modelled`, `record`, and `retain_ticks` are private. Within the supplied source, `execute` calls `retain_ticks`, `check_stale`, `check_disagreement`, `pre_trade_with_modelled`, then `PaperBroker::execute`; `pre_trade_with_modelled` is the only site calling `ExecutionPermit::from_governor_token(GovernorToken::mint(), …)`. No other callers are shown.

## Contracts

Constructors set exactly one payload field and leave the others `None`, but `MarketEvent` fields are public and `Deserialize` is derived, so no code in `event.rs` rejects a deserialised or manually built event with zero or multiple payloads, a mismatched `kind`, or an out-of-range `confidence_bps`. `block_number()` dispatches on `kind` and returns `None` if that payload is absent. `price_f64()` returns `None` on parse failure. `to_canonical_json()` uses `serde_json::to_string` and `expect`, so serialisation failure panics.

`scaled_decimal` returns `Err` for exponents outside ±100 and for inputs that are not an optional `-` followed by ASCII digits; it strips leading zeroes, renders `"0"` for zero at any exponent, and otherwise shifts the decimal point textually with trailing fractional zeroes trimmed. `rfc3339_to_unix` returns `None` for non-fixed-width or non-digit fields, missing/`T`-less separators, missing UTC offset, non-digit or empty fractional seconds, out-of-range calendar/clock/offset fields (leap years honoured, second `60` rejected), and uses checked arithmetic.

`RiskLimits::from_json` rejects missing fields, non-integer spellings (including `2.0` and `2e0`) for integer fields, a non-positive `paper_book.amount`, a position percentage outside `1..=100`, halt thresholds outside `-100..=-1` (stored as magnitudes), a disagreement tolerance outside `0..=10000`, and a non-positive window; absent disagreement fields fall back to `quality::DEFAULT_PRICE_TOLERANCE_BPS` / `DEFAULT_PRICE_WINDOW_SECS`. The hand-written `Deserialize` applies equivalent range checks and routes config-shaped objects through `from_json`. `expand_exponent_notation` rejects exponent shifts beyond `4096`.

`Governor::on_tick` trips the stale-data kill and returns early on any `ts <​ last_ts`, without updating equity state, and receipts that trip once. Day rollover (`ts.div_euclid(86_400)`) re-bases `day_start_equity` at the prior `last_equity` and clears `daily_halted`, never `drawdown_latched`. Daily-loss and drawdown checks halt when loss/drawdown is positive and at least the threshold; arithmetic failure in either also halts and receipts. `owner_reset_drawdown` returns `None` for a blank owner, when not latched, or for a reset day before `current_day`; otherwise it clears only the latch, re-bases peak at `last_equity`, and receipts `DrawdownReset`.

`check_stale` and `check_disagreement` insert into `halted_instruments`, skip flags with no `event_ids`, and dedup receipts via `halted_faults`: stale by kind, instrument, and joined event ids; disagreement by kind and instrument only, stamping the receipt and `LessonCandidate` at the maximum `event_ts` among flagged ids. `record_marking_overflow` dedups by kind, instrument, and detail. `clear_instrument_halt` and `reset_kill_switches` return `None` for blank owners; clearing drops that instrument's fault keys. Receipt `seq` starts at `1` and increments per record.

`pre_trade_with_modelled` rejects in order: global kill, stale-data kill, strategy kill, latched drawdown, daily halt, instrument halt, negative `current_position`, non-positive quantity, modelled slippage above tolerance, execution event not a `PriceTick` for the intent instrument or lacking a price payload, and non-positive price. Buys additionally reject when the slippage-adjusted projected value from `PaperBroker::buy_pricing` exceeds `position_cap()`. `execute` retains the execution tick, runs stale/disagreement checks over retained ticks for the intent instrument, then gates using `broker.position_quantity` and `broker.config().slippage_bps`, not `modelled_slippage_bps`. `retain_ticks` only keeps `PriceTick`s, keyed by `(source, instrument)`, replacing a retained tick unless it is strictly newer by at most `3600` seconds.

## Connections

`event.rs` depends only on `serde`. `governor.rs` depends on `crate::broker` (`ExecutionPermit`, `Fill`, `OrderIntent`, `OrderRejection`, `PaperBroker`, `Side`), `crate::event`, `crate::money::Decimal` for all limit arithmetic, `crate::quality` for staleness/disagreement flags and defaults, `serde`/`serde_json`, `std::collections::{BTreeMap, BTreeSet}`, and the file embedded by `include_str!("../../../priv/trading/risk_limits.json")`.

## Review notes

Check any change to `MarketEvent` field order, `Option` skip attributes, or constructor `event_id` formats, since tests pin the serialised prefix and the `price_tick` id; note the id excludes `quote`, `expo`, `volume_24h`, `ingest_ts`, and `confidence_bps`. When touching `scaled_decimal` or `rfc3339_to_unix`, re-run the boundary cases at ±100, strict-integer rejects, leap dates, offsets, and junk-suffix rejects. For `RiskLimits`, keep `from_json` and `Deserialize` validation identical and preserve the no-float integer path. For `Governor`, verify halt-check ordering in `pre_trade_with_modelled`, dedup keys in `halted_faults`, that drawdown remains latched across day rollover, that blank-owner resets clear nothing, and that `execute` continues to source slippage and position from the broker.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/event.rs`
- `cosmo_host/native/trading_core/src/governor.rs`
