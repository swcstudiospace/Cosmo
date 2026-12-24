//! Source adapters behind one trait.
//!
//! Each adapter parses a **recorded payload** (the exact bytes a source
//! returned) into normalised [`MarketEvent`]s. Adapters do no IO: live
//! fetching happens once, in the `build_sample` binary, and the payloads it
//! records become fixtures/envelopes that adapters replay deterministically.
//! Tests therefore run keyless on committed fixtures.
//!
//! Sources (all on the W0 egress allowlist, data-read only):
//! - SQD Portal — Plume archive (public endpoint, keyless).
//! - DIA — PLUME price (free endpoint).
//! - Pyth Hermes — BTC/ETH/SOL (and PLUME) price feeds (free).
//! - CoinMarketCap — PLUME reference price via the keyless public route.

use serde_json::Value;

use crate::event::{scaled_decimal, BlockData, LogData, MarketEvent, PriceData, TxData};

/// One market-data source. `parse` turns a recorded raw payload into
/// normalised events; `ingest_ts` is stamped onto every event so a replay
/// of the same envelope reproduces the same events.
pub trait SourceAdapter {
    /// Stable source name, written into every event's `source` field.
    fn name(&self) -> &'static str;
    /// Parse a recorded payload. Errors are plain strings naming the
    /// problem; a source returning an error body (e.g. an HTTP error page
    /// saved verbatim) is an error here, never a silent empty stream.
    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String>;
}

fn get_str<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v.get(key).and_then(Value::as_str)
}

fn get_u64(v: &Value, key: &str) -> Option<u64> {
    v.get(key).and_then(Value::as_u64)
}

/// Confidence assigned to archive chain data: SQD serves finalised archive
/// blocks, so chain events are treated as certain.
pub const SQD_CONFIDENCE_BPS: u32 = 10_000;
/// DIA aggregates exchange scrapers; W1 treats a DIA quotation as a
/// high-but-not-certain observation.
pub const DIA_CONFIDENCE_BPS: u32 = 8_000;
/// CoinMarketCap reference price default confidence (aggregated quote).
pub const CMC_CONFIDENCE_BPS: u32 = 8_000;

// ---------------------------------------------------------------- SQD Portal

/// SQD Portal adapter for the Plume archive dataset
/// (`portal.sqd.dev/datasets/plume-mainnet`). The stream returns JSONL
/// batches: `{"header": {...}, "transactions": [...], "logs": [...]}`.
pub struct SqdPortalAdapter;

impl SourceAdapter for SqdPortalAdapter {
    fn name(&self) -> &'static str {
        "sqd_portal"
    }

    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String> {
        let mut events = Vec::new();
        for (lineno, line) in raw.lines().enumerate() {
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            let batch: Value = serde_json::from_str(line)
                .map_err(|e| format!("sqd batch line {}: {e}", lineno + 1))?;
            if let Some(err) = batch.get("error") {
                return Err(format!("sqd stream error body: {err}"));
            }
            let header = batch
                .get("header")
                .ok_or_else(|| format!("sqd batch line {}: missing header", lineno + 1))?;
            let number = get_u64(header, "number")
                .ok_or_else(|| format!("sqd batch line {}: header.number missing", lineno + 1))?;
            let ts = header
                .get("timestamp")
                .and_then(Value::as_i64)
                .ok_or_else(|| format!("sqd batch line {}: header.timestamp missing", lineno + 1))?;
            let txs = batch
                .get("transactions")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            events.push(MarketEvent::chain_block(
                self.name(),
                "plume-mainnet",
                "PLUME",
                ingest_ts,
                SQD_CONFIDENCE_BPS,
                BlockData {
                    number,
                    hash: get_str(header, "hash").unwrap_or_default().to_string(),
                    parent_hash: get_str(header, "parentHash").map(str::to_string),
                    tx_count: txs.len() as u64,
                },
                ts,
            ));
            for tx in &txs {
                let hash = get_str(tx, "hash").unwrap_or_default().to_string();
                events.push(MarketEvent::chain_tx(
                    self.name(),
                    "plume-mainnet",
                    "PLUME",
                    ingest_ts,
                    SQD_CONFIDENCE_BPS,
                    TxData {
                        hash,
                        block_number: number,
                        from: get_str(tx, "from").map(str::to_string),
                        to: get_str(tx, "to").map(str::to_string),
                        value: tx.get("value").map(|v| match v {
                            Value::String(s) => s.clone(),
                            other => other.to_string(),
                        }),
                    },
                    ts,
                ));
            }
            if let Some(logs) = batch.get("logs").and_then(Value::as_array) {
                for log in logs {
                    let topic0 = log
                        .get("topics")
                        .and_then(Value::as_array)
                        .and_then(|t| t.first())
                        .and_then(Value::as_str)
                        .map(str::to_string);
                    events.push(MarketEvent::chain_log(
                        self.name(),
                        "plume-mainnet",
                        "PLUME",
                        ingest_ts,
                        SQD_CONFIDENCE_BPS,
                        LogData {
                            block_number: number,
                            tx_hash: get_str(log, "transactionHash")
                                .unwrap_or_default()
                                .to_string(),
                            log_index: get_u64(log, "logIndex").unwrap_or(0),
                            address: get_str(log, "address").unwrap_or_default().to_string(),
                            topic0,
                        },
                        ts,
                    ));
                }
            }
        }
        Ok(events)
    }
}

// ----------------------------------------------------------------------- DIA

/// DIA adapter (`api.diadata.org/v1/quotation/<SYMBOL>`). The response is a
/// single quotation object with `Symbol`, `Price`, `Time` (RFC 3339),
/// `Blockchain` and `VolumeYesterdayUSD`.
pub struct DiaAdapter;

impl SourceAdapter for DiaAdapter {
    fn name(&self) -> &'static str {
        "dia"
    }

    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String> {
        let v: Value = serde_json::from_str(raw).map_err(|e| format!("dia payload: {e}"))?;
        let items: Vec<&Value> = match &v {
            Value::Array(a) => a.iter().collect(),
            Value::Object(_) => vec![&v],
            _ => return Err("dia payload: expected object or array".to_string()),
        };
        let mut events = Vec::new();
        for item in items {
            if item.get("errorcode").is_some() {
                return Err(format!("dia error body: {item}"));
            }
            let symbol = get_str(item, "Symbol").ok_or("dia payload: Symbol missing")?;
            let price = item
                .get("Price")
                .ok_or("dia payload: Price missing")?
                .to_string();
            let time = get_str(item, "Time").ok_or("dia payload: Time missing")?;
            let event_ts = crate::event::rfc3339_to_unix(time)
                .ok_or_else(|| format!("dia payload: unparseable Time {time}"))?;
            let chain = get_str(item, "Blockchain")
                .map(|b| b.to_lowercase())
                .unwrap_or_else(|| "multi".to_string());
            events.push(MarketEvent::price_tick(
                self.name(),
                &chain,
                symbol,
                ingest_ts,
                DIA_CONFIDENCE_BPS,
                PriceData {
                    price,
                    quote: "USD".to_string(),
                    expo: None,
                    volume_24h: item.get("VolumeYesterdayUSD").map(|x| x.to_string()),
                },
                event_ts,
            ));
        }
        Ok(events)
    }
}

// ---------------------------------------------------------------- Pyth Hermes

/// Pyth feed id (hex, no `0x`) → instrument. Feed ids are Pyth's stable
/// published identifiers (Hermes `v2/price_feeds` catalogue, 2026-12-24).
pub const PYTH_FEEDS: [(&str, &str); 4] = [
    (
        "e62df6c8b4a85fe1a67db44dc12de5db330f7ac66b72dc658afedf0f4a415b43",
        "BTC",
    ),
    (
        "ff61491a931112ddf1bd8147cd1b641375f79f5825126d665480874634fd0ace",
        "ETH",
    ),
    (
        "ef0d8b6fda2ceba41da15d4095d1da392a0d2f8ed0c6c7bc0f4cfac8c280b56d",
        "SOL",
    ),
    (
        "ded84d57dbf810bf86b97936f12e1f01b8d6d01c251a4d6eac592147988d475c",
        "PLUME",
    ),
];

/// Pyth Hermes adapter (`hermes.pyth.network/v2/updates/price/latest`).
/// Parses the `parsed[]` array: each entry carries `id` and
/// `price {price, conf, expo, publish_time}` with integer-scaled values.
/// Confidence is derived per feed: `10_000 - conf/price` in bps, floored
/// at 0 — a wide Pyth confidence interval honestly lowers the score.
pub struct PythHermesAdapter;

impl SourceAdapter for PythHermesAdapter {
    fn name(&self) -> &'static str {
        "pyth_hermes"
    }

    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String> {
        let v: Value = serde_json::from_str(raw)
            .map_err(|e| format!("pyth payload: not JSON ({e}) — an HTTP error body is not a payload"))?;
        let parsed = v
            .get("parsed")
            .and_then(Value::as_array)
            .ok_or("pyth payload: parsed[] missing")?;
        let mut events = Vec::new();
        for entry in parsed {
            let id = get_str(entry, "id").ok_or("pyth payload: entry id missing")?;
            let id = id.strip_prefix("0x").unwrap_or(id);
            let instrument = PYTH_FEEDS
                .iter()
                .find(|(fid, _)| *fid == id)
                .map(|(_, sym)| *sym)
                .ok_or_else(|| format!("pyth payload: unknown feed id {id}"))?;
            let price = entry.get("price").ok_or("pyth payload: price missing")?;
            let raw_price = get_str(price, "price").ok_or("pyth payload: price.price missing")?;
            let expo = price
                .get("expo")
                .and_then(Value::as_i64)
                .ok_or("pyth payload: price.expo missing")? as i32;
            let publish_time = price
                .get("publish_time")
                .and_then(Value::as_i64)
                .ok_or("pyth payload: price.publish_time missing")?;
            let conf_raw: i128 = get_str(price, "conf")
                .and_then(|c| c.parse().ok())
                .unwrap_or(0);
            let price_raw: i128 = raw_price.parse().map_err(|_| "pyth payload: price not an integer")?;
            let confidence_bps = if price_raw > 0 {
                let penalty = (conf_raw.saturating_mul(10_000) / price_raw).clamp(0, 10_000);
                (10_000 - penalty) as u32
            } else {
                0
            };
            events.push(MarketEvent::price_tick(
                self.name(),
                "pyth-network",
                instrument,
                ingest_ts,
                confidence_bps,
                PriceData {
                    price: scaled_decimal(raw_price, expo),
                    quote: "USD".to_string(),
                    expo: Some(expo),
                    volume_24h: None,
                },
                publish_time,
            ));
        }
        Ok(events)
    }
}

// ---------------------------------------------------------- CoinMarketCap

/// CoinMarketCap PLUME id (UCID), from CMC's own listing.
pub const CMC_PLUME_ID: u64 = 35364;

/// CoinMarketCap adapter for the keyless public route
/// (`pro-api.coinmarketcap.com/public-api/v3/cryptocurrency/quotes/latest`),
/// the reference price for PLUME (W0 charter §7: CMC is the reference,
/// CoinGecko the cross-check). Response `data` is an array of quote
/// objects with `quote.USD {price, last_updated, volume_24h}`.
pub struct CmcAdapter;

impl SourceAdapter for CmcAdapter {
    fn name(&self) -> &'static str {
        "coinmarketcap"
    }

    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String> {
        let v: Value = serde_json::from_str(raw).map_err(|e| format!("cmc payload: {e}"))?;
        let data = v.get("data").ok_or("cmc payload: data missing")?;
        let items: Vec<&Value> = match data {
            Value::Array(a) => a.iter().collect(),
            // The pro API keyed form returns an object keyed by id.
            Value::Object(map) => map.values().collect(),
            _ => return Err("cmc payload: data is neither array nor object".to_string()),
        };
        let mut events = Vec::new();
        for item in items {
            let symbol = get_str(item, "symbol").ok_or("cmc payload: symbol missing")?;
            // The keyless public route returns `quote` as an array of
            // per-currency objects; the pro form keys them by currency.
            let quote = item.get("quote").ok_or("cmc payload: quote missing")?;
            let usd_owned;
            let usd = match quote {
                Value::Array(a) => {
                    usd_owned = a
                        .iter()
                        .find(|q| get_str(q, "symbol") == Some("USD"))
                        .cloned()
                        .ok_or("cmc payload: quote[] has no USD entry")?;
                    &usd_owned
                }
                Value::Object(_) => quote.get("USD").ok_or("cmc payload: quote.USD missing")?,
                _ => return Err("cmc payload: quote has unexpected shape".to_string()),
            };
            let price = usd
                .get("price")
                .ok_or("cmc payload: quote.USD.price missing")?
                .to_string();
            let updated = get_str(usd, "last_updated").ok_or("cmc payload: last_updated missing")?;
            let event_ts = crate::event::rfc3339_to_unix(updated)
                .ok_or_else(|| format!("cmc payload: unparseable last_updated {updated}"))?;
            events.push(MarketEvent::price_tick(
                self.name(),
                "reference",
                symbol,
                ingest_ts,
                CMC_CONFIDENCE_BPS,
                PriceData {
                    price,
                    quote: "USD".to_string(),
                    expo: None,
                    volume_24h: usd.get("volume_24h").map(|x| x.to_string()),
                },
                event_ts,
            ));
        }
        Ok(events)
    }
}

/// All four adapters, in sample-build order.
pub fn all_adapters() -> Vec<Box<dyn SourceAdapter>> {
    vec![
        Box::new(SqdPortalAdapter),
        Box::new(DiaAdapter),
        Box::new(PythHermesAdapter),
        Box::new(CmcAdapter),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    const INGEST: i64 = 1_798_111_800;

    #[test]
    fn sqd_fixture_parses_blocks_and_txs() {
        let raw = include_str!("../fixtures/sqd_batch.jsonl");
        let events = SqdPortalAdapter.parse(raw, INGEST).unwrap();
        let blocks: Vec<_> = events
            .iter()
            .filter(|e| e.kind == crate::event::EventKind::ChainBlock)
            .collect();
        assert!(!blocks.is_empty(), "fixture must contain blocks");
        assert_eq!(blocks[0].source, "sqd_portal");
        assert_eq!(blocks[0].chain, "plume-mainnet");
        assert_eq!(blocks[0].confidence_bps, 10_000);
        assert_eq!(blocks[0].ingest_ts, INGEST);
        // Block numbers strictly increasing in a well-formed batch stream.
        let nums: Vec<u64> = blocks.iter().map(|b| b.block_number().unwrap()).collect();
        assert!(nums.windows(2).all(|w| w[1] == w[0] + 1));
    }

    #[test]
    fn dia_fixture_parses_plume_tick() {
        let raw = include_str!("../fixtures/dia_plume.json");
        let events = DiaAdapter.parse(raw, INGEST).unwrap();
        assert_eq!(events.len(), 1);
        let ev = &events[0];
        assert_eq!(ev.instrument, "PLUME");
        assert_eq!(ev.source, "dia");
        assert!(ev.price_f64().unwrap() > 0.0);
        assert_eq!(ev.event_ts, 1_798_111_799);
    }

    #[test]
    fn pyth_fixture_parses_all_feeds_incl_plume() {
        let raw = include_str!("../fixtures/pyth_latest.json");
        let events = PythHermesAdapter.parse(raw, INGEST).unwrap();
        let instruments: Vec<&str> = events.iter().map(|e| e.instrument.as_str()).collect();
        assert_eq!(instruments, ["BTC", "ETH", "SOL", "PLUME"]);
        for ev in &events {
            assert!(ev.price_f64().unwrap() > 0.0);
            assert!(ev.confidence_bps > 0 && ev.confidence_bps <= 10_000);
        }
        let plume = events.iter().find(|e| e.instrument == "PLUME").unwrap();
        assert_eq!(plume.price.as_ref().unwrap().price, "0.00884675");
    }

    #[test]
    fn pyth_rejects_error_body() {
        // The body Hermes returned keyless on 2026-12-24 (HTTP 401).
        let err = PythHermesAdapter.parse("unauthorized", INGEST).unwrap_err();
        assert!(err.contains("not JSON"), "got: {err}");
    }

    #[test]
    fn cmc_fixture_parses_plume_reference_tick() {
        let raw = include_str!("../fixtures/cmc_plume.json");
        let events = CmcAdapter.parse(raw, INGEST).unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].instrument, "PLUME");
        assert_eq!(events[0].source, "coinmarketcap");
        assert!(events[0].price_f64().unwrap() > 0.0);
    }
}
