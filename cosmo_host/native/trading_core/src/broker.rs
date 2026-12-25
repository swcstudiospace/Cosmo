//! The paper broker: order intent → simulated fill → ledger postings.
//!
//! Paper only. The broker holds no keys and talks to no venue; a fill is
//! priced from the execution tick supplied by the backtest engine, moved
//! adversely by the configured slippage model, and charged the configured
//! fee. Sells cannot exceed the held position (no shorting in the paper
//! MVP) and buys cannot exceed the paper cash. Every fill posts a
//! balanced transaction to the PnL ledger.
//!
//! Risk limits (position caps, loss halts, kill switches) are **not**
//! enforced here — that is the Risk Governor (`crate::governor`, W3),
//! the only module allowed to say NO on risk grounds and the only
//! minter of this broker's `ExecutionPermit`. This broker enforces
//! only arithmetic reality: you cannot spend cash you do not have or
//! sell units you do not hold.

use crate::event::{EventKind, MarketEvent};
use crate::ledger::{Account, Ledger, Posting};
use crate::money::Decimal;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// Buy or sell.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Side {
    Buy,
    Sell,
}

/// A strategy's request to trade, stamped with the signal evidence.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OrderIntent {
    pub order_id: String,
    pub strategy_id: String,
    pub instrument: String,
    pub side: Side,
    pub quantity: Decimal,
    /// The price tick that produced the signal.
    pub signal_event_id: String,
    pub signal_ts: i64,
    /// Why the strategy asked (e.g. `sma_crossover_up`).
    pub reason: String,
}

/// Cost model for simulated fills, in basis points.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct BrokerConfig {
    pub fee_bps: u32,
    pub slippage_bps: u32,
}

impl BrokerConfig {
    pub fn validate(&self) -> Result<(), String> {
        if self.fee_bps > 10_000 {
            return Err("fee_bps cannot exceed 10000".to_string());
        }
        if self.slippage_bps >= 10_000 {
            return Err("slippage_bps must be below 10000".to_string());
        }
        Ok(())
    }
}

/// Why an order did not fill.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct OrderRejection {
    pub code: String,
    pub message: String,
}

/// A simulated fill, with full provenance.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Fill {
    pub fill_id: String,
    pub order_id: String,
    pub strategy_id: String,
    pub instrument: String,
    pub side: Side,
    pub quantity: Decimal,
    pub signal_event_id: String,
    /// The tick the fill was priced from (always *after* the signal tick:
    /// the engine enforces next-tick execution, never lookahead).
    pub execution_event_id: String,
    pub signal_ts: i64,
    pub execution_ts: i64,
    /// Slippage-adjusted execution price.
    pub execution_price: Decimal,
    pub notional: Decimal,
    pub fee: Decimal,
    /// Realised PnL closed by this fill (sells only): gross trading PnL,
    /// `notional - cost basis removed`. Fees are *not* netted here — they
    /// are expensed separately (see `total_fees` and the ledger's
    /// FeeExpense account), so net PnL is `realized_pnl - total_fees`.
    pub realized_pnl: Decimal,
    pub cash_after: Decimal,
    pub position_after: Decimal,
    pub ledger_transaction_id: String,
}

/// An open paper position at average cost.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Position {
    pub quantity: Decimal,
    /// Total cost basis of the held quantity (excluding fees).
    pub cost_basis: Decimal,
}

impl Position {
    pub fn average_cost(&self) -> Result<Decimal, String> {
        if self.quantity.is_zero() {
            return Ok(Decimal::ZERO);
        }
        // Average cost ceilings: truncating it down would understate
        // cost and overstate the position's economics.
        Decimal::proportional_ceil(self.cost_basis, Decimal::from_i64(1), self.quantity)
    }
}

/// One position, marked to a latest price.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PositionReport {
    pub instrument: String,
    pub quantity: Decimal,
    pub average_cost: Decimal,
    pub cost_basis: Decimal,
    pub latest_price: Decimal,
    pub market_value: Decimal,
    pub unrealized_pnl: Decimal,
}

/// The broker's whole book at a set of latest prices.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PortfolioReport {
    pub cash: Decimal,
    pub positions: Vec<PositionReport>,
    pub market_value: Decimal,
    pub equity: Decimal,
    pub unrealized_pnl: Decimal,
    pub realized_pnl: Decimal,
    pub total_fees: Decimal,
}

/// The simulated broker. Deterministic: the same intents against the
/// same ticks always produce the same fills and the same ledger.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PaperBroker {
    config: BrokerConfig,
    cash: Decimal,
    positions: BTreeMap<String, Position>,
    ledger: Ledger,
    realized_pnl: Decimal,
    total_fees: Decimal,
    next_fill: u64,
}

/// Capability token proving the caller holds a governor-issued
/// permit.
///
/// The broker performs arithmetic only; *whether* an order may trade
/// is the risk governor's call (`crate::governor`, W3). A permit can
/// only be minted from the governor's unforgeable token, and the
/// governor hands permits out only after every applicable §6 check
/// has passed — so no caller, in-tree or future, can execute against
/// the paper book without going through the governor (F-1, full
/// disposition in W3).
pub struct ExecutionPermit {
    _token: crate::governor::GovernorToken,
    /// The intent + execution tick this permit was issued for. Every
    /// field is non-optional (F-3): there is no unbound-permit shape
    /// to redeem for an arbitrary intent. A permit minted for one
    /// intent cannot be redeemed for a different intent.
    bound_order_id: String,
    bound_strategy_id: String,
    bound_instrument: String,
    bound_side: Side,
    bound_quantity: Decimal,
    bound_execution_event_id: String,
    // No `is_bound`/unbound shape exists in any build (F-1): every
    // permit is bound to one intent + execution tick, and `execute`
    // checks the binding unconditionally.
}

impl ExecutionPermit {
    /// Wrap the governor module's unforgeable token, bound to the
    /// exact intent and execution tick the governor approved. This
    /// constructor is `pub(crate)` — visible to every module in the
    /// crate — but minting a permit requires a `GovernorToken`, and
    /// that token's private constructor (in `crate::governor`, plus
    /// its `cfg(test)`-only test minter) is the actual boundary: no
    /// other in-crate module can mint a token, hence no permit, in
    /// a production build.
    pub(crate) fn from_governor_token(
        token: crate::governor::GovernorToken,
        intent: &OrderIntent,
        execution: &MarketEvent,
    ) -> Self {
        Self {
            _token: token,
            bound_order_id: intent.order_id.clone(),
            bound_strategy_id: intent.strategy_id.clone(),
            bound_instrument: intent.instrument.clone(),
            bound_side: intent.side,
            bound_quantity: intent.quantity,
            bound_execution_event_id: execution.event_id.clone(),
        }
    }

    /// Test-only minter, visible only inside `crate::broker` and its
    /// `tests` submodule (private `fn`) — and bound, like every
    /// permit: it wraps the test token in the exact intent +
    /// execution tick supplied, so there is no unbound shape to
    /// redeem for an arbitrary intent in any build (F-1). Absent in
    /// production builds.
    #[cfg(test)]
    fn for_tests(intent: &OrderIntent, execution: &MarketEvent) -> Self {
        Self::from_governor_token(
            crate::governor::GovernorToken::mint_for_tests(),
            intent,
            execution,
        )
    }
}

impl PaperBroker {
    /// Shared buy pricing (F-2): slippage-adjusted price and notional
    /// exactly as `execute` charges them — ceiling arithmetic in both
    /// steps. The governor's position-cap projection calls this same
    /// helper (on the projected quantity), so its projected value can
    /// never diverge from the fill value the broker will post by a
    /// truncating-vs-ceiling difference at a boundary.
    pub(crate) fn buy_pricing(
        raw_price: Decimal,
        quantity: Decimal,
        slippage_bps: u32,
    ) -> Result<(Decimal, Decimal), String> {
        let factor = 10_000u32
            .checked_add(slippage_bps)
            .ok_or_else(|| "slippage bps overflows bps conversion".to_string())?;
        let adjusted = raw_price.mul_ratio_ceil(factor, 10_000)?;
        let notional = adjusted.checked_mul_ceil(quantity)?;
        Ok((adjusted, notional))
    }

    pub fn new(config: BrokerConfig, initial_cash: Decimal) -> Result<Self, String> {
        config.validate()?;
        if initial_cash.is_zero() || !initial_cash.is_positive() {
            return Err("initial paper cash must be positive".to_string());
        }
        Ok(PaperBroker {
            config,
            cash: initial_cash,
            positions: BTreeMap::new(),
            ledger: Ledger::new(),
            realized_pnl: Decimal::ZERO,
            total_fees: Decimal::ZERO,
            next_fill: 1,
        })
    }

    /// The configured cost model. The governor reads the slippage
    /// from here as authoritative (F-2): its floor and position-cap
    /// checks price the fill at the broker's own slippage, never at
    /// a caller-duplicated copy.
    pub fn config(&self) -> BrokerConfig {
        self.config
    }

    /// Read-only view of the ledger (F-10); mutations go through fills.
    pub fn ledger(&self) -> &Ledger {
        &self.ledger
    }

    pub fn cash(&self) -> Decimal {
        self.cash
    }

    pub fn position_quantity(&self, instrument: &str) -> Decimal {
        self.positions
            .get(instrument)
            .map(|p| p.quantity)
            .unwrap_or(Decimal::ZERO)
    }

    /// Execute an intent against an execution tick. The tick must be a
    /// price tick for the intent's instrument.
    ///
    /// Requires an `ExecutionPermit`: the only minter is the W3
    /// risk governor, which issues permits only for governed
    /// sessions that pass its §6 checks — the containment the
    /// charter states, enforced by the type system rather than by
    /// prose.
    ///
    /// Crate-visible (F-5): external callers execute only through
    /// the governor's `execute`, which derives its slippage from
    /// this broker's `config` and mints the permit internally. A
    /// caller-supplied lax `RiskLimits` + `pre_trade` composition
    /// against this method is not a public path, so no in-process
    /// caller can redeem a permit minted under limits other than
    /// the embedded §6 config.
    pub(crate) fn execute(
        &mut self,
        permit: &ExecutionPermit,
        intent: &OrderIntent,
        execution: &MarketEvent,
    ) -> Result<Fill, OrderRejection> {
        let reject = |code: &str, message: String| OrderRejection {
            code: code.to_string(),
            message,
        };
        // A permit only redeems for the exact intent + execution
        // tick it was issued for (F-1/F-3): every permit is bound
        // (all fields non-optional), so there is no unbound shape
        // that redeems for any intent.
        if permit.bound_order_id != intent.order_id
            || permit.bound_strategy_id != intent.strategy_id
            || permit.bound_instrument != intent.instrument
            || permit.bound_side != intent.side
            || permit.bound_quantity != intent.quantity
            || permit.bound_execution_event_id != execution.event_id
        {
            return Err(reject(
                "permit_mismatch",
                "execution permit was issued for a different intent or execution tick".to_string(),
            ));
        }
        if execution.kind != EventKind::PriceTick || execution.instrument != intent.instrument {
            return Err(reject(
                "execution_tick_mismatch",
                format!(
                    "execution event {} is not a price tick for {}",
                    execution.event_id, intent.instrument
                ),
            ));
        }
        if !intent.quantity.is_positive() {
            return Err(reject(
                "invalid_quantity",
                "order quantity must be positive".to_string(),
            ));
        }
        // Ordering is by replay identity, not strictly by timestamp
        // (F-6): a distinct tick later in the replay may share the
        // signal's event_ts. Reject only a strictly earlier tick, or
        // the signal tick itself.
        if execution.event_ts < intent.signal_ts
            || (execution.event_ts == intent.signal_ts
                && execution.event_id == intent.signal_event_id)
        {
            return Err(reject(
                "execution_before_signal",
                format!(
                    "execution tick {} at {} is not after signal tick {} at {} (no lookahead)",
                    execution.event_id,
                    execution.event_ts,
                    intent.signal_event_id,
                    intent.signal_ts
                ),
            ));
        }
        let price_data = execution.price.as_ref().ok_or_else(|| {
            reject(
                "execution_tick_mismatch",
                "execution tick carries no price payload".to_string(),
            )
        })?;
        if price_data.quote != "USD" {
            return Err(reject(
                "unsupported_quote",
                format!(
                    "execution tick {} is quoted in {}, but the paper book is USD",
                    execution.event_id, price_data.quote
                ),
            ));
        }
        let raw_price =
            Decimal::parse(&price_data.price).map_err(|e| reject("invalid_price", e))?;
        if !raw_price.is_positive() {
            return Err(reject(
                "invalid_price",
                "execution price must be positive".to_string(),
            ));
        }

        let (execution_price, notional, fee) = match intent.side {
            Side::Buy => {
                // Adverse rounding: buy price and notional ceiling, so
                // slippage never truncates a buy cost down.
                let (adjusted, notional) =
                    Self::buy_pricing(raw_price, intent.quantity, self.config.slippage_bps)
                        .map_err(|e| reject("arithmetic", e))?;
                let fee = notional
                    .mul_bps_ceil(self.config.fee_bps)
                    .map_err(|e| reject("arithmetic", e))?;
                (adjusted, notional, fee)
            }
            Side::Sell => {
                let adjusted = raw_price
                    .mul_ratio(10_000 - self.config.slippage_bps, 10_000)
                    .map_err(|e| reject("arithmetic", e))?;
                // F-7: slippage truncating a tiny sell price to zero
                // would remove the position for nothing; reject it.
                if adjusted.is_zero() {
                    return Err(reject(
                        "invalid_price",
                        "sell slippage truncates the adjusted price to zero".to_string(),
                    ));
                }
                let notional = adjusted
                    .checked_mul(intent.quantity)
                    .map_err(|e| reject("arithmetic", e))?;
                let fee = notional
                    .mul_bps_ceil(self.config.fee_bps)
                    .map_err(|e| reject("arithmetic", e))?;
                (adjusted, notional, fee)
            }
        };

        let fill_seq = self.next_fill;
        let fill_id = format!("fill-{fill_seq}");
        let transaction_id = format!("tx-{fill_seq}");

        // Precompute every post-ledger value before posting, so an
        // overflow cannot leave a half-applied fill behind.
        let new_total_fees = self
            .total_fees
            .checked_add(fee)
            .map_err(|e| reject("arithmetic", e))?;
        let new_next_fill = self
            .next_fill
            .checked_add(1)
            .ok_or_else(|| reject("arithmetic", "fill sequence overflow".to_string()))?;

        let realized_pnl = match intent.side {
            Side::Buy => {
                let total_cost = notional
                    .checked_add(fee)
                    .map_err(|e| reject("arithmetic", e))?;
                if self.cash < total_cost {
                    return Err(reject(
                        "insufficient_cash",
                        format!(
                            "buy needs {total_cost} (notional {notional} + fee {fee}), cash is {}",
                            self.cash
                        ),
                    ));
                }
                // Precompute all post-ledger values, then post, then
                // mutate — no failure after the ledger commits.
                let cash_posting = Decimal::ZERO
                    .checked_sub(total_cost)
                    .map_err(|e| reject("arithmetic", e))?;
                let new_cash = self
                    .cash
                    .checked_sub(total_cost)
                    .map_err(|e| reject("arithmetic", e))?;
                let (existing_qty, existing_cost) = self
                    .positions
                    .get(&intent.instrument)
                    .map(|p| (p.quantity, p.cost_basis))
                    .unwrap_or((Decimal::ZERO, Decimal::ZERO));
                let new_quantity = existing_qty
                    .checked_add(intent.quantity)
                    .map_err(|e| reject("arithmetic", e))?;
                let new_cost_basis = existing_cost
                    .checked_add(notional)
                    .map_err(|e| reject("arithmetic", e))?;
                self.ledger
                    .append_transaction(
                        &transaction_id,
                        &fill_id,
                        vec![
                            Posting {
                                account: Account::Cash,
                                amount: cash_posting,
                                instrument: None,
                            },
                            Posting {
                                account: Account::Inventory,
                                amount: notional,
                                instrument: Some(intent.instrument.clone()),
                            },
                            Posting {
                                account: Account::FeeExpense,
                                amount: fee,
                                instrument: None,
                            },
                        ],
                    )
                    .map_err(|e| reject("ledger", e))?;
                self.cash = new_cash;
                let position =
                    self.positions
                        .entry(intent.instrument.clone())
                        .or_insert(Position {
                            quantity: Decimal::ZERO,
                            cost_basis: Decimal::ZERO,
                        });
                position.quantity = new_quantity;
                position.cost_basis = new_cost_basis;
                Decimal::ZERO
            }
            Side::Sell => {
                let held = self.position_quantity(&intent.instrument);
                if held < intent.quantity {
                    return Err(reject(
                        "insufficient_position",
                        format!(
                            "sell of {} {} exceeds held position {held} (no shorting in paper mode)",
                            intent.quantity, intent.instrument
                        ),
                    ));
                }
                let proceeds = notional
                    .checked_sub(fee)
                    .map_err(|e| reject("arithmetic", e))?;
                let (cost_removed, remaining_qty, remaining_cost) = {
                    let position = self
                        .positions
                        .get(&intent.instrument)
                        .expect("position checked above");
                    if intent.quantity == position.quantity {
                        (position.cost_basis, Decimal::ZERO, Decimal::ZERO)
                    } else {
                        let mut removed = Decimal::proportional_ceil(
                            position.cost_basis,
                            intent.quantity,
                            position.quantity,
                        )
                        .map_err(|e| reject("arithmetic", e))?;
                        // F-8: ceiling a tiny basis can remove the whole
                        // basis on a partial sell, leaving quantity with
                        // zero cost. Leave at least one scaled unit.
                        if position.cost_basis.is_positive() && removed >= position.cost_basis {
                            removed = position
                                .cost_basis
                                .checked_sub(Decimal::ONE_UNIT)
                                .map_err(|e| reject("arithmetic", e))?;
                        }
                        (
                            removed,
                            position
                                .quantity
                                .checked_sub(intent.quantity)
                                .map_err(|e| reject("arithmetic", e))?,
                            position
                                .cost_basis
                                .checked_sub(removed)
                                .map_err(|e| reject("arithmetic", e))?,
                        )
                    }
                };
                // Gross trading PnL: notional minus cost removed. The
                // fee is expensed separately (FeeExpense posting), which
                // is what makes the four postings balance:
                // (notional - fee) - cost + fee - (notional - cost) = 0.
                let realized = notional
                    .checked_sub(cost_removed)
                    .map_err(|e| reject("arithmetic", e))?;
                // Precompute all post-ledger values, then post, then
                // mutate — no failure after the ledger commits.
                let inventory_posting = Decimal::ZERO
                    .checked_sub(cost_removed)
                    .map_err(|e| reject("arithmetic", e))?;
                let realized_posting = Decimal::ZERO
                    .checked_sub(realized)
                    .map_err(|e| reject("arithmetic", e))?;
                let new_cash = self
                    .cash
                    .checked_add(proceeds)
                    .map_err(|e| reject("arithmetic", e))?;
                let new_realized_pnl = self
                    .realized_pnl
                    .checked_add(realized)
                    .map_err(|e| reject("arithmetic", e))?;
                self.ledger
                    .append_transaction(
                        &transaction_id,
                        &fill_id,
                        vec![
                            Posting {
                                account: Account::Cash,
                                amount: proceeds,
                                instrument: None,
                            },
                            Posting {
                                account: Account::Inventory,
                                amount: inventory_posting,
                                instrument: Some(intent.instrument.clone()),
                            },
                            Posting {
                                account: Account::FeeExpense,
                                amount: fee,
                                instrument: None,
                            },
                            Posting {
                                account: Account::RealizedPnl,
                                amount: realized_posting,
                                instrument: None,
                            },
                        ],
                    )
                    .map_err(|e| reject("ledger", e))?;
                self.cash = new_cash;
                if remaining_qty.is_zero() {
                    self.positions.remove(&intent.instrument);
                } else if let Some(position) = self.positions.get_mut(&intent.instrument) {
                    position.quantity = remaining_qty;
                    position.cost_basis = remaining_cost;
                }
                self.realized_pnl = new_realized_pnl;
                realized
            }
        };

        self.total_fees = new_total_fees;
        self.next_fill = new_next_fill;

        Ok(Fill {
            fill_id,
            order_id: intent.order_id.clone(),
            strategy_id: intent.strategy_id.clone(),
            instrument: intent.instrument.clone(),
            side: intent.side,
            quantity: intent.quantity,
            signal_event_id: intent.signal_event_id.clone(),
            execution_event_id: execution.event_id.clone(),
            signal_ts: intent.signal_ts,
            execution_ts: execution.event_ts,
            execution_price,
            notional,
            fee,
            realized_pnl,
            cash_after: self.cash,
            position_after: self.position_quantity(&intent.instrument),
            ledger_transaction_id: transaction_id,
        })
    }

    /// Mark the book to the latest prices.
    pub fn report(
        &self,
        latest_prices: &BTreeMap<String, Decimal>,
    ) -> Result<PortfolioReport, String> {
        let mut positions = Vec::new();
        let mut market_value = Decimal::ZERO;
        let mut unrealized = Decimal::ZERO;
        for (instrument, position) in &self.positions {
            let latest = latest_prices
                .get(instrument)
                .copied()
                .ok_or_else(|| format!("no latest price for held instrument {instrument}"))?;
            let value = latest.checked_mul(position.quantity)?;
            let pnl = value.checked_sub(position.cost_basis)?;
            market_value = market_value.checked_add(value)?;
            unrealized = unrealized.checked_add(pnl)?;
            positions.push(PositionReport {
                instrument: instrument.clone(),
                quantity: position.quantity,
                average_cost: position.average_cost()?,
                cost_basis: position.cost_basis,
                latest_price: latest,
                market_value: value,
                unrealized_pnl: pnl,
            });
        }
        Ok(PortfolioReport {
            cash: self.cash,
            positions,
            market_value,
            equity: self.cash.checked_add(market_value)?,
            unrealized_pnl: unrealized,
            realized_pnl: self.realized_pnl,
            total_fees: self.total_fees,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::PriceData;

    fn tick(instrument: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            "dia",
            "ethereum",
            instrument,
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

    fn intent(side: Side, quantity: &str, order: u32) -> OrderIntent {
        OrderIntent {
            order_id: format!("order-{order}"),
            strategy_id: "test".to_string(),
            instrument: "PLUME".to_string(),
            side,
            quantity: Decimal::parse(quantity).unwrap(),
            signal_event_id: "signal".to_string(),
            signal_ts: 0,
            reason: "test".to_string(),
        }
    }

    fn broker() -> PaperBroker {
        PaperBroker::new(
            BrokerConfig {
                fee_bps: 10,
                slippage_bps: 5,
            },
            Decimal::parse("100000").unwrap(),
        )
        .unwrap()
    }

    #[test]
    fn buy_applies_slippage_and_fee_and_posts_balanced_ledger() {
        let mut broker = broker();
        let fill = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "1000", 1),
                    &tick("PLUME", "10", 10),
                ),
                &intent(Side::Buy, "1000", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap();
        // Slippage: 10 * 1.0005 = 10.005; notional 10005; fee 0.1% = 10.005.
        assert_eq!(fill.execution_price.to_string(), "10.005");
        assert_eq!(fill.notional.to_string(), "10005");
        assert_eq!(fill.fee.to_string(), "10.005");
        assert_eq!(fill.cash_after.to_string(), "89984.995");
        assert_eq!(fill.position_after.to_string(), "1000");
        assert_eq!(broker.ledger().trial_balance().unwrap(), Decimal::ZERO);
    }

    /// W7 (PR #247 F-2 residual): the ceiling rounding is pinned
    /// at the broker surface — a tiny trade still pays a nonzero
    /// fee (never rounded down to free), and a full-position sell
    /// removes the entire cost basis, leaving no dust position.
    #[test]
    fn w7_tiny_fee_never_rounds_to_zero_and_full_sell_leaves_no_dust() {
        let mut broker = broker();
        // Notional 0.00001: a truncating fee would be exactly 0.
        let buy = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "0.001", 1),
                    &tick("PLUME", "0.01", 10),
                ),
                &intent(Side::Buy, "0.001", 1),
                &tick("PLUME", "0.01", 10),
            )
            .unwrap();
        assert!(
            buy.fee.is_positive(),
            "tiny trade fee must round up, got {}",
            buy.fee
        );
        let sell = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "0.001", 2),
                    &tick("PLUME", "0.01", 20),
                ),
                &intent(Side::Sell, "0.001", 2),
                &tick("PLUME", "0.01", 20),
            )
            .unwrap();
        assert_eq!(sell.position_after, Decimal::ZERO);
        let report = broker.report(&std::collections::BTreeMap::new()).unwrap();
        assert!(
            report.positions.is_empty(),
            "full sell must leave no dust position: {:?}",
            report.positions
        );
    }

    #[test]
    fn sell_closes_position_and_realises_pnl() {
        let mut broker = broker();
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "1000", 1),
                    &tick("PLUME", "10", 10),
                ),
                &intent(Side::Buy, "1000", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap();
        let fill = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "1000", 2),
                    &tick("PLUME", "12", 20),
                ),
                &intent(Side::Sell, "1000", 2),
                &tick("PLUME", "12", 20),
            )
            .unwrap();
        // Sell price 12 * 0.9995 = 11.994; notional 11994; fee 11.994;
        // cost removed 10005 → gross realised 11994 - 10005 = 1989
        // (fees expensed separately: net = 1989 - 21.999 total fees).
        assert_eq!(fill.realized_pnl.to_string(), "1989");
        assert_eq!(fill.position_after.to_string(), "0");
        assert_eq!(broker.ledger().trial_balance().unwrap(), Decimal::ZERO);
        let report = broker.report(&BTreeMap::new()).unwrap();
        assert_eq!(report.realized_pnl.to_string(), "1989");
        assert_eq!(report.total_fees.to_string(), "21.999");
    }

    #[test]
    fn non_usd_execution_tick_is_rejected() {
        let mut broker = broker();
        let mut t = tick("PLUME", "10", 10);
        t.price.as_mut().unwrap().quote = "EUR".to_string();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &t),
                &intent(Side::Buy, "1", 1),
                &t,
            )
            .unwrap_err();
        assert_eq!(err.code, "unsupported_quote");
        assert!(broker.ledger().entries().is_empty());
    }

    #[test]
    fn execution_at_or_before_signal_is_rejected() {
        let mut broker = broker();
        // intent() stamps signal_ts 0 / signal_event_id "signal".
        // Strictly earlier ticks, and the signal tick itself, look ahead.
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &tick("PLUME", "10", -1)),
                &intent(Side::Buy, "1", 1),
                &tick("PLUME", "10", -1),
            )
            .unwrap_err();
        assert_eq!(err.code, "execution_before_signal");
        let mut same_tick = tick("PLUME", "10", 0);
        same_tick.event_id = "signal".to_string();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &same_tick),
                &intent(Side::Buy, "1", 1),
                &same_tick,
            )
            .unwrap_err();
        assert_eq!(err.code, "execution_before_signal");
        assert!(broker.ledger().entries().is_empty());
        // F-6: a distinct next tick at the same event_ts fills.
        let fill = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &tick("PLUME", "10", 0)),
                &intent(Side::Buy, "1", 1),
                &tick("PLUME", "10", 0),
            )
            .unwrap();
        assert_eq!(fill.execution_ts, fill.signal_ts);
        assert_ne!(fill.execution_event_id, fill.signal_event_id);
    }

    #[test]
    fn buy_slippage_ceilings_tiny_price() {
        let mut broker = broker();
        let fill = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "1", 1),
                    &tick("PLUME", "0.000000000000000001", 10),
                ),
                &intent(Side::Buy, "1", 1),
                &tick("PLUME", "0.000000000000000001", 10),
            )
            .unwrap();
        assert_eq!(fill.execution_price.to_string(), "0.000000000000000002");
        assert_eq!(fill.notional.to_string(), "0.000000000000000002");
    }

    #[test]
    fn buy_beyond_cash_is_rejected_without_state_change() {
        let mut broker = broker();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "20000", 1),
                    &tick("PLUME", "10", 10),
                ),
                &intent(Side::Buy, "20000", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap_err();
        assert_eq!(err.code, "insufficient_cash");
        assert_eq!(broker.cash().to_string(), "100000");
        assert!(broker.ledger().entries().is_empty());
    }

    #[test]
    fn sell_without_position_is_rejected() {
        let mut broker = broker();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Sell, "1", 1), &tick("PLUME", "10", 10)),
                &intent(Side::Sell, "1", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap_err();
        assert_eq!(err.code, "insufficient_position");
    }

    #[test]
    fn overflowing_second_buy_is_rejected_without_state_change() {
        let mut broker = broker();
        // Largest quantity whose scaled value fits i128, at the smallest
        // positive price so the first buy easily fits the cash.
        let huge = "170141183460469231731";
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, huge, 1),
                    &tick("PLUME", "0.000000000000000001", 10),
                ),
                &intent(Side::Buy, huge, 1),
                &tick("PLUME", "0.000000000000000001", 10),
            )
            .unwrap();
        let cash_before = broker.cash();
        let entries_before = broker.ledger().entries().len();
        // Quantity addition would overflow — after the ledger post in
        // the old code. It must now fail before any state moves.
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, huge, 2),
                    &tick("PLUME", "0.000000000000000001", 20),
                ),
                &intent(Side::Buy, huge, 2),
                &tick("PLUME", "0.000000000000000001", 20),
            )
            .unwrap_err();
        assert_eq!(err.code, "arithmetic");
        assert_eq!(broker.cash(), cash_before);
        assert_eq!(broker.ledger().entries().len(), entries_before);
        assert_eq!(broker.position_quantity("PLUME").to_string(), huge);
    }

    #[test]
    fn overflowing_second_sell_is_rejected_without_state_change() {
        let mut broker = broker();
        let huge_price = "170141183460469231731";
        broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &tick("PLUME", "1", 10)),
                &intent(Side::Buy, "1", 1),
                &tick("PLUME", "1", 10),
            )
            .unwrap();
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "1", 2),
                    &tick("PLUME", huge_price, 20),
                ),
                &intent(Side::Sell, "1", 2),
                &tick("PLUME", huge_price, 20),
            )
            .unwrap();
        broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 3), &tick("PLUME", "1", 30)),
                &intent(Side::Buy, "1", 3),
                &tick("PLUME", "1", 30),
            )
            .unwrap();
        let cash_before = broker.cash();
        let entries_before = broker.ledger().entries().len();
        // Cash/realised-PnL addition would overflow — after the ledger
        // post in the old code. It must now fail before any state moves.
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "1", 4),
                    &tick("PLUME", huge_price, 40),
                ),
                &intent(Side::Sell, "1", 4),
                &tick("PLUME", huge_price, 40),
            )
            .unwrap_err();
        assert_eq!(err.code, "arithmetic");
        assert_eq!(broker.cash(), cash_before);
        assert_eq!(broker.ledger().entries().len(), entries_before);
        assert_eq!(broker.position_quantity("PLUME").to_string(), "1");
    }

    #[test]
    fn partial_sell_of_tiny_basis_leaves_one_unit() {
        // F-8: buy 0.5 at the smallest price -> 1 scaled unit of cost
        // (price ceilings to 2 units, notional ceilings to 1). Selling
        // 1 scaled unit of quantity must not remove the whole basis.
        let mut broker = broker();
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "0.5", 1),
                    &tick("PLUME", "0.000000000000000001", 10),
                ),
                &intent(Side::Buy, "0.5", 1),
                &tick("PLUME", "0.000000000000000001", 10),
            )
            .unwrap();
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "0.000000000000000001", 2),
                    &tick("PLUME", "1", 20),
                ),
                &intent(Side::Sell, "0.000000000000000001", 2),
                &tick("PLUME", "1", 20),
            )
            .unwrap();
        let mut prices = BTreeMap::new();
        prices.insert("PLUME".to_string(), Decimal::parse("1").unwrap());
        let report = broker.report(&prices).unwrap();
        assert_eq!(report.positions.len(), 1);
        assert_eq!(
            report.positions[0].quantity.to_string(),
            "0.499999999999999999"
        );
        assert_eq!(
            report.positions[0].cost_basis.to_string(),
            "0.000000000000000001"
        );
    }

    #[test]
    fn sell_slippage_truncating_tiny_price_to_zero_is_rejected() {
        // F-7: 1 scaled unit at >5000 bps sell slippage adjusts to 0.
        let mut broker = PaperBroker::new(
            BrokerConfig {
                fee_bps: 10,
                slippage_bps: 6000,
            },
            Decimal::parse("100000").unwrap(),
        )
        .unwrap();
        broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Buy, "1", 1),
                    &tick("PLUME", "0.000000000000000001", 10),
                ),
                &intent(Side::Buy, "1", 1),
                &tick("PLUME", "0.000000000000000001", 10),
            )
            .unwrap();
        let entries_before = broker.ledger().entries().len();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(
                    &intent(Side::Sell, "1", 2),
                    &tick("PLUME", "0.000000000000000001", 20),
                ),
                &intent(Side::Sell, "1", 2),
                &tick("PLUME", "0.000000000000000001", 20),
            )
            .unwrap_err();
        assert_eq!(err.code, "invalid_price");
        assert_eq!(broker.position_quantity("PLUME").to_string(), "1");
        assert_eq!(broker.ledger().entries().len(), entries_before);
    }

    #[test]
    fn report_marks_open_position_to_market() {
        let mut broker = broker();
        broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "100", 1), &tick("PLUME", "10", 10)),
                &intent(Side::Buy, "100", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap();
        let mut prices = BTreeMap::new();
        prices.insert("PLUME".to_string(), Decimal::parse("11").unwrap());
        let report = broker.report(&prices).unwrap();
        assert_eq!(report.positions.len(), 1);
        assert_eq!(report.positions[0].market_value.to_string(), "1100");
        assert_eq!(report.positions[0].unrealized_pnl.to_string(), "99.5");
        assert_eq!(
            report.equity,
            report.cash.checked_add(report.market_value).unwrap()
        );
    }

    #[test]
    fn permit_minted_for_another_intent_is_rejected() {
        let mut broker = broker();
        let err = broker
            .execute(
                &ExecutionPermit::for_tests(&intent(Side::Buy, "1", 1), &tick("PLUME", "10", 10)),
                &intent(Side::Buy, "2", 1),
                &tick("PLUME", "10", 10),
            )
            .unwrap_err();
        assert_eq!(err.code, "permit_mismatch");
        assert!(broker.ledger().entries().is_empty());
    }
}
