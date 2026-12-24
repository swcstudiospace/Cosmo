//! Trading core: the Cosmo Trading Component's Rust heart (W1–W3).
//!
//! This crate is the **normative source** of the normalised market-event
//! schema. The Elixir mirror (`CosmoHost.Trading.MarketEvent`) copies its
//! field shape for host-side use; where the two disagree, this crate governs.
//!
//! Contents:
//! - [`event`]: the `MarketEvent` schema (chain events + price ticks, every
//!   event carrying provenance and a confidence score).
//! - [`source`]: one trait, four source adapters (SQD Portal, DIA, Pyth
//!   Hermes, CoinMarketCap). Adapters parse recorded payloads; tests run on
//!   committed fixtures so CI is deterministic and keyless.
//! - [`quality`]: pure data-quality gates (staleness, block gaps,
//!   cross-source price disagreement).
//! - [`archive`]: canonical JSONL archive + SHA-256 manifest, and replay.
//! - [`money`]: exact fixed-point decimal arithmetic (18 fractional
//!   digits, 256-bit intermediates) for prices, quantities and cash.
//! - [`backtest`]: the deterministic event-driven backtest engine (W2) —
//!   next-tick execution (no lookahead) and a reproducibility hash on
//!   every run.
//! - [`broker`]: the paper broker (W2) — order intent → simulated fill
//!   under fee/slippage models; positions and cash; arithmetic reality
//!   only (risk governance is the governor's, not this module's).
//! - [`governor`]: the risk governor (W3) — the §6 standing limits as
//!   a pre-trade + on-tick layer over the broker, and the only minter
//!   of the broker's execution permits (F-1 full disposition).
//! - [`ledger`]: the double-entry-style paper PnL ledger (W2) that every
//!   fill posts a balanced transaction to.
//!
//! Paper only. This crate holds no keys and performs no network IO except
//! in the `build_sample` binary, which shells out to `curl` against the
//! egress-allowlisted data sources (see `docs/trading/CHARTER-AND-SAFETY-SPEC.md`).

#![forbid(unsafe_code)]

pub mod archive;
pub mod backtest;
pub mod broker;
pub mod event;
pub mod governor;
pub mod ledger;
pub mod money;
pub mod quality;
pub mod source;

/// The version of this crate.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
