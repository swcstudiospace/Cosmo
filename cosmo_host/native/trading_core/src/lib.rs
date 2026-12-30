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
//! - [`dia_series`]: the DIA PLUME series ingestion (Trading Revival A1) -
//!   in-window polling into an append-only, provenance-carrying poll log
//!   under the paper archive, plus the deterministic archive rebuild.
//! - [`broker`]: the paper broker (W2) — order intent → simulated fill
//!   under fee/slippage models; positions and cash; arithmetic reality
//!   only (risk governance is the governor's, not this module's).
//! - [`governor`]: the risk governor (W3) — the §6 standing limits as
//!   a pre-trade + on-tick layer over the broker, and the only minter
//!   of the broker's execution permits (F-1 full disposition).
//! - learning: the Learning Continuum Bridge (W4) - lesson schema, capture from governor halt receipts, and the recall/apply examination harness. Lesson ids are keyed (HMAC) under a provisioned keyring, and the apply gate verifies against ledger-retained evidence (W4 remainder).
//! - [`witness`]: the Chain Witness Adapter (W6) - RFC 6962 Merkle roots over ledger/attestation leaves, the seam-compatible substrate:v1: memo anchor, and memo-only transaction building/signing for any SVM endpoint (Solana devnet first, the SOON chain second); pure, no network IO (the witness_anchor binary drives RPC via curl).
//! - [`ledger`]: the double-entry-style paper PnL ledger (W2) that every
//!   fill posts a balanced transaction to.
//! - [`sqd_series`]: the SQD Portal series materialisation + Portal
//!   health check (Trading Revival A2) — a recorded `/stream` payload
//!   becomes a continuous, provenance-carrying archive series with gaps
//!   named, and a zero-event Portal yield halts loudly in the
//!   health-check step (shadow only; not wired into the live P3 path).
//! - [`shadow_session`]: the shadow series-consumption contract (Trading Revival A3) — a shadow session steps a strategy across an archived series window (A1 DIA / A2 SQD), every intent governor-permitted and every evaluation ledgered; shadow only, never the live P3 path.
//! - [`session`]: the paper-session runner (paper-run phase P2) — the
//!   session lifecycle around the governed engine for a live paper run:
//!   feed assembly with recorded per-feed status, `PaperRun`-origin
//!   lesson capture in the production path, a witness root over the
//!   session artefacts, and the close-out report (CHARTER §6 metrics).
//! - `iceberg_archive`: the Iceberg archive-tier read path (feature
//!   `iceberg-replay`) - load a dataset by Iceberg snapshot ID from
//!   the archive.trading_events table and feed it to the same replay API.
//!
//! - [`host`]: the W5 host-integration seam - key provisioning,
//!   custody split, run attestation, and the live gate policy
//!   decision surface (W4 addendum-9 carry list).
//!
//! Paper only. This crate holds no production keys. The learning
//! module's lesson keyring is provisioned by the host through the
//! [`host`] seam (a secret file or a named environment variable
//! on the host); the crate itself ships no production secret, and
//! until the host provisions one the keyring runs under a publicly
//! known, labelled development key that status surfaces can detect
//! via `host::KeyPosture` (F-47 wording: the seam is the
//! provisioning mechanism; the dev default is a test posture, not
//! a production key story) - and, in its default build,
//! performs no network IO except in the `build_sample` binary, which
//! shells out to `curl` against the egress-allowlisted data sources
//! (see `docs/trading/CHARTER-AND-SAFETY-SPEC.md`). When the
//! non-default `iceberg-replay` feature is enabled, the feature-gated
//! `iceberg_archive` module (and the `iceberg_replay` binary) perform
//! catalog/S3 network IO from the library against their configured
//! endpoints; that posture does not apply to default/host builds.

#![forbid(unsafe_code)]

pub mod archive;
pub mod backtest;
pub mod broker;
pub mod dia_series;
pub mod event;
pub mod governor;
pub mod host;
#[cfg(feature = "iceberg-replay")]
pub mod iceberg_archive;
pub mod learning;
pub mod ledger;
pub mod money;
pub mod quality;
pub mod session;
pub mod shadow_session;
pub mod source;
pub mod sqd_series;
pub mod witness;

/// The version of this crate.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
