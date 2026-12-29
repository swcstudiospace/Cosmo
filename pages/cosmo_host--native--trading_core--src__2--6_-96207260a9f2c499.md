<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/6)","sourcesHash":"7c99de82b42eaba43a34f1333109a1ad96cc478e7cb7695b09ca122c3dba8f0a","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/event.rs","cosmo_host/native/trading_core/src/governor.rs"]} -->
# cosmo_host/native/trading_core/src (2/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part defines the normalised market-event schema in `cosmo_host/native/trading_core/src/event.rs` and the pre-trade and on-tick risk governor over the paper broker in `cosmo_host/native/trading_core/src/governor.rs`.

## Interface

`cosmo_host/native/trading_core/src/event.rs` exports `SCHEMA_VERSION`, `EventKind` (`ChainBlock`, `ChainTx`, `ChainLog`, `PriceTick`), payloads `BlockData`, `TxData`, `LogData`, `PriceData`, and `MarketEvent` with constructors `chain_block`, `chain_tx`, `chain_log`, `price_tick`, plus `block_number()`, `price_f64()`, `to_canonical_json()`, `MAX_EXPO_MAGNITUDE`, `scaled_decimal(raw, expo)` and `rfc3339_to_unix(s)`. No caller outside the file's tests is shown for these except `Governor`, which reads `kind`, `instrument`, `event_ts`, `event_id` and `price`.

`cosmo_host/native/trading_core/src/governor.rs` exports `RISK_LIMITS_JSON`, `GovernorToken`, `RiskLimits` (getters, `from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, `drawdown_threshold_for`), `HaltKind`, `LessonCandidate`, `HaltReceipt` and `Governor`. `Governor` exposes `from_embedded_config`, `limits`, `receipts`, halt-state queries, `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, kill-switch trips/resets and `execute`. `pre_trade` and `Governor::new` are `pub(crate)`; `pre_trade_with_modelled` and `retain_ticks` are private. Within the shown code, `execute` calls the stale/disagreement checks, `pre_trade_with_modelled` and `PaperBroker::execute`; other callers appear only in tests.

## Contracts

`MarketEvent::base` stamps `SCHEMA_VERSION` and leaves all payloads `None`; each constructor then sets exactly one. IDs are formatted as `{source}:{chain}:block:{number}`, `…:tx:{hash}`, `…:log:{tx_hash}:{log_index}`, and for ticks `{source}:{chain}:{instrument}:price:{event_ts}:{price.price}` — ticks differing only in `quote`, `expo`, `volume_24h`, `ingest_ts` or `confidence_bps` therefore share an ID. No code shown validates `confidence_bps`, timestamp ordering or kind/payload correspondence on deserialisation; `block_number()` returns `None` for `PriceTick` or a missing payload, and `price_f64()` returns `None` for missing, unparseable or non-finite prices.

`scaled_decimal` rejects exponents outside ±100 and any input that is not an optional `-` followed by ASCII digits; it strips leading zeros, renders zero as `"0"` at any exponent, and trims trailing fractional zeros. `rfc3339_to_unix` returns `None` unless the separator is `T`/`t`, fields are fixed-width digits, the suffix is `Z`/`z` or an `HH:MM` offset, fractional seconds are non-empty digits, and month/day (leap-aware), hour, minute, second and offset ranges pass; arithmetic is checked.

`RiskLimits::from_json` rejects non-integer spellings for integer fields, requires positive percents in 1..=100, negative halt percents in −100..=−1 (stored as magnitudes), a positive `paper_book`, tolerance in 0..=10_000 and a positive window, with fallback to `quality` defaults when disagreement fields are absent; exponent-form book amounts are expanded by digit shifting with shift magnitude capped at 4096. The hand-written `Deserialize` applies parallel checks and routes config-shaped objects through `from_json`.

`Governor::on_tick` receipts `NonMonotonicStream` and trips the stale-data kill (once) for any `ts` below the last accepted timestamp, without updating equity state. A later day re-bases day-start equity at the prior `last_equity`, clears only the daily halt, and never clears the drawdown latch. Daily-loss and drawdown checks halt and receipt on threshold breach and also on arithmetic error. `owner_reset_drawdown` returns `None` for an empty owner, an unlatched state, or a reset day before the current day; otherwise it clears the latch, re-bases the peak and receipts, leaving `daily_halted` unchanged.

`check_stale` dedupes receipts by kind, instrument and event IDs; `check_disagreement` dedupes by kind and instrument only and attaches a `LessonCandidate` stamped at the latest flagged tick. Flags with no event IDs, or whose first ID is absent from the supplied slice, are skipped. `execute` retains the execution tick, re-runs both checks over retained ticks for the intent's instrument, then gates in fixed order — global kill, stale-data kill, strategy kill, drawdown, daily loss, instrument halt, negative position, non-positive quantity, slippage above tolerance, execution-tick mismatch, invalid or non-positive price — and for buys compares the slippage-adjusted projected value from `PaperBroker::buy_pricing` against the position cap before minting a permit via `ExecutionPermit::from_governor_token`.

## Connections

`cosmo_host/native/trading_core/src/event.rs` depends only on `serde` and `serde_json`. `cosmo_host/native/trading_core/src/governor.rs` depends on `crate::broker` (`ExecutionPermit`, `Fill`, `OrderIntent`, `OrderRejection`, `PaperBroker`, `Side`), `crate::event`, `crate::money::Decimal`, `crate::quality` (`check_staleness`, `check_price_disagreement` and defaults), `serde`, `std::collections`, and the embedded `../../../priv/trading/risk_limits.json` via `include_str!`.

## Review notes

Check any change to struct field order or `SCHEMA_VERSION`, since serialisation follows declaration order. Check changes to ID formats, the ±100 exponent bound, and the strict integer and RFC 3339 grammars against existing archives and timestamps. When touching `RiskLimits`, keep `from_json` and `Deserialize` validation in step. When touching the governor, check receipt deduplication keys, the distinction between daily (day-reset) and drawdown (latched) halts, the owner checks on resets and halt clearing, the retained-tick replacement rule (a strictly newer tick is kept unless it is more than 3600s ahead), and that `execute` still prices checks from the broker's slippage and position rather than caller-supplied values.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/event.rs`
- `cosmo_host/native/trading_core/src/governor.rs`
