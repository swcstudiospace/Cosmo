<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (1/6)","sourcesHash":"daa0af8e4decd5c809a95ce7228811fd500e6d3ff1765cea8ea605b73bd09221","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/archive.rs","cosmo_host/native/trading_core/src/backtest.rs","cosmo_host/native/trading_core/src/broker.rs"]} -->
# cosmo_host/native/trading_core/src (1/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase archives market events in a canonical hashed form, simulates paper fills against those events, and replays a moving-average crossover strategy through the simulator under risk-governor control.

## Interface

- `cosmo_host/native/trading_core/src/archive.rs` exports `SourceCompleteness`, `DqSummary` (`is_clean`, `total`), `Manifest`, `summarise_dq`, `canonical_order`, `archive_sha256`, `canonical_archive_len_capped`, `archive_bytes`, `sha256_hex`, `build_archive`, `build_archive_with_completeness`, `read_archive`, `read_archive_bounded`, and `verify_archive`; `canonical_indices_and_json` is `pub(crate)` and is called by `run_backtest`.
- `cosmo_host/native/trading_core/src/backtest.rs` exports `MAX_MOVING_AVERAGE_WINDOW`, `BacktestSpec` (with `validate`, `Default`, and a hand-written `Deserialize`), `OrderStatus`, `OrderOutcome`, `EquityPoint`, `BacktestResult`, and `run_backtest`.
- `cosmo_host/native/trading_core/src/broker.rs` exports `Side`, `OrderIntent`, `BrokerConfig` (`validate`), `OrderRejection`, `Fill`, `Position` (`average_cost`), `PositionReport`, `PortfolioReport`, and `PaperBroker` (`new`, `config`, `ledger`, `cash`, `position_quantity`, `report`). `PaperBroker::execute` and `buy_pricing` are `pub(crate)`; `ExecutionPermit::from_governor_token` is `pub(crate)`.

## Contracts

- Canonical order in `archive.rs` is by `event_ts`, `source`, `instrument`, `event_id`, then full canonical JSON. `build_archive_with_completeness` overwrites each attestation entry's `events` from the actual event set, and sets `verified` only when the attestation is non-empty, all-complete, consistent with the events, covers every source present, and `summarise_dq` is clean. `build_archive` passes an empty attestation, so `verified` is `false`.
- `verify_archive` returns `Err(String)` on, in order: non-empty line count vs `event_count`, SHA-256 of the bytes vs `sha256`, `schema_version` vs `SCHEMA_VERSION`, first/last `event_ts` after re-sorting vs the manifest window, parsed sequence not equal to its canonical sort, recomputed `DqSummary` vs `manifest.dq`, attestation inconsistency when an attestation is present, and — only when `manifest.verified` is true — missing/incomplete attestation, uncovered sources, or a non-clean DQ summary. `attestation_consistent` also requires `received == expected` for any `complete` entry with `Some(expected)`. For `sqd_portal`, `received_units` counts distinct `(chain, block_number)` pairs among `ChainBlock` events; for other sources it counts that source's events.
- `read_archive` skips blank lines and prefixes parse errors with the 1-based line number; `read_archive_bounded` errors as soon as the parsed count exceeds `max_events` during parsing. `archive_sha256` hashes per event without building the full string; `canonical_archive_len_capped` returns `None` once the summed length exceeds the cap, using `checked_add`.
- `BacktestSpec::validate` rejects empty `strategy_id`/`instrument`, zero windows, `short_window >= long_window`, windows above `MAX_MOVING_AVERAGE_WINDOW` (1,000,000), non-positive `order_quantity`/`initial_cash`, `latency_events == 0`, `slippage_tolerance_bps > 10000`, and `slippage_tolerance_bps <​ slippage_bps`, then delegates to `BrokerConfig::validate`. Deserialization with `slippage_tolerance_bps` absent sets it to `slippage_bps` and sets `legacy_slippage_tolerance_defaulted`; the field is skipped on serialization.
- `run_backtest` hashes the whole input set in canonical order via `canonical_indices_and_json`, then keeps only `PriceTick` events for `spec.instrument`, erroring on a missing price payload, a non-`USD` quote, or a non-positive parsed price. Signals execute at `index.saturating_add(latency_events)`; pending orders left after the loop become `Expired` outcomes, and any unresolved outcome slot produces an internal-error `Err`. The `run_hash` streams fields into a `Sha256` writer in alphabetical key order (`equity_curve`, `fills`, `final_report`, `halt_receipts`, `input_archive_sha256`, `outcomes`, `spec`, `ticks_considered`).
- `PaperBroker::new` requires valid config (`fee_bps <​= 10000`, `slippage_bps <​ 10000`) and positive initial cash. `execute` rejects with coded `OrderRejection`s on permit binding mismatch (order id, strategy, instrument, side, quantity, execution event id), non-price-tick or wrong-instrument execution event, non-positive quantity, execution before the signal (strictly earlier `event_ts`, or same `event_ts` with the signal's `event_id`), missing/non-USD/non-positive price, sell slippage adjusting the price to zero, `insufficient_cash`, and `insufficient_position`. Buys price via `buy_pricing` (ceiling ratio then ceiling notional) and ceiling fees; sells use truncating `mul_ratio` and truncating notional. All post-ledger values are computed with checked arithmetic before `ledger.append_transaction` is called, and state fields are assigned after the append succeeds. `report` errors when a held instrument has no entry in `latest_prices`.

## Connections

- `archive.rs` depends on `crate::event` (`MarketEvent`, `EventKind`, `SCHEMA_VERSION`), `crate::quality::check_all` and `FlagKind`, `serde`, `serde_json`, and `sha2`.
- `backtest.rs` depends on `crate::archive::canonical_indices_and_json`, `crate::broker` (`PaperBroker`, `BrokerConfig`, `OrderIntent`, `Fill`, `OrderRejection`, `Side`, `PortfolioReport`), `crate::governor` (`Governor`, `HaltReceipt`), `crate::quality` staleness/disagreement checks, `crate::money::Decimal`, and `sha2`. Executions reach the broker only through `governor.execute`.
- `broker.rs` depends on `crate::event`, `crate::ledger` (`Ledger`, `Account`, `Posting`), `crate::money::Decimal`, and `crate::governor::GovernorToken` for permit minting.

## Review notes

- Any change to canonical ordering, `to_canonical_json`, or the JSON tie-breaker changes archive bytes, `sha256`, and `input_archive_sha256` for identical event sets; check `build_archive`/`verify_archive` symmetry after such a change.
- Check that `build_archive_with_completeness` and `verify_archive` apply the same `verified` conditions, and that `received_units` special-casing for `sqd_portal` stays consistent with how attestations are produced elsewhere.
- Legacy-manifest handling rests on `#[serde(default)]` for `verified`, `completeness`, `dq`, and `DqSummary.duplicate_block`; removing a default changes deserialization of older manifests. The same applies to `BacktestSpec`'s absent-tolerance migration.
- In `backtest.rs`, check that the streamed `run_hash` field set and order still match the serialised `BacktestResult` shape, and that marking-overflow and data-halt state (`marking_overflow_active` vs `data_halt_active`) are not conflated when the per-tick steps change.
- In `broker.rs`, check that new rejection paths occur before any ledger append or state assignment, and that rounding direction (ceiling buys/fees, truncating sells) is preserved, since the governor's projections call `buy_pricing` directly.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/archive.rs`
- `cosmo_host/native/trading_core/src/backtest.rs`
- `cosmo_host/native/trading_core/src/broker.rs`
