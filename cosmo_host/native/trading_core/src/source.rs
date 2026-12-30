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

/// Validate a source-reported price at the adapter boundary
/// (PR #246 finding F-10): the value must be numeric, finite and
/// strictly positive, and the stored form is the canonical decimal
/// string. Before the fix DIA/CMC stored `Value::to_string()` unchecked
/// — a JSON string price was stored *with its quotes* (`"\"0.0088\""`),
/// and zero, negative and non-numeric prices passed straight through.
/// A JSON number serialises canonically via serde_json; a JSON string
/// must itself be a plain decimal literal (digits with an optional
/// fractional part and optional exponent) that parses to a finite
/// positive value — it is stored verbatim once validated, never quoted.
/// Validate a source-reported 24h volume at the adapter boundary
/// (PR #246 finding F-32): volumes bypassed the F-10 price
/// validation — DIA `VolumeYesterdayUSD`, CMC `volume_24h` and SQD
/// tx `value` were stored via `Value::to_string()` for any JSON
/// type, so a string volume was stored *with its quotes* and
/// objects/bools were stored as JSON text. A volume must be a JSON
/// number or a plain numeric string, finite and non-negative; the
/// stored form is the canonical decimal string. Any other shape is
/// an adapter error, not a silently-stored string.
fn validated_volume(v: &Value, ctx: &str) -> Result<String, String> {
    match v {
        Value::Number(n) => {
            let f = n
                .as_f64()
                .ok_or_else(|| format!("{ctx}: volume not representable as a number"))?;
            if !f.is_finite() || f < 0.0 {
                return Err(format!("{ctx}: volume {f} is not finite and non-negative"));
            }
            Ok(n.to_string())
        }
        Value::String(s) => {
            let t = s.trim();
            let f: f64 = t
                .parse()
                .map_err(|_| format!("{ctx}: volume {s:?} is not numeric"))?;
            if !f.is_finite() || f < 0.0 {
                return Err(format!("{ctx}: volume {f} is not finite and non-negative"));
            }
            Ok(t.to_string())
        }
        other => Err(format!("{ctx}: volume has unexpected JSON type {}", other)),
    }
}

/// Optional string field, strict (PR #246 finding F-34): an absent
/// field is `None`, a string field is `Some`, and a field present
/// with any other JSON type is an adapter error. The adapters
/// previously dropped wrongly-typed optional provenance silently
/// (`get_str` -> None, topics -> None), which is inconsistent with
/// the F-4/F-20 hardening applied to required fields: a source
/// that sends a number where an address belongs is malformed, and
/// the archive must not quietly record it as "no address".
fn get_opt_str_strict(obj: &Value, key: &str, ctx: &str) -> Result<Option<String>, String> {
    match obj.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.clone())),
        Some(other) => Err(format!(
            "{ctx}: field {key} has unexpected JSON type {}",
            other
        )),
    }
}

fn validated_price(v: &Value, ctx: &str) -> Result<String, String> {
    let (text, value) = match v {
        Value::Number(n) => {
            let f = n
                .as_f64()
                .ok_or_else(|| format!("{ctx}: price not representable as a number"))?;
            (n.to_string(), f)
        }
        Value::String(s) => {
            let f: f64 = s
                .trim()
                .parse()
                .map_err(|_| format!("{ctx}: price {s:?} is not numeric"))?;
            (s.trim().to_string(), f)
        }
        other => return Err(format!("{ctx}: price has unexpected JSON type {}", other)),
    };
    if !value.is_finite() || value <= 0.0 {
        return Err(format!(
            "{ctx}: price {text:?} is not a finite positive number"
        ));
    }
    Ok(text)
}

/// Identity fields are provenance, not decoration (PR #246 finding
/// F-4): a missing or empty identity value is an error naming the field,
/// never a silently-defaulted empty string that lets an unidentified
/// event pass as identified. Consistent with how `header.number` and
/// `header.timestamp` have always been handled in the SQD adapter.
fn get_required_str<'a>(v: &'a Value, key: &str, ctx: &str) -> Result<&'a str, String> {
    match get_str(v, key) {
        Some(s) if !s.is_empty() => Ok(s),
        _ => Err(format!("{ctx}: {key} missing or empty")),
    }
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
        // Position within the payload stream (PR #246 finding F-18):
        // `parentHash` is a required identity field for every block
        // except the first block of the archived range — the
        // genesis-of-range block's parent lives outside the range, so
        // its absence proves nothing either way. The adapter knows
        // each block's position in its own parse stream, so it enforces
        // the rule here: any later block with a missing, non-string or
        // empty parentHash is an error, never a silent `None` the
        // linkage gate would then skip.
        let mut blocks_seen = 0usize;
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
                .ok_or_else(|| {
                    format!("sqd batch line {}: header.timestamp missing", lineno + 1)
                })?;
            // Present-but-wrong-type is an error (PR #246 finding
            // F-20): a non-array `transactions`/`logs` field means the
            // payload is not the shape the adapter was asked to parse,
            // and silently treating it as empty would drop events and
            // record a false tx_count of 0. Absent remains the default.
            let txs: Vec<Value> = match batch.get("transactions") {
                None => Vec::new(),
                Some(Value::Array(a)) => a.clone(),
                Some(other) => {
                    return Err(format!(
                        "sqd batch line {}: transactions is not an array ({other})",
                        lineno + 1
                    ))
                }
            };
            let ctx = format!("sqd batch line {}", lineno + 1);
            let parent_hash = if blocks_seen == 0 {
                // Genesis-of-range: parentHash optional, but when
                // present it must still be a non-empty string.
                match header.get("parentHash") {
                    None => None,
                    Some(_) => Some(get_required_str(header, "parentHash", &ctx)?.to_string()),
                }
            } else {
                Some(get_required_str(header, "parentHash", &ctx)?.to_string())
            };
            blocks_seen += 1;
            events.push(MarketEvent::chain_block(
                self.name(),
                "plume-mainnet",
                "PLUME",
                ingest_ts,
                SQD_CONFIDENCE_BPS,
                BlockData {
                    number,
                    hash: get_required_str(header, "hash", &ctx)?.to_string(),
                    parent_hash,
                    tx_count: txs.len() as u64,
                },
                ts,
            ));
            for tx in &txs {
                let hash = get_required_str(tx, "hash", &ctx)?.to_string();
                events.push(MarketEvent::chain_tx(
                    self.name(),
                    "plume-mainnet",
                    "PLUME",
                    ingest_ts,
                    SQD_CONFIDENCE_BPS,
                    TxData {
                        hash,
                        block_number: number,
                        from: get_opt_str_strict(tx, "from", &ctx)?,
                        to: get_opt_str_strict(tx, "to", &ctx)?,
                        // Tx  is an EVM hex quantity
                        // ("0x0"), not a decimal volume: the
                        // strictness F-34 asks for is that a
                        // present non-string is an error, never
                        // silently dropped or JSON-stringified.
                        value: get_opt_str_strict(tx, "value", &ctx)?,
                    },
                    ts,
                ));
            }
            // F-20, as for `transactions` above: present-but-non-array
            // `logs` is an error; absent means no logs.
            let logs: Vec<Value> = match batch.get("logs") {
                None => Vec::new(),
                Some(Value::Array(a)) => a.clone(),
                Some(other) => {
                    return Err(format!(
                        "sqd batch line {}: logs is not an array ({other})",
                        lineno + 1
                    ))
                }
            };
            {
                for log in &logs {
                    // F-34: `topics` present but not an array of
                    // strings is malformed provenance, not "no
                    // topic" — error rather than dropping it.
                    let topic0 = match log.get("topics") {
                        None | Some(Value::Null) => None,
                        Some(Value::Array(topics)) => {
                            // PR #275 F-8: every element must be a
                            // string, not only topics[0] (the only
                            // one stored) — a wrongly-typed later
                            // element is malformed provenance.
                            if let Some(other) =
                                topics.iter().find(|t| !matches!(t, Value::String(_)))
                            {
                                return Err(format!(
                                    "{ctx}: log topics element has unexpected JSON type {other}"
                                ));
                            }
                            match topics.first() {
                                None => None,
                                Some(Value::String(t)) => Some(t.clone()),
                                Some(other) => {
                                    return Err(format!(
                                        "{ctx}: log topics[0] has unexpected JSON type {other}"
                                    ))
                                }
                            }
                        }
                        Some(other) => {
                            return Err(format!(
                                "{ctx}: log topics has unexpected JSON type {other}"
                            ))
                        }
                    };
                    events.push(MarketEvent::chain_log(
                        self.name(),
                        "plume-mainnet",
                        "PLUME",
                        ingest_ts,
                        SQD_CONFIDENCE_BPS,
                        LogData {
                            block_number: number,
                            tx_hash: get_required_str(log, "transactionHash", &ctx)?.to_string(),
                            log_index: get_u64(log, "logIndex")
                                .ok_or_else(|| format!("{ctx}: logIndex missing"))?,
                            address: get_required_str(log, "address", &ctx)?.to_string(),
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
            let price = validated_price(
                item.get("Price").ok_or("dia payload: Price missing")?,
                "dia payload",
            )?;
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
                    volume_24h: match item.get("VolumeYesterdayUSD") {
                        None | Some(Value::Null) => None,
                        Some(v) => Some(validated_volume(v, "dia payload")?),
                    },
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
        let v: Value = serde_json::from_str(raw).map_err(|e| {
            format!("pyth payload: not JSON ({e}) — an HTTP error body is not a payload")
        })?;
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
            // Checked conversion (PR #246 finding F-8): the old
            // `as i32` cast wrapped out-of-range exponents (4294967296
            // became 0) *before* scaled_decimal's ±100 bound ever saw
            // them, silently accepting the tick with wrong scaling.
            let expo_i64 = price
                .get("expo")
                .and_then(Value::as_i64)
                .ok_or("pyth payload: price.expo missing")?;
            let expo = i32::try_from(expo_i64)
                .map_err(|_| format!("pyth payload: price.expo {expo_i64} out of i32 range"))?;
            let publish_time = price
                .get("publish_time")
                .and_then(Value::as_i64)
                .ok_or("pyth payload: price.publish_time missing")?;
            // Confidence is derived from `conf`, so a missing, unparseable
            // or negative `conf` is a hard error (PR #246 finding F-5) —
            // consistent with how `price`, `expo` and `publish_time` are
            // treated above. Defaulting it to 0 (the old behaviour) scored
            // an unmeasured tick as a perfect 10_000 bps, the exact
            // inverse of what the provenance rules require.
            let conf_str = get_str(price, "conf").ok_or("pyth payload: price.conf missing")?;
            let conf_raw: i128 = conf_str
                .parse()
                .map_err(|_| "pyth payload: price.conf not an integer")?;
            if conf_raw < 0 {
                return Err("pyth payload: price.conf negative".to_string());
            }
            let price_raw: i128 = raw_price
                .parse()
                .map_err(|_| "pyth payload: price not an integer")?;
            // The same validated_price rule DIA/CMC enforce (PR #246
            // finding F-16): a price must be numeric, finite and
            // strictly positive. Before the fix a zero price merely
            // zeroed the confidence and a negative price rendered
            // through scaled_decimal into a pushed price_tick — a
            // non-positive price is not a price observation at all.
            if price_raw <= 0 {
                return Err(format!(
                    "pyth payload: price {raw_price:?} is not a positive number"
                ));
            }
            let confidence_bps = {
                let penalty = (conf_raw.saturating_mul(10_000) / price_raw).clamp(0, 10_000);
                (10_000 - penalty) as u32
            };
            events.push(MarketEvent::price_tick(
                self.name(),
                "pyth-network",
                instrument,
                ingest_ts,
                confidence_bps,
                PriceData {
                    price: scaled_decimal(raw_price, expo)
                        .map_err(|e| format!("pyth payload: {e}"))?,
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

/// CoinMarketCap adapter for PLUME, the reference price (W0 charter
/// §7: CMC is the reference, CoinGecko the cross-check).
///
/// Two keyless response shapes are parsed:
/// - the website data-api detail route
///   (`api.coinmarketcap.com/data-api/v3/cryptocurrency/detail?id=35364`),
///   which is what the fetchers request since the C1 probe
///   (2026-12-29): `data` is the coin object itself, with
///   `statistics {price, volume24h}` and `latestUpdateTime`;
/// - the legacy pro-api quotes shapes (`data` an array of quote
///   objects with `quote.USD {price, last_updated, volume_24h}`, or
///   the keyed object-keyed-by-id form).
///
/// Why the route changed: the C1 probe measured the keyless
/// pro-api route at 1 success in 11 attempts from the runner host
/// (HTTP 429, error 1022, `Retry-After` not predictive), while the
/// data-api detail route answered 9/9 HTTP 200 including a burst.
/// Probe record: programmes/cosmo-trading-revival-2026-12-29
/// `probes/cmc-probe.md`.
pub struct CmcAdapter;

impl SourceAdapter for CmcAdapter {
    fn name(&self) -> &'static str {
        "coinmarketcap"
    }

    fn parse(&self, raw: &str, ingest_ts: i64) -> Result<Vec<MarketEvent>, String> {
        let v: Value = serde_json::from_str(raw).map_err(|e| format!("cmc payload: {e}"))?;
        let data = v.get("data").ok_or("cmc payload: data missing")?;
        // Data-api detail form: `data` is the coin object itself and
        // carries a `statistics` object. Parse it directly; the
        // quotes forms below key quotes by currency instead.
        if let Value::Object(map) = data {
            if let Some(stats) = map.get("statistics") {
                let symbol = get_str(data, "symbol").ok_or("cmc payload: symbol missing")?;
                let price = validated_price(
                    stats
                        .get("price")
                        .ok_or("cmc payload: statistics.price missing")?,
                    "cmc payload",
                )?;
                let updated = get_str(data, "latestUpdateTime")
                    .ok_or("cmc payload: latestUpdateTime missing")?;
                let event_ts = crate::event::rfc3339_to_unix(updated).ok_or_else(|| {
                    format!("cmc payload: unparseable latestUpdateTime {updated}")
                })?;
                return Ok(vec![MarketEvent::price_tick(
                    self.name(),
                    "reference",
                    symbol,
                    ingest_ts,
                    CMC_CONFIDENCE_BPS,
                    PriceData {
                        price,
                        quote: "USD".to_string(),
                        expo: None,
                        volume_24h: match stats.get("volume24h") {
                            None | Some(Value::Null) => None,
                            Some(v) => Some(validated_volume(v, "cmc payload")?),
                        },
                    },
                    event_ts,
                )]);
            }
        }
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
            let price = validated_price(
                usd.get("price")
                    .ok_or("cmc payload: quote.USD.price missing")?,
                "cmc payload",
            )?;
            let updated =
                get_str(usd, "last_updated").ok_or("cmc payload: last_updated missing")?;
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
                    volume_24h: match usd.get("volume_24h") {
                        None | Some(Value::Null) => None,
                        Some(v) => Some(validated_volume(v, "cmc payload")?),
                    },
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
    fn w7_sqd_wrongly_typed_provenance_is_an_error() {
        // PR #246 F-34: a present-but-wrongly-typed optional
        // provenance field (tx `from` as a number, topics[0] as a
        // number) is malformed — the adapter errors instead of
        // silently recording None.
        let bad_from = r#"{"header":{"number":1,"timestamp":1700000000,"hash":"0xa","parentHash":"0xb"},"transactions":[{"hash":"0xt","from":123,"to":"0xu","value":"0x0"}],"logs":[]}"#;
        assert!(SqdPortalAdapter.parse(bad_from, INGEST).is_err());
        let bad_topic = r#"{"header":{"number":1,"timestamp":1700000000,"hash":"0xa","parentHash":"0xb"},"transactions":[],"logs":[{"address":"0x1","topics":[42],"logIndex":0,"transactionHash":"0xt"}]}"#;
        assert!(SqdPortalAdapter.parse(bad_topic, INGEST).is_err());
    }

    #[test]
    fn w7_volume_fields_are_validated() {
        // PR #246 F-32: volumes bypassed the F-10 price
        // validation and were stored via Value::to_string() for
        // any JSON type. A numeric volume stores canonically, a
        // numeric string stores bare, a non-numeric shape errors.
        let ok = r#"{"Symbol":"PLUME","Price":0.0088,"Time":"2026-12-24T11:29:59Z","Blockchain":"Ethereum","VolumeYesterdayUSD":12345.5}"#;
        let evs = DiaAdapter.parse(ok, INGEST).unwrap();
        assert_eq!(
            evs[0].price.as_ref().unwrap().volume_24h.as_deref(),
            Some("12345.5")
        );
        let quoted = r#"{"Symbol":"PLUME","Price":0.0088,"Time":"2026-12-24T11:29:59Z","Blockchain":"Ethereum","VolumeYesterdayUSD":"678.25"}"#;
        let evs = DiaAdapter.parse(quoted, INGEST).unwrap();
        assert_eq!(
            evs[0].price.as_ref().unwrap().volume_24h.as_deref(),
            Some("678.25")
        );
        let bad = r#"{"Symbol":"PLUME","Price":0.0088,"Time":"2026-12-24T11:29:59Z","Blockchain":"Ethereum","VolumeYesterdayUSD":{"usd":1}}"#;
        assert!(DiaAdapter.parse(bad, INGEST).is_err());
        let negative = r#"{"Symbol":"PLUME","Price":0.0088,"Time":"2026-12-24T11:29:59Z","Blockchain":"Ethereum","VolumeYesterdayUSD":-5}"#;
        assert!(DiaAdapter.parse(negative, INGEST).is_err());
    }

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

    /// Regression (F-4): SQD identity fields — block hash, tx hash, log
    /// transactionHash/address/logIndex — must error when missing or
    /// empty, exactly like header.number/timestamp. Before the fix they
    /// defaulted to empty strings / 0 and the events passed as if
    /// identified.
    #[test]
    fn f4_sqd_missing_identity_fields_error() {
        let header = r#"{"number":7,"hash":"0xabc","timestamp":1798111000}"#;
        let cases: Vec<String> = vec![
            // header.hash missing
            r#"{"header":{"number":7,"timestamp":1798111000},"transactions":[]}"#.into(),
            // header.hash empty
            r#"{"header":{"number":7,"hash":"","timestamp":1798111000},"transactions":[]}"#.into(),
            // tx hash missing
            format!(r#"{{"header":{header},"transactions":[{{"from":"0x1"}}]}}"#),
            // log transactionHash missing
            format!(
                r#"{{"header":{header},"transactions":[],"logs":[{{"address":"0x1","logIndex":0}}]}}"#
            ),
            // log address missing
            format!(
                r#"{{"header":{header},"transactions":[],"logs":[{{"transactionHash":"0x1","logIndex":0}}]}}"#
            ),
            // log logIndex missing
            format!(
                r#"{{"header":{header},"transactions":[],"logs":[{{"transactionHash":"0x1","address":"0x1"}}]}}"#
            ),
        ];
        for raw in &cases {
            let err = SqdPortalAdapter.parse(raw, INGEST).unwrap_err();
            assert!(
                err.contains("missing") || err.contains("empty"),
                "case {raw} gave: {err}"
            );
        }
        // The well-formed form still parses.
        let ok = format!(
            r#"{{"header":{header},"transactions":[{{"hash":"0xtx"}}],"logs":[{{"transactionHash":"0xtx","address":"0x1","logIndex":0}}]}}"#
        );
        assert_eq!(SqdPortalAdapter.parse(&ok, INGEST).unwrap().len(), 3);
    }

    fn pyth_payload(conf_json: &str) -> String {
        // BTC feed id from PYTH_FEEDS; `conf_json` is the raw JSON for
        // the conf field, or empty to omit the field entirely.
        let conf_field = if conf_json.is_empty() {
            String::new()
        } else {
            format!(r#","conf":{conf_json}"#)
        };
        format!(
            r#"{{"parsed":[{{"id":"e62df6c8b4a85fe1a67db44dc12de5db330f7ac66b72dc658afedf0f4a415b43","price":{{"price":"9712345000000","expo":-8,"publish_time":1798111799{conf_field}}}}}]}}"#
        )
    }

    /// Regression (F-5): a missing, unparseable or negative Pyth `conf`
    /// must error. Before the fix all three yielded conf_raw = 0 and
    /// therefore a perfect 10_000 bps confidence score.
    #[test]
    fn f5_pyth_missing_or_invalid_conf_errors() {
        for (label, payload) in [
            ("missing", pyth_payload("")),
            ("unparseable", pyth_payload(r#""abc""#)),
            ("negative", pyth_payload(r#""-5""#)),
        ] {
            let err = PythHermesAdapter.parse(&payload, INGEST).unwrap_err();
            assert!(err.contains("conf"), "{label} conf gave: {err}");
        }
        // A genuine zero-width interval is the only perfect score, and a
        // real interval still lowers confidence as before.
        let perfect = PythHermesAdapter
            .parse(&pyth_payload(r#""0""#), INGEST)
            .unwrap();
        assert_eq!(perfect[0].confidence_bps, 10_000);
        let wide = PythHermesAdapter
            .parse(&pyth_payload(r#""450000000000""#), INGEST)
            .unwrap();
        assert!(wide[0].confidence_bps < 10_000);
    }

    fn pyth_payload_with_expo(expo_json: &str) -> String {
        format!(
            r#"{{"parsed":[{{"id":"e62df6c8b4a85fe1a67db44dc12de5db330f7ac66b72dc658afedf0f4a415b43","price":{{"price":"9712345000000","conf":"100","expo":{expo_json},"publish_time":1798111799}}}}]}}"#
        )
    }

    /// Regression (F-8): a Pyth expo outside i32 range must error, not
    /// wrap through `as i32` into the ±100 bound as a small exponent.
    /// Before the fix expo 4294967296 wrapped to 0 and the tick was
    /// accepted with catastrophically wrong scaling.
    #[test]
    fn f8_pyth_expo_out_of_i32_range_errors() {
        for expo in ["4294967296", "-4294967296", "1099511627776"] {
            let err = PythHermesAdapter
                .parse(&pyth_payload_with_expo(expo), INGEST)
                .unwrap_err();
            assert!(err.contains("expo"), "expo {expo} gave: {err}");
        }
        // An in-i32-range but absurd exponent still hits the ±100 bound.
        let err = PythHermesAdapter
            .parse(&pyth_payload_with_expo("100000"), INGEST)
            .unwrap_err();
        assert!(err.contains("exponent"), "gave: {err}");
        // A sane exponent still parses.
        assert_eq!(
            PythHermesAdapter
                .parse(&pyth_payload_with_expo("-8"), INGEST)
                .unwrap()
                .len(),
            1
        );
    }

    fn dia_payload(price_json: &str) -> String {
        format!(
            r#"{{"Symbol":"PLUME","Price":{price_json},"Time":"2026-12-24T11:29:59Z","Blockchain":"Ethereum"}}"#
        )
    }

    fn cmc_payload(price_json: &str) -> String {
        format!(
            r#"{{"data":[{{"symbol":"PLUME","quote":[{{"symbol":"USD","price":{price_json},"last_updated":"2026-12-24T11:29:59Z"}}]}}]}}"#
        )
    }

    /// Regression (F-10): DIA/CMC prices are validated at the adapter
    /// boundary — numeric, finite, > 0 — and stored as the canonical
    /// decimal string. Before the fix a string price was stored with
    /// its JSON quotes and zero/negative/non-numeric prices passed.
    #[test]
    fn f10_dia_cmc_prices_validated_and_canonical() {
        // A string price is stored bare (no JSON quotes).
        let evs = DiaAdapter
            .parse(&dia_payload(r#""0.0088""#), INGEST)
            .unwrap();
        assert_eq!(evs[0].price.as_ref().unwrap().price, "0.0088");
        let evs = CmcAdapter
            .parse(&cmc_payload(r#""0.0088""#), INGEST)
            .unwrap();
        assert_eq!(evs[0].price.as_ref().unwrap().price, "0.0088");
        // A numeric price stores its canonical decimal form.
        let evs = DiaAdapter.parse(&dia_payload("0.0088"), INGEST).unwrap();
        assert_eq!(evs[0].price.as_ref().unwrap().price, "0.0088");

        for bad in [
            "0", "-1", "-0.5", "\"0\"", "\"-2.5\"", "\"abc\"", "\"\"", "null", "true",
        ] {
            let err = DiaAdapter.parse(&dia_payload(bad), INGEST).unwrap_err();
            assert!(err.contains("price"), "dia price {bad} gave: {err}");
            let err = CmcAdapter.parse(&cmc_payload(bad), INGEST).unwrap_err();
            assert!(err.contains("price"), "cmc price {bad} gave: {err}");
        }
    }

    #[test]
    fn pyth_rejects_error_body() {
        // The body Hermes returned keyless on 2026-12-24 (HTTP 401).
        let err = PythHermesAdapter.parse("unauthorized", INGEST).unwrap_err();
        assert!(err.contains("not JSON"), "got: {err}");
    }

    fn pyth_payload_with_price(price_json: &str) -> String {
        format!(
            r#"{{"parsed":[{{"id":"e62df6c8b4a85fe1a67db44dc12de5db330f7ac66b72dc658afedf0f4a415b43","price":{{"price":{price_json},"conf":"100","expo":-8,"publish_time":1798111799}}}}]}}"#
        )
    }

    /// Regression (F-16): Pyth prices obey the same validated_price
    /// rule as DIA/CMC — zero and negative prices are errors, not a
    /// zero-confidence tick or a negative rendered price.
    #[test]
    fn f16_pyth_non_positive_price_errors() {
        for bad in [
            r#""0""#,
            r#""-1""#,
            r#""-8846748264270335""#,
            r#""abc""#,
            "0",
            "-5",
        ] {
            let err = PythHermesAdapter
                .parse(&pyth_payload_with_price(bad), INGEST)
                .unwrap_err();
            assert!(err.contains("price"), "pyth price {bad} gave: {err}");
        }
        // A positive price still parses with derived confidence.
        let evs = PythHermesAdapter
            .parse(&pyth_payload_with_price(r#""9712345000000""#), INGEST)
            .unwrap();
        assert_eq!(evs.len(), 1);
        assert!(evs[0].price_f64().unwrap() > 0.0);
        assert!(evs[0].confidence_bps > 0);
    }

    fn sqd_block_line(number: u64, parent: Option<&str>) -> String {
        let parent_field = match parent {
            Some(p) => format!(r#","parentHash":"{p}""#),
            None => String::new(),
        };
        format!(
            r#"{{"header":{{"number":{number},"hash":"0xh{number}","timestamp":1798111000{parent_field}}},"transactions":[]}}"#
        )
    }

    /// Regression (F-18): `parentHash` is required for every SQD block
    /// except the first block of the archived range. Before the fix a
    /// missing/non-string parentHash became `None` and the linkage
    /// gate skipped the pair, so omitting it defeated linkage.
    #[test]
    fn f18_sqd_parent_hash_required_after_first_block() {
        // First block may omit parentHash (genesis-of-range).
        let raw = format!(
            "{}\n{}",
            sqd_block_line(7, None),
            sqd_block_line(8, Some("0xh7"))
        );
        let evs = SqdPortalAdapter.parse(&raw, INGEST).unwrap();
        assert_eq!(evs[0].block.as_ref().unwrap().parent_hash, None);
        assert_eq!(
            evs[1].block.as_ref().unwrap().parent_hash.as_deref(),
            Some("0xh7")
        );

        // Second block missing parentHash: error.
        let raw = format!(
            "{}\n{}",
            sqd_block_line(7, Some("0xh6")),
            sqd_block_line(8, None)
        );
        let err = SqdPortalAdapter.parse(&raw, INGEST).unwrap_err();
        assert!(err.contains("parentHash"), "gave: {err}");

        // Second block with a non-string parentHash: error.
        let raw = format!(
            "{}\n{}",
            sqd_block_line(7, Some("0xh6")),
            r#"{"header":{"number":8,"hash":"0xh8","timestamp":1798111001,"parentHash":42},"transactions":[]}"#
        );
        let err = SqdPortalAdapter.parse(&raw, INGEST).unwrap_err();
        assert!(err.contains("parentHash"), "gave: {err}");

        // First block with a non-string parentHash: also an error —
        // optional means omittable, not untyped.
        let raw = r#"{"header":{"number":7,"hash":"0xh7","timestamp":1798111000,"parentHash":42},"transactions":[]}"#;
        let err = SqdPortalAdapter.parse(raw, INGEST).unwrap_err();
        assert!(err.contains("parentHash"), "gave: {err}");
    }

    /// Regression (F-20): present-but-non-array `transactions`/`logs`
    /// is an error; absent fields still default to empty. Before the
    /// fix a wrong-typed field silently dropped events and recorded
    /// tx_count 0.
    #[test]
    fn f20_sqd_non_array_transactions_or_logs_error() {
        let header = r#"{"number":7,"hash":"0xabc","parentHash":"0xdef","timestamp":1798111000}"#;
        for raw in [
            format!(r#"{{"header":{header},"transactions":{{"hash":"0x1"}}}}"#),
            format!(r#"{{"header":{header},"transactions":"none"}}"#),
            format!(r#"{{"header":{header},"transactions":[],"logs":42}}"#),
            format!(r#"{{"header":{header},"transactions":[],"logs":"none"}}"#),
        ] {
            let err = SqdPortalAdapter.parse(&raw, INGEST).unwrap_err();
            assert!(err.contains("not an array"), "case {raw} gave: {err}");
        }
        // Absent transactions/logs parse as an empty block.
        let raw = format!(r#"{{"header":{header}}}"#);
        let evs = SqdPortalAdapter.parse(&raw, INGEST).unwrap();
        assert_eq!(evs.len(), 1);
        assert_eq!(evs[0].block.as_ref().unwrap().tx_count, 0);
    }

    #[test]
    fn cmc_data_api_fixture_parses_plume_reference_tick() {
        // The live route since the C1 probe: website data-api detail
        // shape, captured from the real route on 2026-12-29.
        let raw = include_str!("../fixtures/cmc_plume_data_api.json");
        let events = CmcAdapter.parse(raw, INGEST).unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].instrument, "PLUME");
        assert_eq!(events[0].source, "coinmarketcap");
        assert_eq!(events[0].price_f64().unwrap(), 0.007727281056661557);
        // latestUpdateTime 2026-12-29T20:52:33.052Z
        assert_eq!(events[0].event_ts, 1_798_577_553);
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
