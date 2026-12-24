//! Trading core: the Cosmo Trading Component's market-data foundation (W1).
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
//! - `iceberg_archive`: the Iceberg archive-tier read path (feature
//!   `iceberg-replay`) - load a dataset by Iceberg snapshot ID from
//!   the archive.trading_events table and feed it to the same replay API.
//!
//! Paper only. This crate holds no keys and, in its default build,
//! performs no network IO except in the `build_sample` binary, which
//! shells out to `curl` against the egress-allowlisted data sources
//! (see `docs/trading/CHARTER-AND-SAFETY-SPEC.md`). When the
//! non-default `iceberg-replay` feature is enabled, the feature-gated
//! `iceberg_archive` module (and the `iceberg_replay` binary) perform
//! catalog/S3 network IO from the library against their configured
//! endpoints; that posture does not apply to default/host builds.

#![forbid(unsafe_code)]

pub mod archive;
pub mod event;
#[cfg(feature = "iceberg-replay")]
pub mod iceberg_archive;
pub mod quality;
pub mod source;

/// The version of this crate.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
