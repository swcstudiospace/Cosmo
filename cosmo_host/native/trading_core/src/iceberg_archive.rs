//! Iceberg replay read path (Iceberg Archive Tier W2).
//!
//! Loads a dataset **by Iceberg snapshot ID** from the archive tier's
//! `archive.trading_events` table — served by the REST catalog of record
//! (see the programme's `receipts/w2/w2-design.md`) — and reconstructs
//! the exact [`MarketEvent`]s the table was seeded from, so the result
//! feeds the existing replay API ([`crate::archive`]) unchanged:
//! canonical ordering + [`crate::archive::archive_bytes`] over the
//! reconstructed events reproduces the original archive bytes (and
//! therefore its manifest SHA-256) when the snapshot is the seeded one.
//!
//! The table's schema is the W1 spike schema: envelope fields flattened
//! (`schema_version`, `event_id`, `kind`, `source`, `instrument`,
//! `chain`, `event_ts`, `ingest_ts` as microsecond timestamps,
//! `confidence_bps`) plus the per-kind payload as a canonical-JSON
//! string in `payload_json`. Reconstruction parses `payload_json` into
//! the typed payload structs ([`BlockData`], [`TxData`], [`LogData`],
//! [`PriceData`]) — consumers never see raw JSON. `payload_json` is
//! kept by design (decision recorded in the W2 design receipt).
//!
//! This module is behind the non-default `iceberg-replay` Cargo feature
//! so the crate's default build (and the host NIF build) carries none
//! of the Iceberg/Arrow/Tokio dependency weight. Credentials arrive via
//! [`IcebergReplayConfig::from_env`]; nothing is hardcoded and this
//! module performs network IO only against the catalog/S3 endpoints it
//! is configured with (loopback + tailnet in the estate deployment).
//!
//! Paper only, like the rest of the crate: this is a read path over
//! recorded market data. No keys, no writes.

use std::collections::HashMap;
use std::fmt;
use std::future::Future;
use std::sync::Arc;
use std::time::Duration;

use arrow_array::{Array, Int32Array, RecordBatch, StringArray, TimestampMicrosecondArray};
use futures::TryStreamExt;
use iceberg::{Catalog, CatalogBuilder, TableIdent};
use iceberg_catalog_rest::RestCatalogBuilder;
use iceberg_storage_opendal::OpenDalResolvingStorageFactory;

use crate::archive::{archive_bytes, canonical_order};
use crate::event::{BlockData, EventKind, LogData, MarketEvent, PriceData, TxData};

/// Namespace + table the archive tier serves trading events from.
pub const TRADING_EVENTS_NAMESPACE: &str = "archive";
/// Table name within [`TRADING_EVENTS_NAMESPACE`].
pub const TRADING_EVENTS_TABLE: &str = "trading_events";

/// Connection settings for the Iceberg replay read path.
///
/// Built from the environment by [`Self::from_env`]:
/// - `ICEBERG_REST_URI` — REST catalog base URI (default
///   `http://127.0.0.1:18184`, the spike fixture's loopback binding).
/// - `ICEBERG_WAREHOUSE` — warehouse location (default
///   `s3://warehouse/`).
/// - `ICEBERG_S3_ENDPOINT` — S3 endpoint for the warehouse (default
///   `http://127.0.0.1:19000`).
/// - `ICEBERG_S3_ACCESS_KEY_ID` / `ICEBERG_S3_SECRET_ACCESS_KEY` —
///   required; read from the caller's environment, never defaulted.
/// - `ICEBERG_S3_REGION` — default `us-east-1`.
#[derive(Clone)]
pub struct IcebergReplayConfig {
    pub rest_uri: String,
    pub warehouse: String,
    pub s3_endpoint: String,
    pub s3_access_key_id: String,
    pub s3_secret_access_key: String,
    pub s3_region: String,
    /// Hard cap on events accumulated by one replay (PR #248 finding
    /// F-1): a hostile or broken warehouse must not be able to grow the
    /// in-memory event set without bound. Default 1,000,000 — two
    /// orders of magnitude above the seeded sample; override with
    /// `ICEBERG_REPLAY_MAX_EVENTS`.
    pub max_events: usize,
    /// Total wall-clock deadline for one snapshot load, in seconds
    /// (PR #248 finding F-1): a single deadline for the whole scan,
    /// not a per-batch idle timeout, so drip-fed batches cannot keep
    /// a replay alive forever. Default 300; override with
    /// `ICEBERG_REPLAY_DEADLINE_SECS`.
    pub deadline_secs: u64,
}

/// Manual Debug: credentials are redacted so `{:?}` logging can never
/// leak the S3 secret (or access key id) to logs/stderr.
impl fmt::Debug for IcebergReplayConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("IcebergReplayConfig")
            .field("rest_uri", &self.rest_uri)
            .field("warehouse", &self.warehouse)
            .field("s3_endpoint", &self.s3_endpoint)
            .field("s3_access_key_id", &"<redacted>")
            .field("s3_secret_access_key", &"<redacted>")
            .field("s3_region", &self.s3_region)
            .field("max_events", &self.max_events)
            .field("deadline_secs", &self.deadline_secs)
            .finish()
    }
}

/// Scrub any occurrence of the configured credentials from an error
/// string (e.g. a catalog error echoing its properties), so error
/// paths cannot leak secrets either.
fn redact_secrets(config: &IcebergReplayConfig, msg: String) -> String {
    let mut out = msg;
    for secret in [&config.s3_secret_access_key, &config.s3_access_key_id] {
        if !secret.is_empty() {
            out = out.replace(secret.as_str(), "<redacted>");
        }
    }
    out
}

/// Default bound for one catalog/scan operation; overridable via
/// `ICEBERG_REPLAY_TIMEOUT_SECS` (positive integer seconds).
pub const DEFAULT_OPERATION_TIMEOUT_SECS: u64 = 120;

fn operation_timeout() -> Duration {
    match std::env::var("ICEBERG_REPLAY_TIMEOUT_SECS") {
        Ok(v) => match v.trim().parse::<u64>() {
            Ok(secs) if secs > 0 => Duration::from_secs(secs),
            _ => Duration::from_secs(DEFAULT_OPERATION_TIMEOUT_SECS),
        },
        Err(_) => Duration::from_secs(DEFAULT_OPERATION_TIMEOUT_SECS),
    }
}

async fn with_timeout<T>(
    label: &str,
    timeout: Duration,
    fut: impl Future<Output = T>,
) -> Result<T, String> {
    tokio::time::timeout(timeout, fut)
        .await
        .map_err(|_| format!("{label} timed out after {timeout:?}"))
}

/// Default [`IcebergReplayConfig::max_events`].
pub const DEFAULT_MAX_EVENTS: usize = 1_000_000;
/// Default [`IcebergReplayConfig::deadline_secs`].
pub const DEFAULT_DEADLINE_SECS: u64 = 300;

impl IcebergReplayConfig {
    /// Build the config from environment variables (see struct docs).
    /// Errors naming the missing variable when a credential is absent —
    /// a replay must never fall back to anonymous or defaulted access.
    pub fn from_env() -> Result<Self, String> {
        let get = |k: &str| std::env::var(k).ok().filter(|v| !v.is_empty());
        Ok(Self {
            rest_uri: get("ICEBERG_REST_URI")
                .unwrap_or_else(|| "http://127.0.0.1:18184".to_string()),
            warehouse: get("ICEBERG_WAREHOUSE").unwrap_or_else(|| "s3://warehouse/".to_string()),
            s3_endpoint: get("ICEBERG_S3_ENDPOINT")
                .unwrap_or_else(|| "http://127.0.0.1:19000".to_string()),
            s3_access_key_id: get("ICEBERG_S3_ACCESS_KEY_ID")
                .ok_or("ICEBERG_S3_ACCESS_KEY_ID is not set")?,
            s3_secret_access_key: get("ICEBERG_S3_SECRET_ACCESS_KEY")
                .ok_or("ICEBERG_S3_SECRET_ACCESS_KEY is not set")?,
            s3_region: get("ICEBERG_S3_REGION").unwrap_or_else(|| "us-east-1".to_string()),
            max_events: get("ICEBERG_REPLAY_MAX_EVENTS")
                .and_then(|v| v.parse().ok())
                .unwrap_or(DEFAULT_MAX_EVENTS),
            deadline_secs: get("ICEBERG_REPLAY_DEADLINE_SECS")
                .and_then(|v| v.parse().ok())
                .unwrap_or(DEFAULT_DEADLINE_SECS),
        })
    }

    fn catalog_props(&self) -> HashMap<String, String> {
        let mut props = HashMap::new();
        props.insert("uri".to_string(), self.rest_uri.clone());
        props.insert("warehouse".to_string(), self.warehouse.clone());
        props.insert("s3.endpoint".to_string(), self.s3_endpoint.clone());
        props.insert(
            "s3.access-key-id".to_string(),
            self.s3_access_key_id.clone(),
        );
        props.insert(
            "s3.secret-access-key".to_string(),
            self.s3_secret_access_key.clone(),
        );
        props.insert("s3.region".to_string(), self.s3_region.clone());
        props.insert("s3.path-style-access".to_string(), "true".to_string());
        props
    }
}

/// Load every event in `archive.trading_events` **as of `snapshot_id`**
/// (an Iceberg time-travel read: later appends are invisible), in table
/// scan order. Callers wanting archive order apply
/// [`crate::archive::canonical_order`] — [`replay_bytes_at_snapshot`]
/// already does.
pub fn load_events_at_snapshot(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<Vec<MarketEvent>, String> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("tokio runtime: {e}"))?;
    runtime.block_on(async {
        // One total deadline for the whole load (PR #248 finding F-1).
        match tokio::time::timeout(
            std::time::Duration::from_secs(config.deadline_secs),
            load_events_at_snapshot_async(config, snapshot_id),
        )
        .await
        {
            Ok(result) => result,
            Err(_) => Err(format!(
                "snapshot load exceeded the total deadline of {}s",
                config.deadline_secs
            )),
        }
    })
}

/// Enforce the replay size cap (PR #248 finding F-1).
fn check_event_cap(count: usize, max_events: usize) -> Result<(), String> {
    if count > max_events {
        return Err(format!(
            "replay exceeds the event cap: {count} > {max_events} \
             (raise ICEBERG_REPLAY_MAX_EVENTS if this dataset is legitimate)"
        ));
    }
    Ok(())
}

async fn load_events_at_snapshot_async(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<Vec<MarketEvent>, String> {
    // Every network operation is bounded: a hung catalog/S3 endpoint
    // must fail the replay, not hang it indefinitely. Each phase gets
    // `operation_timeout()`; the per-batch read is an idle bound.
    let timeout = operation_timeout();
    let err = |config: &IcebergReplayConfig, m: String| redact_secrets(config, m);
    let catalog = with_timeout(
        "REST catalog load",
        timeout,
        RestCatalogBuilder::default()
            .with_storage_factory(Arc::new(OpenDalResolvingStorageFactory::new()))
            .load("iceberg_replay", config.catalog_props()),
    )
    .await
    .map_err(|m| err(config, m))?
    .map_err(|e| err(config, format!("REST catalog load: {e}")))?;
    let ident = TableIdent::from_strs([TRADING_EVENTS_NAMESPACE, TRADING_EVENTS_TABLE])
        .map_err(|e| err(config, format!("table ident: {e}")))?;
    let table = with_timeout("load table", timeout, catalog.load_table(&ident))
        .await
        .map_err(|m| err(config, m))?
        .map_err(|e| err(config, format!("load table {ident}: {e}")))?;
    let scan = table
        .scan()
        .snapshot_id(snapshot_id)
        .build()
        .map_err(|e| err(config, format!("scan build (snapshot {snapshot_id}): {e}")))?;
    let mut stream = with_timeout("scan to_arrow", timeout, scan.to_arrow())
        .await
        .map_err(|m| err(config, m))?
        .map_err(|e| {
            err(
                config,
                format!("scan to_arrow (snapshot {snapshot_id}): {e}"),
            )
        })?;
    let mut events = Vec::new();
    loop {
        let next = with_timeout("scan read", timeout, stream.try_next())
            .await
            .map_err(|m| err(config, m))?
            .map_err(|e| err(config, format!("scan read: {e}")))?;
        match next {
            Some(batch) => {
                events.extend(events_from_batch(&batch)?);
                check_event_cap(events.len(), config.max_events)?;
            }
            None => break,
        }
    }
    Ok(events)
}

/// The byte-identical replay proof path: load the snapshot's events,
/// canonicalise, and emit the archive bytes. `sha256_hex` of the result
/// is directly comparable with the archive manifest's `sha256`.
pub fn replay_bytes_at_snapshot(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<String, String> {
    let mut events = load_events_at_snapshot(config, snapshot_id)?;
    canonical_order(&mut events);
    Ok(archive_bytes(&events))
}

/// Verify replay bytes against an expected SHA-256 (PR #248 finding
/// F-2): the integrity check lives in the library, not only in the
/// proof binary, so any consumer can pin a replay to a manifest.
pub fn verify_replay_sha256(bytes: &str, expected_sha256: &str) -> Result<(), String> {
    let actual = crate::archive::sha256_hex(bytes);
    if actual != expected_sha256 {
        return Err(format!(
            "replay sha256 mismatch: expected {expected_sha256}, replay produced {actual}"
        ));
    }
    Ok(())
}

/// Replay a snapshot and **require** the result to hash to
/// `expected_sha256` (PR #248 finding F-2). Returns the bytes only
/// when the manifest check passes; a tampered or drifted dataset is
/// an error, never a quietly different archive.
pub fn replay_bytes_at_snapshot_verified(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
    expected_sha256: &str,
) -> Result<String, String> {
    let bytes = replay_bytes_at_snapshot(config, snapshot_id)?;
    verify_replay_sha256(&bytes, expected_sha256)?;
    Ok(bytes)
}

/// Reconstruct events from one Arrow batch in the W1 table schema.
/// Column order is not assumed; columns are looked up by name. This is
/// a pure function of the batch — unit-tested without a catalog.
pub fn events_from_batch(batch: &RecordBatch) -> Result<Vec<MarketEvent>, String> {
    let schema_version = col::<Int32Array>(batch, "schema_version")?;
    let event_id = col::<StringArray>(batch, "event_id")?;
    let kind = col::<StringArray>(batch, "kind")?;
    let source = col::<StringArray>(batch, "source")?;
    let instrument = col::<StringArray>(batch, "instrument")?;
    let chain = col::<StringArray>(batch, "chain")?;
    let event_ts = col::<TimestampMicrosecondArray>(batch, "event_ts")?;
    let ingest_ts = col::<TimestampMicrosecondArray>(batch, "ingest_ts")?;
    let confidence_bps = col::<Int32Array>(batch, "confidence_bps")?;
    let payload_json = col::<StringArray>(batch, "payload_json")?;

    // Every column is required: reject nulls instead of fabricating
    // events from the buffer default behind a null slot.
    fn require_non_null<T: Array>(arr: &T, row: usize, name: &str) -> Result<(), String> {
        if arr.is_null(row) {
            Err(format!("row {row}: column {name} is null (required)"))
        } else {
            Ok(())
        }
    }
    // Signed Arrow values must be validated before the u32 cast: a
    // negative would silently wrap to a huge u32 and corrupt the bytes.
    fn checked_u32(v: i32, row: usize, name: &str) -> Result<u32, String> {
        u32::try_from(v).map_err(|_| format!("row {row}: column {name}={v} is negative"))
    }
    let mut out = Vec::with_capacity(batch.num_rows());
    for row in 0..batch.num_rows() {
        require_non_null(schema_version, row, "schema_version")?;
        require_non_null(event_id, row, "event_id")?;
        require_non_null(kind, row, "kind")?;
        require_non_null(source, row, "source")?;
        require_non_null(instrument, row, "instrument")?;
        require_non_null(chain, row, "chain")?;
        require_non_null(event_ts, row, "event_ts")?;
        require_non_null(ingest_ts, row, "ingest_ts")?;
        require_non_null(confidence_bps, row, "confidence_bps")?;
        require_non_null(payload_json, row, "payload_json")?;
        let confidence = checked_u32(confidence_bps.value(row), row, "confidence_bps")?;
        if confidence > 10_000 {
            return Err(format!(
                "row {row}: column confidence_bps={confidence} exceeds 10000"
            ));
        }
        let kind_str = kind.value(row);
        let payload = payload_json.value(row);
        let mut ev = MarketEvent {
            schema_version: checked_u32(schema_version.value(row), row, "schema_version")?,
            event_id: event_id.value(row).to_string(),
            kind: parse_kind(kind_str)?,
            source: source.value(row).to_string(),
            instrument: instrument.value(row).to_string(),
            chain: chain.value(row).to_string(),
            event_ts: micros_to_seconds(event_ts.value(row), "event_ts")?,
            ingest_ts: micros_to_seconds(ingest_ts.value(row), "ingest_ts")?,
            confidence_bps: confidence,
            block: None,
            tx: None,
            log: None,
            price: None,
        };
        match ev.kind {
            EventKind::ChainBlock => {
                ev.block = Some(parse_payload::<BlockData>(payload, kind_str)?)
            }
            EventKind::ChainTx => ev.tx = Some(parse_payload::<TxData>(payload, kind_str)?),
            EventKind::ChainLog => ev.log = Some(parse_payload::<LogData>(payload, kind_str)?),
            EventKind::PriceTick => ev.price = Some(parse_payload::<PriceData>(payload, kind_str)?),
        }
        out.push(ev);
    }
    Ok(out)
}

fn col<'a, T: Array + 'static>(batch: &'a RecordBatch, name: &str) -> Result<&'a T, String> {
    let idx = batch
        .schema()
        .index_of(name)
        .map_err(|_| format!("batch is missing column {name}"))?;
    batch
        .column(idx)
        .as_any()
        .downcast_ref::<T>()
        .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))
}

fn parse_kind(s: &str) -> Result<EventKind, String> {
    match s {
        "chain_block" => Ok(EventKind::ChainBlock),
        "chain_tx" => Ok(EventKind::ChainTx),
        "chain_log" => Ok(EventKind::ChainLog),
        "price_tick" => Ok(EventKind::PriceTick),
        other => Err(format!("unknown event kind {other:?}")),
    }
}

fn parse_payload<T: serde::de::DeserializeOwned>(payload: &str, kind: &str) -> Result<T, String> {
    serde_json::from_str(payload).map_err(|e| format!("payload_json for kind {kind}: {e}"))
}

/// Iceberg timestamps are microseconds; the event schema's timestamps
/// are whole unix seconds (the seeding loader wrote second-precision
/// values). A non-zero microsecond remainder would mean the table holds
/// precision the event schema cannot represent — that is an error, not
/// a rounding opportunity.
fn micros_to_seconds(micros: i64, field: &str) -> Result<i64, String> {
    if micros % 1_000_000 != 0 {
        return Err(format!(
            "{field}: timestamp {micros}µs is not a whole second; \
             the event schema is second-precision"
        ));
    }
    Ok(micros / 1_000_000)
}

#[cfg(test)]
mod tests {
    use super::*;
    use arrow_array::{ArrayRef, TimestampMicrosecondArray};
    use arrow_schema::{DataType, Field, Schema as ArrowSchema, TimeUnit};
    use std::sync::Arc as StdArc;

    fn sample_batch() -> RecordBatch {
        let ts = |secs: &[i64]| -> ArrayRef {
            StdArc::new(TimestampMicrosecondArray::from(
                secs.iter().map(|s| s * 1_000_000).collect::<Vec<i64>>(),
            ))
        };
        let schema = ArrowSchema::new(vec![
            Field::new("schema_version", DataType::Int32, true),
            Field::new("event_id", DataType::Utf8, false),
            Field::new("kind", DataType::Utf8, true),
            Field::new("source", DataType::Utf8, true),
            Field::new("instrument", DataType::Utf8, true),
            Field::new("chain", DataType::Utf8, true),
            Field::new(
                "event_ts",
                DataType::Timestamp(TimeUnit::Microsecond, None),
                true,
            ),
            Field::new(
                "ingest_ts",
                DataType::Timestamp(TimeUnit::Microsecond, None),
                true,
            ),
            Field::new("confidence_bps", DataType::Int32, true),
            Field::new("payload_json", DataType::Utf8, true),
        ]);
        RecordBatch::try_new(
            StdArc::new(schema),
            vec![
                StdArc::new(Int32Array::from(vec![1, 1, 1, 1])),
                StdArc::new(StringArray::from(vec![
                    "sqd_portal:plume-mainnet:block:7",
                    "sqd_portal:plume-mainnet:tx:0xabc",
                    "sqd_portal:plume-mainnet:log:0xabc:0",
                    "dia:ethereum:PLUME:price:1798111800:0.0088",
                ])),
                StdArc::new(StringArray::from(vec![
                    "chain_block",
                    "chain_tx",
                    "chain_log",
                    "price_tick",
                ])),
                StdArc::new(StringArray::from(vec![
                    "sqd_portal",
                    "sqd_portal",
                    "sqd_portal",
                    "dia",
                ])),
                StdArc::new(StringArray::from(vec![
                    "PLUME", "PLUME", "PLUME", "PLUME",
                ])),
                StdArc::new(StringArray::from(vec![
                    "plume-mainnet",
                    "plume-mainnet",
                    "plume-mainnet",
                    "ethereum",
                ])),
                ts(&[1_798_111_800, 1_798_111_801, 1_798_111_801, 1_798_111_800]),
                ts(&[1_798_112_000, 1_798_112_000, 1_798_112_000, 1_798_111_999]),
                StdArc::new(Int32Array::from(vec![10_000, 9_000, 8_000, 10_000])),
                StdArc::new(StringArray::from(vec![
                    r#"{"number":7,"hash":"0xdef","parent_hash":"0x123","tx_count":3}"#,
                    r#"{"hash":"0xabc","block_number":7,"from":"0x1","to":"0x2","value":"0x0"}"#,
                    r#"{"block_number":7,"tx_hash":"0xabc","log_index":0,"address":"0x3","topic0":"0xt"}"#,
                    r#"{"price":"0.0088","quote":"USD"}"#,
                ])),
            ],
        )
        .expect("sample batch")
    }

    #[test]
    fn reconstructs_all_four_kinds() {
        let events = events_from_batch(&sample_batch()).expect("reconstruct");
        assert_eq!(events.len(), 4);
        assert_eq!(events[0].kind, EventKind::ChainBlock);
        assert_eq!(events[0].block.as_ref().unwrap().number, 7);
        assert_eq!(
            events[0].block.as_ref().unwrap().parent_hash.as_deref(),
            Some("0x123")
        );
        assert_eq!(events[1].tx.as_ref().unwrap().block_number, 7);
        assert_eq!(events[2].log.as_ref().unwrap().log_index, 0);
        assert_eq!(events[3].price.as_ref().unwrap().price, "0.0088");
        assert_eq!(events[3].event_ts, 1_798_111_800);
        assert_eq!(events[1].confidence_bps, 9_000);
    }

    #[test]
    fn reconstructed_events_serialise_back_to_canonical_lines() {
        // The reconstruction must round-trip through the existing replay
        // API: an event rebuilt from table columns serialises to the
        // same canonical JSON the archive was built from.
        let events = events_from_batch(&sample_batch()).expect("reconstruct");
        let block_line = events[0].to_canonical_json();
        assert!(block_line.contains(r#""kind":"chain_block""#));
        assert!(block_line.contains(r#""block":{"number":7,"hash":"0xdef""#));
        let mut ordered = events.clone();
        canonical_order(&mut ordered);
        let bytes = archive_bytes(&ordered);
        assert_eq!(bytes.lines().count(), 4);
        // And the existing reader parses the replayed bytes back.
        let reread = crate::archive::read_archive(&bytes).expect("read back");
        assert_eq!(reread, ordered);
    }

    #[test]
    fn subsecond_timestamps_are_rejected() {
        assert_eq!(micros_to_seconds(2_000_000, "event_ts"), Ok(2));
        assert!(micros_to_seconds(1_500_000, "event_ts").is_err());
    }

    #[test]
    fn unknown_kind_is_rejected() {
        assert!(parse_kind("chain_reorg").is_err());
    }

    #[test]
    fn event_cap_is_enforced() {
        assert!(check_event_cap(100, 100).is_ok());
        assert!(check_event_cap(101, 100).is_err());
    }

    #[test]
    fn replay_sha256_verification() {
        let bytes = "canonical-bytes";
        let good = crate::archive::sha256_hex(bytes);
        assert!(verify_replay_sha256(bytes, &good).is_ok());
        assert!(verify_replay_sha256(bytes, &"0".repeat(64)).is_err());
    }
}
