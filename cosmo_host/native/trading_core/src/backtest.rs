//! The backtest engine: deterministic, event-driven replay.
//!
//! The engine consumes W1 `MarketEvent`s, extracts the price ticks for
//! one instrument in canonical order, and runs a moving-average
//! crossover strategy over them. Two laws keep the replay honest:
//!
//! - **No lookahead.** A signal computed at tick *i* executes at tick
//!   *i + latency_events* (latency at least 1), priced from that later
//!   tick. A strategy can never trade on the price that told it to trade.
//! - **Reproducibility.** The result carries the SHA-256 of the input
//!   archive (W1 canonical form) and a run hash over the spec, the
//!   outcomes, and the final report. Same inputs ⇒ same hash, twice —
//!   that is W2's acceptance test, and it is in the test suite below.
//!
//! Costs are the broker's: fee and slippage models from `BrokerConfig`.
//! Risk governance is the governor's (W3): the engine runs as a
//! governed session — every tick is fed through the governor's
//! staleness and source-disagreement checks (over the latest tick
//! per feed; a data halt clears, receipted, when a later tick
//! evaluates clean), and every execution goes through
//! `crate::governor::Governor`, which applies the §6 limits and
//! issues the broker's execution permits.

#[cfg(test)]
use crate::archive::sha256_hex;
use crate::broker::{
    BrokerConfig, Fill, OrderIntent, OrderRejection, PaperBroker, PortfolioReport, Side,
};
use crate::event::{EventKind, MarketEvent};
use crate::money::Decimal;
use serde::{Deserialize, Deserializer, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;

/// Documented cap on moving-average windows (F-5). A window larger
/// than the replay has no trades to compute; rejecting oversized
/// windows at validation names the spec instead of silently yielding
/// a zero-trade result (or overflowing mid-run in the average).
pub const MAX_MOVING_AVERAGE_WINDOW: usize = 1_000_000;

/// A moving-average crossover strategy specification.
///
/// `Deserialize` is hand-written (below) so a legacy spec persisted
/// before `slippage_tolerance_bps` existed migrates its absent
/// tolerance to the modelled `slippage_bps`, flagged via
/// `legacy_slippage_tolerance_defaulted` (F-5) — stored specs keep
/// running instead of failing validation outright. An explicitly
/// present tolerance (including `0`) is honoured as written and
/// still fails closed in `validate`. NOTE (F-9): `Serialize` always emits the tolerance and
/// the canonical run hash also includes `halt_receipts`, so
/// `run_hash` differs from pre-governor specs — fills may match,
/// the hash does not, and no receipt may claim it unchanged.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct BacktestSpec {
    pub strategy_id: String,
    pub instrument: String,
    pub short_window: usize,
    pub long_window: usize,
    /// Fixed order size, in units of the instrument.
    pub order_quantity: Decimal,
    pub initial_cash: Decimal,
    pub fee_bps: u32,
    /// Broker-modelled slippage (also the governor's modelled slippage).
    pub slippage_bps: u32,
    /// The strategy's stated slippage tolerance for the governor's
    /// liquidity floor — independent of `slippage_bps` (F-8), so the
    /// floor can reject when modelled slippage exceeds it. When
    /// absent from persisted JSON it migrates to `slippage_bps`
    /// (see the hand-written `Deserialize` impl), flagged via
    /// `legacy_slippage_tolerance_defaulted`, so a legacy spec with
    /// `slippage_bps > 0` and no stated tolerance validates and runs
    /// as before. An explicitly stated tolerance (including `0`) is
    /// honoured as written and fails closed in `validate` when below
    /// `slippage_bps`.
    pub slippage_tolerance_bps: u32,
    /// True only when this spec was deserialized from a legacy
    /// (pre-tolerance) persisted spec and the tolerance was migrated
    /// to `slippage_bps` at the boundary (F-5). Not serialized: a
    /// migrated spec re-serializes with its explicit tolerance and
    /// hashes identically to the equivalent explicit spec.
    #[serde(skip)]
    pub legacy_slippage_tolerance_defaulted: bool,
    /// Ticks between signal and execution. Must be ≥ 1 (no lookahead).
    pub latency_events: usize,
}

/// Construction contract for pre-tolerance callers: struct literals
/// written before `slippage_tolerance_bps` existed keep compiling via
/// `..Default::default()`. The default tolerance is `0`, matching
/// the default modelled slippage of `0`: fail-closed (F-1), so a
/// `..Default` literal that raises `slippage_bps` without stating a
/// tolerance is rejected by the liquidity floor, never silently
/// admitted. Callers who want fills state an explicit tolerance.
impl Default for BacktestSpec {
    fn default() -> Self {
        BacktestSpec {
            strategy_id: String::new(),
            instrument: String::new(),
            short_window: 2,
            long_window: 3,
            order_quantity: Decimal::ZERO,
            initial_cash: Decimal::ZERO,
            fee_bps: 0,
            slippage_bps: 0,
            slippage_tolerance_bps: 0,
            legacy_slippage_tolerance_defaulted: false,
            latency_events: 1,
        }
    }
}

impl<'de> Deserialize<'de> for BacktestSpec {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Helper {
            strategy_id: String,
            instrument: String,
            short_window: usize,
            long_window: usize,
            order_quantity: Decimal,
            initial_cash: Decimal,
            fee_bps: u32,
            slippage_bps: u32,
            // `Option` distinguishes "absent" (legacy W2 specs) from
            // an explicitly stated tolerance, including `0`.
            #[serde(default)]
            slippage_tolerance_bps: Option<u32>,
            latency_events: usize,
        }
        let helper = Helper::deserialize(deserializer)?;
        Ok(BacktestSpec {
            strategy_id: helper.strategy_id,
            instrument: helper.instrument,
            short_window: helper.short_window,
            long_window: helper.long_window,
            order_quantity: helper.order_quantity,
            initial_cash: helper.initial_cash,
            fee_bps: helper.fee_bps,
            slippage_bps: helper.slippage_bps,
            // Absent (legacy) tolerance migrates to `slippage_bps`
            // (F-5): pre-W3 persisted specs carried no tolerance and
            // ran under the modelled slippage as the de-facto floor,
            // so defaulting to 0 would break every stored spec with
            // slippage > 0 at validation. The migration is explicit:
            // `legacy_slippage_tolerance_defaulted` records it, and
            // an explicitly stated tolerance (including 0) is honoured
            // exactly as written and still fails closed in `validate`.
            slippage_tolerance_bps: helper.slippage_tolerance_bps.unwrap_or(helper.slippage_bps),
            legacy_slippage_tolerance_defaulted: helper.slippage_tolerance_bps.is_none(),
            latency_events: helper.latency_events,
        })
    }
}

impl BacktestSpec {
    pub fn validate(&self) -> Result<(), String> {
        if self.strategy_id.is_empty() {
            return Err("strategy_id must not be empty".to_string());
        }
        if self.instrument.is_empty() {
            return Err("instrument must not be empty".to_string());
        }
        if self.short_window == 0 || self.long_window == 0 {
            return Err("moving-average windows must be positive".to_string());
        }
        if self.short_window >= self.long_window {
            return Err("short_window must be smaller than long_window".to_string());
        }
        if self.short_window > MAX_MOVING_AVERAGE_WINDOW
            || self.long_window > MAX_MOVING_AVERAGE_WINDOW
        {
            return Err(format!(
                "moving-average windows must not exceed {MAX_MOVING_AVERAGE_WINDOW}"
            ));
        }
        if !self.order_quantity.is_positive() {
            return Err("order_quantity must be positive".to_string());
        }
        if !self.initial_cash.is_positive() {
            return Err("initial_cash must be positive".to_string());
        }
        if self.latency_events == 0 {
            return Err(
                "latency_events must be at least 1: execution is next-tick at the earliest"
                    .to_string(),
            );
        }
        if self.slippage_tolerance_bps > 10_000 {
            return Err("slippage_tolerance_bps cannot exceed 10000".to_string());
        }
        // Fail at validation, not as a vacuous run of per-order
        // governor_slippage_floor rejections (F-6): a tolerance below
        // the modelled slippage can never fill. Legacy persisted
        // specs are exempt by migration, not by this check: their
        // absent tolerance was defaulted to `slippage_bps` (flagged
        // via `legacy_slippage_tolerance_defaulted`, F-5) at
        // deserialization, so they validate and run as before.
        // Programmatic specs (including `..Default::default()`
        // literals that raise slippage_bps) must state an explicit
        // tolerance >= slippage_bps.
        if self.slippage_tolerance_bps < self.slippage_bps {
            return Err(format!(
                "slippage_tolerance_bps {} is below slippage_bps {}: the liquidity floor would reject every order; state a tolerance at least the modelled slippage",
                self.slippage_tolerance_bps, self.slippage_bps
            ));
        }
        BrokerConfig {
            fee_bps: self.fee_bps,
            slippage_bps: self.slippage_bps,
        }
        .validate()
    }
}

/// What became of one order intent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum OrderStatus {
    Filled,
    Rejected,
    Expired,
}

/// The recorded fate of one intent.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OrderOutcome {
    pub intent: OrderIntent,
    pub status: OrderStatus,
    pub fill: Option<Fill>,
    pub rejection: Option<OrderRejection>,
    /// For expired orders: why no execution tick arrived.
    pub note: Option<String>,
}

/// Portfolio value at one tick, after any fills priced from that tick.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EquityPoint {
    pub event_id: String,
    pub event_ts: i64,
    pub cash: Decimal,
    pub equity: Decimal,
}

/// The full, hashable result of one replay.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BacktestResult {
    pub strategy_id: String,
    pub instrument: String,
    /// SHA-256 of the canonical W1 archive of the *entire* input set.
    pub input_archive_sha256: String,
    pub ticks_considered: usize,
    pub outcomes: Vec<OrderOutcome>,
    pub fills: Vec<Fill>,
    pub final_report: PortfolioReport,
    pub equity_curve: Vec<EquityPoint>,
    /// Every governor halt receipt fired during the session (F-4):
    /// halt-as-report propagates to backtest callers and the run hash.
    pub halt_receipts: Vec<crate::governor::HaltReceipt>,
    /// SHA-256 over the canonical serialisation of spec + input hash +
    /// outcomes + fills + final report + equity curve.
    pub run_hash: String,
}

struct Pending {
    outcome_index: usize,
    intent: OrderIntent,
    execute_at: usize,
}

fn average(prices: &[Decimal]) -> Result<Decimal, String> {
    let mut sum = Decimal::ZERO;
    for price in prices {
        sum = sum.checked_add(*price)?;
    }
    sum.div_u64_ceil(prices.len() as u64)
}

/// Run one backtest. Pure: no clock, no IO, no randomness.
pub fn run_backtest(events: &[MarketEvent], spec: &BacktestSpec) -> Result<BacktestResult, String> {
    spec.validate()?;

    // Input provenance: order indices (no event clone, no second
    // full archive string — F-6). Hash incrementally in canonical order.
    // Canonical JSON serialised once per event (F-8), reused for both
    // the sort tie-breaker and the input hash.
    let (indices, canonical_json) = crate::archive::canonical_indices_and_json(events);
    let input_archive_sha256 = {
        let mut hasher = Sha256::new();
        for &i in &indices {
            hasher.update(canonical_json[i].as_bytes());
            hasher.update(b"\n");
        }
        format!("{:x}", hasher.finalize())
    };

    // Extract this instrument's price ticks in canonical event order.
    // Prices are parsed once here (F-8) and carried with the tick:
    // the replay loop never re-parses and never `expect`s a price.
    let mut ticks: Vec<(&MarketEvent, Decimal)> = Vec::new();
    for &i in &indices {
        let event = &events[i];
        if event.kind != EventKind::PriceTick || event.instrument != spec.instrument {
            continue;
        }
        let price = event
            .price
            .as_ref()
            .ok_or_else(|| format!("price tick {} carries no price payload", event.event_id))?;
        if price.quote != "USD" {
            return Err(format!(
                "price tick {} is quoted in {}, but the paper book is USD",
                event.event_id, price.quote
            ));
        }
        let parsed = Decimal::parse(&price.price)?;
        if !parsed.is_positive() {
            return Err(format!(
                "price tick {} has non-positive price {parsed}",
                event.event_id
            ));
        }
        ticks.push((event, parsed));
    }

    // Governed session (W3, F-1): the governor is created from the
    // §6 config, sees every tick's marked equity, every tick's
    // staleness/disagreement evaluation (step 0b below), and is the
    // only path to the broker. The strategy's stated slippage
    // tolerance for the liquidity floor is the spec's own slippage
    // model.
    let mut governor = crate::governor::Governor::from_embedded_config(spec.slippage_bps)?;
    let mut broker = PaperBroker::new(
        BrokerConfig {
            fee_bps: spec.fee_bps,
            slippage_bps: spec.slippage_bps,
        },
        spec.initial_cash,
    )?;

    let mut last_marked_equity: Option<Decimal> = None;
    // Step-0b data-quality state (F-1): the latest tick per source
    // for this instrument, and which data halts are currently
    // active. A marking-overflow halt is tracked separately: data
    // recovery must never clear it (it latches for the session, as
    // before).
    let mut latest_by_source: BTreeMap<String, &MarketEvent> = BTreeMap::new();
    let mut data_halt_active = false;
    let mut stale_active = false;
    let mut marking_overflow_active = false;
    let mut prices: Vec<Decimal> = Vec::new();
    let mut latest_prices: BTreeMap<String, Decimal> = BTreeMap::new();
    let mut outcomes: Vec<Option<OrderOutcome>> = Vec::new();
    let mut pending: Vec<Pending> = Vec::new();
    let mut fills: Vec<Fill> = Vec::new();
    let mut equity_curve: Vec<EquityPoint> = Vec::new();
    let mut previous_diff: Option<Decimal> = None;
    let mut order_seq = 0u64;

    for (index, (tick, tick_price)) in ticks.iter().enumerate() {
        let tick_price = *tick_price;
        // 0. On-tick risk evaluation on EVERY tick (F-5), marked at
        // this tick's price, before any execution priced from it —
        // so day rollover / daily-loss / drawdown halts fire on the
        // tick they first trip, not only on execution ticks.
        // Marked equity without a per-tick full report (F-8): cash +
        // held quantity × this tick's price (single-instrument book).
        // F-6: a marking overflow (price spike on a held position)
        // halts + receipts the instrument instead of aborting the
        // whole run — pending orders due this tick are then rejected
        // through the governor gate, and prior fills/equity survive.
        let marked_equity = broker
            .position_quantity(&spec.instrument)
            .checked_mul(tick_price)
            .and_then(|v| broker.cash().checked_add(v));
        match marked_equity {
            Ok(equity) => {
                latest_prices.insert(spec.instrument.clone(), tick_price);
                last_marked_equity = Some(equity);
                governor.on_tick(tick.event_ts, equity);
            }
            Err(e) => {
                if governor
                    .record_marking_overflow(&spec.instrument, tick.event_ts, e)
                    .is_some()
                {
                    marking_overflow_active = true;
                }
            }
        }

        // 0b. Data-quality halts on EVERY tick (F-1): staleness over
        // the latest tick per feed *before* this tick updates it (a
        // feed silent past its bound at this tick's timestamp —
        // a gap tick included — is stale), disagreement over the
        // latest tick per feed including this one. Both receipt
        // through the governor and block executions priced from
        // this tick. A data halt from an earlier tick clears here,
        // receipted by the governor, once a tick leaves both
        // evaluations clean; a halt firing on *this* tick clears no
        // earlier than the next clean tick, and data recovery never
        // clears a marking-overflow halt.
        {
            let was_data_halted = data_halt_active;
            let mut stale_fired = false;
            if !stale_active && !latest_by_source.is_empty() {
                let before: Vec<MarketEvent> =
                    latest_by_source.values().map(|e| (*e).clone()).collect();
                stale_fired = !governor.check_stale(&before, tick.event_ts).is_empty();
            }
            latest_by_source.insert(tick.source.clone(), *tick);
            let after: Vec<MarketEvent> = latest_by_source.values().map(|e| (*e).clone()).collect();
            let disagreement_fired = !governor.check_disagreement(&after).is_empty();
            let limits = governor.limits();
            let stale_now = !crate::quality::check_staleness(&after, tick.event_ts).is_empty();
            let disagree_now = !crate::quality::check_price_disagreement(
                &after,
                limits.disagreement_tolerance_bps(),
                limits.disagreement_window_secs(),
            )
            .is_empty();
            stale_active = stale_fired || stale_now;
            let clean = !stale_fired && !stale_now && !disagree_now;
            if was_data_halted && clean && !marking_overflow_active {
                // PR #250 F-3 / PR #280 F-7: readmission here is
                // the replay ENGINE's automatic act on clean data,
                // not a human operator's decision — the clearing
                // receipt names the engine as its owner so the
                // attribution is honest about who acted.
                governor.clear_instrument_halt(
                    &spec.instrument,
                    "backtest-replay-engine",
                    tick.event_ts,
                );
                data_halt_active = false;
            } else if stale_fired || disagreement_fired || stale_now || disagree_now {
                data_halt_active = true;
            }
        }

        // 1. Execute everything scheduled for this tick, priced from it.
        let mut still_pending = Vec::new();
        for item in pending.drain(..) {
            if item.execute_at == index {
                match governor.execute(&mut broker, &item.intent, tick, spec.slippage_tolerance_bps)
                {
                    Ok(fill) => {
                        fills.push(fill.clone());
                        outcomes[item.outcome_index] = Some(OrderOutcome {
                            intent: item.intent,
                            status: OrderStatus::Filled,
                            fill: Some(fill),
                            rejection: None,
                            note: None,
                        });
                    }
                    Err(rejection) => {
                        outcomes[item.outcome_index] = Some(OrderOutcome {
                            intent: item.intent,
                            status: OrderStatus::Rejected,
                            fill: None,
                            rejection: Some(rejection),
                            note: None,
                        });
                    }
                }
            } else {
                still_pending.push(item);
            }
        }
        pending = still_pending;

        // 2. Observe the price and evaluate the crossover signal.
        prices.push(tick_price);

        if prices.len() >= spec.long_window {
            let short = average(&prices[prices.len() - spec.short_window..])
                .map_err(|e| format!("short_window {} average failed: {e}", spec.short_window))?;
            let long = average(&prices[prices.len() - spec.long_window..])
                .map_err(|e| format!("long_window {} average failed: {e}", spec.long_window))?;
            let diff = short.checked_sub(long)?;
            if let Some(previous) = previous_diff {
                let crossed_up =
                    (previous.is_zero() || previous < Decimal::ZERO) && diff.is_positive();
                let crossed_down =
                    (previous.is_zero() || previous > Decimal::ZERO) && diff < Decimal::ZERO;
                if crossed_up || crossed_down {
                    order_seq += 1;
                    let (side, reason) = if crossed_up {
                        (Side::Buy, "sma_crossover_up")
                    } else {
                        (Side::Sell, "sma_crossover_down")
                    };
                    let intent = OrderIntent {
                        order_id: format!("order-{order_seq}"),
                        strategy_id: spec.strategy_id.clone(),
                        instrument: spec.instrument.clone(),
                        side,
                        quantity: spec.order_quantity,
                        signal_event_id: tick.event_id.clone(),
                        signal_ts: tick.event_ts,
                        reason: reason.to_string(),
                    };
                    outcomes.push(None);
                    pending.push(Pending {
                        outcome_index: outcomes.len() - 1,
                        intent,
                        // An overflowing latency can never land on a tick
                        // in this replay; clamp to usize::MAX so the
                        // order expires via the pending drain below.
                        execute_at: index.saturating_add(spec.latency_events),
                    });
                }
            }
            previous_diff = Some(diff);
        }

        // 3. Mark to market at this tick. Overflow here takes the
        // same F-6 halt path (already receipted at step 0 when the
        // position is unchanged) and carries the last good mark, so
        // the curve and the session survive the spike tick.
        let marked_equity = broker
            .position_quantity(&spec.instrument)
            .checked_mul(tick_price)
            .and_then(|v| broker.cash().checked_add(v));
        let equity = match marked_equity {
            Ok(equity) => {
                last_marked_equity = Some(equity);
                equity
            }
            Err(e) => {
                if governor
                    .record_marking_overflow(&spec.instrument, tick.event_ts, e)
                    .is_some()
                {
                    marking_overflow_active = true;
                }
                last_marked_equity.unwrap_or_else(|| broker.cash())
            }
        };
        equity_curve.push(EquityPoint {
            event_id: tick.event_id.clone(),
            event_ts: tick.event_ts,
            cash: broker.cash(),
            equity,
        });
    }

    // Orders whose execution tick never arrived expire, recorded.
    for item in pending.drain(..) {
        outcomes[item.outcome_index] = Some(OrderOutcome {
            intent: item.intent,
            status: OrderStatus::Expired,
            fill: None,
            rejection: None,
            note: Some(
                "no execution tick arrived within the replay window (latency unmet)".to_string(),
            ),
        });
    }
    let outcomes: Vec<OrderOutcome> = outcomes
        .into_iter()
        .collect::<Option<Vec<_>>>()
        .ok_or("internal error: an order outcome was never resolved")?;

    let final_report = broker.report(&latest_prices)?;

    let halt_receipts = governor.receipts().to_vec();
    // W7 (PR #247 F-5): the run hash used to materialise the
    // entire result twice over — once as a serde_json::Value tree
    // and once as its full String — on top of the result itself,
    // so peak memory was a multiple of the working-set bound the
    // demo advertises. The hash now streams: each top-level field
    // is serialised straight into the hasher, in the canonical
    // Value object's key order (serde_json's default BTreeMap
    // order), and the per-field Value is dropped before the next
    // field is built. The byte stream — and therefore the hash —
    // is identical to the materialised form; a pinning test
    // recomputes the legacy way and compares.
    let run_hash = {
        use sha2::Digest as _;
        struct HashWriter(sha2::Sha256);
        impl std::io::Write for HashWriter {
            fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
                self.0.update(buf);
                Ok(buf.len())
            }
            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }
        use std::io::Write as _;
        let mut writer = HashWriter(sha2::Sha256::new());
        writer.write_all(b"{").expect("hash writer cannot fail");
        // PR #278 F-6: fields are built, written and dropped ONE
        // at a time — an eager array of all eight Values would
        // retain the whole tree the streaming exists to avoid.
        // Peak extra memory is the largest single field.
        let mut first_field = true;
        let write_field =
            |writer: &mut HashWriter, first: &mut bool, key: &str, value: serde_json::Value| {
                if !*first {
                    writer.write_all(b",").expect("hash writer cannot fail");
                }
                *first = false;
                serde_json::to_writer(&mut *writer, key).expect("hash writer cannot fail");
                writer.write_all(b":").expect("hash writer cannot fail");
                serde_json::to_writer(&mut *writer, &value).expect("hash writer cannot fail");
            };
        write_field(
            &mut writer,
            &mut first_field,
            "equity_curve",
            serde_json::to_value(&equity_curve).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "fills",
            serde_json::to_value(&fills).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "final_report",
            serde_json::to_value(&final_report).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "halt_receipts",
            serde_json::to_value(&halt_receipts).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "input_archive_sha256",
            serde_json::Value::String(input_archive_sha256.clone()),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "outcomes",
            serde_json::to_value(&outcomes).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "spec",
            serde_json::to_value(spec).expect("result serialisation is infallible"),
        );
        write_field(
            &mut writer,
            &mut first_field,
            "ticks_considered",
            serde_json::Value::from(ticks.len()),
        );
        writer.write_all(b"}").expect("hash writer cannot fail");
        writer
            .0
            .finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>()
    };

    Ok(BacktestResult {
        strategy_id: spec.strategy_id.clone(),
        instrument: spec.instrument.clone(),
        input_archive_sha256,
        ticks_considered: ticks.len(),
        outcomes,
        fills,
        final_report,
        equity_curve,
        halt_receipts,
        run_hash,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::PriceData;

    fn tick(price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            "dia",
            "ethereum",
            "PLUME",
            ts,
            10_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: None,
            },
            ts,
        )
    }

    fn spec() -> BacktestSpec {
        BacktestSpec {
            strategy_id: "sma-demo".to_string(),
            instrument: "PLUME".to_string(),
            short_window: 2,
            long_window: 3,
            order_quantity: Decimal::parse("100").unwrap(),
            initial_cash: Decimal::parse("100000").unwrap(),
            fee_bps: 10,
            slippage_bps: 0,
            slippage_tolerance_bps: 0,
            legacy_slippage_tolerance_defaulted: false,
            latency_events: 1,
        }
    }

    /// A price path that falls, then rises hard (crossover up), then
    /// falls hard (crossover down): one buy and one sell.
    fn worked_example_events() -> Vec<MarketEvent> {
        let prices = ["10", "9", "8", "12", "14", "15", "14", "13", "16"];
        prices
            .iter()
            .enumerate()
            .map(|(i, p)| tick(p, 100 + i as i64))
            .collect()
    }

    #[test]
    fn worked_example_plume_end_to_end() {
        let result = run_backtest(&worked_example_events(), &spec()).unwrap();
        assert_eq!(result.ticks_considered, 9);
        assert_eq!(
            result.fills.len(),
            2,
            "expected one buy and one sell: {:?}",
            result.outcomes
        );
        assert_eq!(result.fills[0].side, Side::Buy);
        assert_eq!(result.fills[1].side, Side::Sell);
        assert!(result.final_report.positions.is_empty());
        assert!(result.final_report.realized_pnl.is_positive());
        assert_eq!(result.final_report.total_fees.to_string(), "3");
        // Buy: signal at 12 (ts 103), executed next tick at 14 (ts 104).
        assert_eq!(result.fills[0].signal_ts, 103);
        assert_eq!(result.fills[0].execution_ts, 104);
        assert_eq!(result.fills[0].execution_price.to_string(), "14");
    }

    /// W7 (PR #247 F-5): the streamed run hash must be
    /// byte-identical to the legacy materialised form (Value tree
    /// + to_string) — same canonical bytes, same hash.
    #[test]
    fn w7_streamed_run_hash_matches_legacy_materialised_form() {
        let result = run_backtest(&worked_example_events(), &spec()).unwrap();
        let canonical = serde_json::json!({
            "spec": spec(),
            "input_archive_sha256": result.input_archive_sha256,
            "ticks_considered": result.ticks_considered,
            "outcomes": result.outcomes,
            "fills": result.fills,
            "final_report": result.final_report,
            "equity_curve": result.equity_curve,
            "halt_receipts": result.halt_receipts,
        });
        let legacy = sha256_hex(&serde_json::to_string(&canonical).unwrap());
        assert_eq!(result.run_hash, legacy);
    }

    #[test]
    fn reproducibility_same_inputs_same_hash_twice() {
        let events = worked_example_events();
        let first = run_backtest(&events, &spec()).unwrap();
        let second = run_backtest(&events, &spec()).unwrap();
        assert_eq!(first.run_hash, second.run_hash);
        assert_eq!(first, second);
        // Input order must not matter: the engine canonicalises.
        let mut shuffled = events.clone();
        shuffled.reverse();
        let third = run_backtest(&shuffled, &spec()).unwrap();
        assert_eq!(first.run_hash, third.run_hash);
    }

    #[test]
    fn no_lookahead_execution_uses_a_later_tick() {
        let result = run_backtest(&worked_example_events(), &spec()).unwrap();
        for fill in &result.fills {
            assert!(
                fill.execution_ts >= fill.signal_ts,
                "fill {} executed at its signal tick",
                fill.fill_id
            );
            assert_ne!(fill.execution_event_id, fill.signal_event_id);
        }
    }

    #[test]
    fn order_at_the_final_tick_expires_and_is_recorded() {
        // The crossover up lands on the last tick, so no execution tick follows.
        let events: Vec<MarketEvent> = ["10", "9", "8", "12"]
            .iter()
            .enumerate()
            .map(|(i, p)| tick(p, 200 + i as i64))
            .collect();
        let result = run_backtest(&events, &spec()).unwrap();
        assert_eq!(result.outcomes.len(), 1);
        assert_eq!(result.outcomes[0].status, OrderStatus::Expired);
        assert!(result.fills.is_empty());
    }

    #[test]
    fn invalid_specs_are_rejected() {
        let mut bad = spec();
        bad.latency_events = 0;
        assert!(run_backtest(&worked_example_events(), &bad).is_err());
        let mut bad = spec();
        bad.short_window = 3;
        bad.long_window = 3;
        assert!(run_backtest(&worked_example_events(), &bad).is_err());
    }

    #[test]
    fn non_usd_ticks_are_rejected() {
        let mut event = tick("10", 1);
        event.price.as_mut().unwrap().quote = "EUR".to_string();
        let err = run_backtest(&[event], &spec()).unwrap_err();
        assert!(err.contains("quoted in EUR"), "got: {err}");
    }

    #[test]
    fn non_positive_ticks_are_rejected() {
        for price in ["0", "-1"] {
            let err = run_backtest(&[tick(price, 1)], &spec()).unwrap_err();
            assert!(err.contains("non-positive price"), "got: {err}");
        }
    }

    #[test]
    fn oversized_windows_are_rejected_by_validate() {
        // F-5: usize::MAX and over-cap windows name the window, not a
        // silent zero-trade run.
        for window in [usize::MAX, MAX_MOVING_AVERAGE_WINDOW + 1] {
            let mut bad = spec();
            bad.long_window = window;
            let err = bad.validate().unwrap_err();
            assert!(err.contains("moving-average windows"), "got: {err}");
            assert!(run_backtest(&worked_example_events(), &bad).is_err());
        }
    }

    #[test]
    fn equal_timestamp_next_tick_still_fills() {
        // F-6: every tick shares one event_ts; the execution tick is a
        // distinct, later replay tick with the same timestamp.
        let prices = ["10", "9", "8", "12", "14", "15", "13", "11", "16"];
        let mut events: Vec<MarketEvent> = prices
            .iter()
            .enumerate()
            .map(|(i, p)| {
                let mut ev = tick(p, 100);
                ev.event_id = format!("tick-{i}");
                ev
            })
            .collect();
        events.reverse();
        let result = run_backtest(&events, &spec()).unwrap();
        assert_eq!(result.fills.len(), 2, "outcomes: {:?}", result.outcomes);
        assert_eq!(result.fills[0].execution_ts, result.fills[0].signal_ts);
        assert_ne!(
            result.fills[0].execution_event_id,
            result.fills[0].signal_event_id
        );
    }

    #[test]
    fn huge_latency_expires_instead_of_overflowing() {
        let mut bad = spec();
        bad.latency_events = usize::MAX;
        let result = run_backtest(&worked_example_events(), &bad).unwrap();
        assert!(!result.outcomes.is_empty());
        assert!(result
            .outcomes
            .iter()
            .all(|o| o.status == OrderStatus::Expired));
        assert!(result.fills.is_empty());
    }

    #[test]
    fn f5_legacy_spec_without_tolerance_migrates_and_runs() {
        let legacy = r#"{"strategy_id":"sma-demo","instrument":"PLUME","short_window":2,"long_window":3,"order_quantity":"100","initial_cash":"100000","fee_bps":0,"slippage_bps":50,"latency_events":1}"#;
        let spec: BacktestSpec = serde_json::from_str(legacy).unwrap();
        assert_eq!(spec.slippage_tolerance_bps, 50);
        assert!(spec.legacy_slippage_tolerance_defaulted);
        spec.validate().unwrap();
        let result = run_backtest(&worked_example_events(), &spec).unwrap();
        assert_eq!(result.fills.len(), 2, "outcomes: {:?}", result.outcomes);
        let explicit: BacktestSpec = serde_json::from_str(&legacy.replace(
            "\"latency_events\"",
            "\"slippage_tolerance_bps\":50,\"latency_events\"",
        ))
        .unwrap();
        assert!(!explicit.legacy_slippage_tolerance_defaulted);
    }

    #[test]
    fn f6_marking_overflow_on_spike_tick_halts_instead_of_aborting() {
        let mut events = worked_example_events();
        events.last_mut().unwrap().price.as_mut().unwrap().price =
            "10000000000000000000".to_string();
        let result = run_backtest(&events, &spec()).unwrap();
        assert_eq!(result.fills.len(), 1, "outcomes: {:?}", result.outcomes);
        assert_eq!(result.outcomes[1].status, OrderStatus::Rejected);
        assert_eq!(
            result.outcomes[1].rejection.as_ref().unwrap().code,
            "governor_instrument_halt"
        );
        assert!(result
            .halt_receipts
            .iter()
            .any(|r| r.kind == crate::governor::HaltKind::MarkingOverflow));
    }

    #[test]
    fn f8_slippage_floor_can_reject_in_backtest() {
        // F-6: tolerance below modelled slippage (including the
        // legacy absent-tolerance default of 0) is a validation
        // error, not a vacuous run of per-order floor rejections.
        let mut s = spec();
        s.slippage_bps = 50;
        s.slippage_tolerance_bps = 10;
        let err = s.validate().unwrap_err();
        assert!(err.contains("slippage_tolerance_bps"), "got: {err}");
        assert!(run_backtest(&worked_example_events(), &s).is_err());
        let mut s = spec();
        s.slippage_bps = 50;
        s.slippage_tolerance_bps = 0;
        assert!(s.validate().is_err());
    }

    fn tick_src(source: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            source,
            "ethereum",
            "PLUME",
            ts,
            10_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: None,
            },
            ts,
        )
    }

    #[test]
    fn f1_disagreement_halts_backtest_execution_and_resolving_tick_clears() {
        // Buy fills @14, then a CMC tick at 30 disagrees with the
        // latest DIA tick (2): the sell priced from the disagreeing
        // tick is rejected governor_instrument_halt, receipted with
        // a lesson candidate. A CMC tick back at 2.1 (5% spread, not
        // beyond tolerance) evaluates clean, clears the halt, and
        // the pending buy priced from that tick fills.
        let events = vec![
            tick_src("dia", "10", 1000),
            tick_src("dia", "9", 1010),
            tick_src("dia", "8", 1020),
            tick_src("dia", "12", 1030),
            tick_src("dia", "14", 1040),
            tick_src("dia", "2", 1050),
            tick_src("coinmarketcap", "30", 1060),
            tick_src("coinmarketcap", "2.1", 1070),
        ];
        let result = run_backtest(&events, &spec()).unwrap();
        assert!(result
            .halt_receipts
            .iter()
            .any(|r| r.kind == crate::governor::HaltKind::SourceDisagreement
                && r.lesson_candidate.is_some()));
        assert!(result
            .halt_receipts
            .iter()
            .any(|r| { r.kind == crate::governor::HaltKind::InstrumentHaltCleared }));
        assert!(result.outcomes.iter().any(|o| {
            o.status == OrderStatus::Rejected
                && o.rejection.as_ref().unwrap().code == "governor_instrument_halt"
        }));
        assert_eq!(result.fills.len(), 2, "outcomes: {:?}", result.outcomes);
        assert_eq!(result.fills[1].execution_ts, 1070);
    }

    #[test]
    fn f1_stale_gap_halts_backtest_execution_then_fresh_ticks_clear() {
        // DIA bound is 900s: the tick at 3000 arrives 1950s after
        // the previous DIA tick, so the sell priced from it is
        // rejected governor_instrument_halt with a StaleData
        // receipt. Timely ticks after it clear the halt and a later
        // sell fills.
        let events = vec![
            tick("10", 1000),
            tick("9", 1010),
            tick("8", 1020),
            tick("12", 1030),
            tick("14", 1040),
            tick("2", 1050),
            tick("3", 3000),
            tick("1", 3010),
            tick("0.5", 3020),
            tick("0.4", 3030),
        ];
        let result = run_backtest(&events, &spec()).unwrap();
        assert_eq!(
            result
                .halt_receipts
                .iter()
                .filter(|r| r.kind == crate::governor::HaltKind::StaleData)
                .count(),
            1
        );
        assert!(result
            .halt_receipts
            .iter()
            .any(|r| { r.kind == crate::governor::HaltKind::InstrumentHaltCleared }));
        assert!(result.outcomes.iter().any(|o| {
            o.status == OrderStatus::Rejected
                && o.rejection.as_ref().unwrap().code == "governor_instrument_halt"
        }));
        assert_eq!(result.fills.len(), 2, "outcomes: {:?}", result.outcomes);
        assert_eq!(result.fills[1].side, Side::Sell);
        assert_eq!(result.fills[1].execution_ts, 3030);
    }
}
