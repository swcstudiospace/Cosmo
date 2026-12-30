<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/6)","sourcesHash":"4bd4933a44ae1687cf63ce7cdf80658398342e8537b859ad2e35366b68015887","sourceSha":"9a3a07cb8cd2c79d48c112a192df15d56e13b662","sources":["cosmo_host/native/trading_core/src/dia_series.rs","cosmo_host/native/trading_core/src/event.rs","cosmo_host/native/trading_core/src/governor.rs"]} -->
# cosmo_host/native/trading_core/src (2/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase ingests DIA price polls into a replayable series, defines the normalised market-event schema, and enforces pre-trade risk limits before paper execution.

## Interface

`cosmo_host/native/trading_core/src/dia_series.rs` exports `DIA_PLUME_URL`, `POLL_SCHEMA_VERSION`, `MAX_PAYLOAD_BYTES`, `MAX_POLL_RECORDS`, `MAX_LOG_BYTES`, `POLL_LOG_FILE`, `ARCHIVE_FILE`, `MANIFEST_FILE`, `PollRecord` (`new`, `to_line`), `parse_poll_log`, `append_poll_record`, `read_poll_log`, `SeriesBuild`, `series_events`, and `rebuild_series`. Within the shown code, `rebuild_series` calls `series_events`; no non-test caller of the other functions is shown.

`cosmo_host/native/trading_core/src/event.rs` exports `SCHEMA_VERSION`, `EventKind`, `BlockData`, `TxData`, `LogData`, `PriceData`, `MarketEvent` (`chain_block`, `chain_tx`, `chain_log`, `price_tick`, `block_number`, `price_f64`, `to_canonical_json`), `MAX_EXPO_MAGNITUDE`, `scaled_decimal`, and `rfc3339_to_unix`.

`cosmo_host/native/trading_core/src/governor.rs` exports `RISK_LIMITS_JSON`, `GovernorToken`, `RiskLimits` (`from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, `drawdown_threshold_for`, accessors), `HaltKind`, `LessonCandidate`, `HaltReceipt`, and `Governor` (`from_embedded_config`, `limits`, `receipts`, halt-state accessors, `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, kill-switch trips/reset, `execute`). `Governor::new` and `Governor::pre_trade` are `pub(crate)`; `GovernorToken::mint` is private to the module. `Governor::execute` calls its private gate and then `PaperBroker::execute`.

## Contracts

In `cosmo_host/native/trading_core/src/dia_series.rs`, `parse_poll_log` and `append_poll_record` reject records whose `schema_version` is not `1`, whose `url` is not `DIA_PLUME_URL`, whose `payload` exceeds `MAX_PAYLOAD_BYTES`, or whose `ingest_ts` regresses. `parse_poll_log` also requires gap-free 0-based `seq` in file order, at most `MAX_POLL_RECORDS` records, and no record after a blank line. `read_poll_log` checks file length against `MAX_LOG_BYTES` from metadata before reading. `append_poll_record` re-reads the existing log, requires `seq` to continue it and the log to be below the record cap, opens with `O_NOFOLLOW` on Unix, prepends a newline if the existing last byte is not `\n`, and writes line plus newline in one `write_all`. `series_events` counts a poll as failed when `http_status != 200` or `DiaAdapter::parse` does not yield exactly one event; failed polls contribute no event. Successful events are deduplicated by `(event_ts, price, volume_24h)`; duplicates increment `refetches` and the first event is kept. It errors if a parsed event has no `price`. `completeness.complete` is true only when `http_failed == 0` and the record slice is non-empty.

In `cosmo_host/native/trading_core/src/event.rs`, constructors stamp `SCHEMA_VERSION` and set exactly one payload field. `price_tick` builds `event_id` from source, chain, instrument, `event_ts`, and price string. `price_f64` returns only finite parses. `scaled_decimal` rejects exponents outside ±`MAX_EXPO_MAGNITUDE` and non-strict integer strings (optional `-` plus ASCII digits), and renders zero as `"0"`. `rfc3339_to_unix` requires fixed-width digit fields, `T`/`t` separator, an explicit `Z`/`z` or `±HH:MM` offset, valid calendar/clock ranges, and uses checked arithmetic; otherwise it returns `None`.

In `cosmo_host/native/trading_core/src/governor.rs`, `RiskLimits::from_json` and its hand-written `Deserialize` reject non-positive `paper_book`, percents outside `1..=100`, disagreement tolerance above `10000`, and non-positive window; config halt thresholds must be negative percents in `-100..=-1`, integer fields reject `.`/`e`/`E` spellings, and exponent-form book amounts expand by digit shifting with shift magnitude capped at 4096. `on_tick` trips the stale-data kill once on any `ts <​ last_ts` without updating equity state, rebases a new day at the previous `last_equity`, clears only `daily_halted` on rollover, and latches drawdown; arithmetic failure in either limit also halts/latches. `owner_reset_drawdown`, `clear_instrument_halt`, and `reset_kill_switches` return `None` for blank owner ids; the drawdown reset also returns `None` when not latched or when its day precedes `current_day`, and it does not clear `daily_halted`. The private gate rejects, in order, global kill, stale-data kill, strategy kill, latched drawdown, daily halt, instrument halt, negative current position, non-positive quantity, modelled slippage above tolerance, non-tick or wrong-instrument execution events, and non-positive/unparseable prices; buys additionally reject when the `PaperBroker::buy_pricing` projected value exceeds `position_cap`. `execute` first retains the execution tick and runs stale/disagreement checks over retained ticks for the intent instrument, then gates using the broker's position and the broker's `slippage_bps`, not the governor's modelled value.

## Connections

`cosmo_host/native/trading_core/src/dia_series.rs` depends on `crate::archive` (`build_archive_with_completeness`, `Manifest`, `SourceCompleteness`), `crate::event::MarketEvent`, and `crate::source::{DiaAdapter, SourceAdapter}`, plus `serde` and `std` filesystem/IO.

`cosmo_host/native/trading_core/src/governor.rs` depends on `crate::broker::{ExecutionPermit, Fill, OrderIntent, OrderRejection, PaperBroker, Side}`, `crate::event::{EventKind, MarketEvent}`, `crate::money::Decimal`, `crate::quality`, `serde`, and embeds `cosmo_host/priv/trading/risk_limits.json` via `include_str!`.

## Review notes

Check any change to dedup fields, receipt fault keys (stale keys include event ids; disagreement keys are per instrument), retained-tick replacement (retained tick kept only when newer by at most 3600 seconds), day calculation via `div_euclid(86_400)`, and the differing dedup behaviour between `check_stale` and `check_disagreement`. Verify cap checks still run before reads/appends in the poll log, that `execute` still prices the gate from the broker, and that new `RiskLimits` fields are validated in both `from_json` and `Deserialize`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/dia_series.rs`
- `cosmo_host/native/trading_core/src/event.rs`
- `cosmo_host/native/trading_core/src/governor.rs`
