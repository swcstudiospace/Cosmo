//! The normalised market-event schema — the normative definition.
//!
//! Every event, whatever its source, carries the same provenance envelope:
//! `source`, `instrument`, `chain`, `event_ts` (when it happened at the
//! source), `ingest_ts` (when this component ingested it) and
//! `confidence_bps` (0–10_000). A number without lineage does not trade,
//! even on paper (build plan §3), so no field of the envelope is optional.
//!
//! Serialisation is deterministic: struct fields serialise in declaration
//! order, prices are decimal strings (never floats), and the archive layer
//! emits events in canonical order. The same events always produce the
//! same archive bytes, so archive hashes are reproducible.

use serde::{Deserialize, Serialize};

/// Schema version of `MarketEvent`. Bump on any field change; the Elixir
/// mirror carries the same version.
pub const SCHEMA_VERSION: u32 = 1;

/// What kind of thing happened.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EventKind {
    /// A chain block header.
    ChainBlock,
    /// A transaction inside a block.
    ChainTx,
    /// A log emitted by a contract inside a transaction.
    ChainLog,
    /// A price observation for an instrument.
    PriceTick,
}

/// Payload for [`EventKind::ChainBlock`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BlockData {
    pub number: u64,
    pub hash: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parent_hash: Option<String>,
    pub tx_count: u64,
}

/// Payload for [`EventKind::ChainTx`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TxData {
    pub hash: String,
    pub block_number: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    /// Native value as the source reported it (decimal string).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
}

/// Payload for [`EventKind::ChainLog`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LogData {
    pub block_number: u64,
    pub tx_hash: String,
    pub log_index: u64,
    pub address: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub topic0: Option<String>,
}

/// Payload for [`EventKind::PriceTick`]. `price` is a decimal string in
/// units of `quote` so serialisation never depends on float formatting.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PriceData {
    pub price: String,
    pub quote: String,
    /// Power-of-ten exponent the source applied to its raw integer price
    /// (Pyth-style), when the source reports one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub expo: Option<i32>,
    /// 24h volume as the source reported it (decimal string), when present.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub volume_24h: Option<String>,
}

/// One normalised market event. Exactly one of the payload fields is set,
/// matching `kind`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MarketEvent {
    pub schema_version: u32,
    /// Deterministic id: `<source>:<scope>:<kind-specific key>`.
    pub event_id: String,
    pub kind: EventKind,
    /// Adapter that produced this event (`sqd_portal`, `dia`,
    /// `pyth_hermes`, `coinmarketcap`).
    pub source: String,
    /// Asset the event is about (`PLUME`, `BTC`, …). Chain events use the
    /// chain's native asset.
    pub instrument: String,
    /// Network the event describes (`plume-mainnet`, `ethereum`, …).
    pub chain: String,
    /// When the event happened at the source, unix seconds.
    pub event_ts: i64,
    /// When this component ingested the event, unix seconds. Supplied by
    /// the caller (recorded in the sample envelope) so replay reproduces
    /// archives byte-for-byte.
    pub ingest_ts: i64,
    /// Confidence/quality of this observation, basis points 0–10_000.
    pub confidence_bps: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub block: Option<BlockData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tx: Option<TxData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub log: Option<LogData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub price: Option<PriceData>,
}

impl MarketEvent {
    // The envelope is the schema: one parameter per provenance field,
    // grouped here so every constructor stamps a complete envelope.
    #[allow(clippy::too_many_arguments)]
    fn base(
        event_id: String,
        kind: EventKind,
        source: &str,
        instrument: &str,
        chain: &str,
        event_ts: i64,
        ingest_ts: i64,
        confidence_bps: u32,
    ) -> Self {
        MarketEvent {
            schema_version: SCHEMA_VERSION,
            event_id,
            kind,
            source: source.to_string(),
            instrument: instrument.to_string(),
            chain: chain.to_string(),
            event_ts,
            ingest_ts,
            confidence_bps,
            block: None,
            tx: None,
            log: None,
            price: None,
        }
    }

    /// A chain block event.
    pub fn chain_block(
        source: &str,
        chain: &str,
        instrument: &str,
        ingest_ts: i64,
        confidence_bps: u32,
        block: BlockData,
        event_ts: i64,
    ) -> Self {
        let mut ev = Self::base(
            format!("{source}:{chain}:block:{}", block.number),
            EventKind::ChainBlock,
            source,
            instrument,
            chain,
            event_ts,
            ingest_ts,
            confidence_bps,
        );
        ev.block = Some(block);
        ev
    }

    /// A chain transaction event.
    pub fn chain_tx(
        source: &str,
        chain: &str,
        instrument: &str,
        ingest_ts: i64,
        confidence_bps: u32,
        tx: TxData,
        event_ts: i64,
    ) -> Self {
        let mut ev = Self::base(
            format!("{source}:{chain}:tx:{}", tx.hash),
            EventKind::ChainTx,
            source,
            instrument,
            chain,
            event_ts,
            ingest_ts,
            confidence_bps,
        );
        ev.tx = Some(tx);
        ev
    }

    /// A chain log event.
    pub fn chain_log(
        source: &str,
        chain: &str,
        instrument: &str,
        ingest_ts: i64,
        confidence_bps: u32,
        log: LogData,
        event_ts: i64,
    ) -> Self {
        let mut ev = Self::base(
            format!("{source}:{chain}:log:{}:{}", log.tx_hash, log.log_index),
            EventKind::ChainLog,
            source,
            instrument,
            chain,
            event_ts,
            ingest_ts,
            confidence_bps,
        );
        ev.log = Some(log);
        ev
    }

    /// A price tick event.
    pub fn price_tick(
        source: &str,
        chain: &str,
        instrument: &str,
        ingest_ts: i64,
        confidence_bps: u32,
        price: PriceData,
        event_ts: i64,
    ) -> Self {
        let mut ev = Self::base(
            format!("{source}:{instrument}:price:{event_ts}"),
            EventKind::PriceTick,
            source,
            instrument,
            chain,
            event_ts,
            ingest_ts,
            confidence_bps,
        );
        ev.price = Some(price);
        ev
    }

    /// The event's block number, if it is a chain event carrying one.
    pub fn block_number(&self) -> Option<u64> {
        match self.kind {
            EventKind::ChainBlock => self.block.as_ref().map(|b| b.number),
            EventKind::ChainTx => self.tx.as_ref().map(|t| t.block_number),
            EventKind::ChainLog => self.log.as_ref().map(|l| l.block_number),
            EventKind::PriceTick => None,
        }
    }

    /// The event's price as an `f64`, if it is a price tick. Used only by
    /// the data-quality comparisons; the stored form stays a string.
    pub fn price_f64(&self) -> Option<f64> {
        self.price.as_ref().and_then(|p| p.price.parse().ok())
    }

    /// Serialise to the canonical one-line JSON form used in archives.
    pub fn to_canonical_json(&self) -> String {
        serde_json::to_string(self).expect("MarketEvent serialisation is infallible")
    }
}

/// Render an integer price scaled by a power-of-ten exponent as a plain
/// decimal string (Pyth reports `price * 10^expo`). Pure string work — no
/// floats — so the result is exact and stable.
pub fn scaled_decimal(raw: &str, expo: i32) -> String {
    let neg = raw.starts_with('-');
    let digits: String = raw.chars().filter(|c| c.is_ascii_digit()).collect();
    let digits = digits.trim_start_matches('0');
    let digits = if digits.is_empty() { "0" } else { digits };
    let sign = if neg && digits != "0" { "-" } else { "" };
    if expo >= 0 {
        return format!("{sign}{digits}{}", "0".repeat(expo as usize));
    }
    let places = (-expo) as usize;
    let len = digits.len();
    if len > places {
        let (int, frac) = digits.split_at(len - places);
        let frac = frac.trim_end_matches('0');
        if frac.is_empty() {
            format!("{sign}{int}")
        } else {
            format!("{sign}{int}.{frac}")
        }
    } else {
        let frac = format!("{}{}", "0".repeat(places - len), digits);
        let frac = frac.trim_end_matches('0');
        if frac.is_empty() {
            format!("{sign}0")
        } else {
            format!("{sign}0.{frac}")
        }
    }
}

/// Parse an RFC 3339 timestamp (`2026-12-24T11:29:59Z`, fractional seconds
/// and numeric offsets tolerated) to unix seconds. No date crate: the
/// civil-date conversion is the standard days-from-civil algorithm.
pub fn rfc3339_to_unix(s: &str) -> Option<i64> {
    let s = s.trim();
    let (date, rest) = s.split_once('T').or_else(|| s.split_once(' '))?;
    let mut dparts = date.split('-');
    let year: i64 = dparts.next()?.parse().ok()?;
    let month: i64 = dparts.next()?.parse().ok()?;
    let day: i64 = dparts.next()?.parse().ok()?;

    let (time, offset_secs) = if let Some(t) = rest.strip_suffix('Z') {
        (t, 0i64)
    } else if let Some(idx) = rest.rfind(['+', '-']) {
        // A '-' at position 0 belongs to the time itself only for negative
        // years in the time part, which RFC 3339 times never have; the
        // first '+'/'-' after the seconds is the offset sign.
        let (t, off) = rest.split_at(idx);
        let sign = if rest.as_bytes()[idx] == b'+' { 1 } else { -1 };
        let mut oparts = off[1..].split(':');
        let oh: i64 = oparts.next()?.parse().ok()?;
        let om: i64 = oparts.next().unwrap_or("0").parse().ok()?;
        (t, sign * (oh * 3600 + om * 60))
    } else {
        (rest, 0)
    };
    let time = time.split('.').next()?;
    let mut tparts = time.split(':');
    let hour: i64 = tparts.next()?.parse().ok()?;
    let min: i64 = tparts.next()?.parse().ok()?;
    let sec: i64 = tparts.next().unwrap_or("0").parse().ok()?;

    // Days from civil (Howard Hinnant's algorithm).
    let y = if month <= 2 { year - 1 } else { year };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;

    Some(days * 86400 + hour * 3600 + min * 60 + sec - offset_secs)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_tick() -> MarketEvent {
        MarketEvent::price_tick(
            "dia",
            "ethereum",
            "PLUME",
            1_798_111_800,
            8_000,
            PriceData {
                price: "0.008846748264270335".to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: Some("3707350.69".to_string()),
            },
            1_798_111_799,
        )
    }

    #[test]
    fn serialisation_is_deterministic() {
        let ev = sample_tick();
        let a = ev.to_canonical_json();
        let b = ev.to_canonical_json();
        assert_eq!(a, b);
        // Field order is the declaration order — pinned so archive bytes
        // (and therefore hashes) cannot drift silently.
        assert!(a.starts_with(
            "{\"schema_version\":1,\"event_id\":\"dia:PLUME:price:1798111799\",\"kind\":\"price_tick\""
        ));
        let back: MarketEvent = serde_json::from_str(&a).unwrap();
        assert_eq!(back, ev);
    }

    #[test]
    fn scaled_decimal_handles_pyth_exponents() {
        assert_eq!(scaled_decimal("8846748264270335", -18), "0.008846748264270335");
        assert_eq!(scaled_decimal("9712345", -8), "0.09712345");
        assert_eq!(scaled_decimal("100000000", -8), "1");
        assert_eq!(scaled_decimal("42", 3), "42000");
        assert_eq!(scaled_decimal("0", -8), "0");
        assert_eq!(scaled_decimal("-150", -2), "-1.5");
    }

    #[test]
    fn rfc3339_parses_zulu_and_offsets() {
        assert_eq!(rfc3339_to_unix("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(rfc3339_to_unix("2026-12-24T11:29:59Z"), Some(1_798_111_799));
        assert_eq!(
            rfc3339_to_unix("2026-12-24T12:29:59+01:00"),
            Some(1_798_111_799)
        );
        assert_eq!(rfc3339_to_unix("not a date"), None);
    }
}
