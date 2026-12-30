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
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use arrow_array::types::{Int32Type, Int64Type};
use arrow_array::{
    Array, DictionaryArray, Int32Array, Int64Array, LargeStringArray, RecordBatch, StringArray,
    TimestampMicrosecondArray, TimestampMillisecondArray, TimestampNanosecondArray,
    TimestampSecondArray,
};
use arrow_schema::DataType;
use async_trait::async_trait;
use bytes::Bytes;
use futures::stream::BoxStream;
use futures::TryStreamExt;
use iceberg::io::{
    FileMetadata, FileRead, FileWrite, InputFile, OutputFile, Storage, StorageConfig,
    StorageFactory,
};
use iceberg::{Catalog, CatalogBuilder, ErrorKind, TableIdent};
use iceberg_catalog_rest::RestCatalogBuilder;
use iceberg_storage_opendal::OpenDalResolvingStorageFactory;
use serde::{Deserialize, Serialize};

use crate::archive::{archive_bytes, canonical_order};
use crate::event::{BlockData, EventKind, LogData, MarketEvent, PriceData, TxData, SCHEMA_VERSION};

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
            // Errors may echo credentials raw, percent-encoded (upper-
            // or lowercase hex), or JSON-escaped inside a Debug dump
            // of catalog properties; scrub every spelling.
            for variant in secret_variants(secret) {
                out = out.replace(&variant, "<redacted>");
            }
        }
    }
    out
}

fn secret_variants(secret: &str) -> Vec<String> {
    let mut variants = vec![secret.to_string()];
    let percent = |upper: bool| {
        let mut s = String::with_capacity(secret.len());
        for b in secret.bytes() {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
                s.push(b as char);
            } else if upper {
                s.push_str(&format!("%{b:02X}"));
            } else {
                s.push_str(&format!("%{b:02x}"));
            }
        }
        s
    };
    variants.push(percent(true));
    variants.push(percent(false));
    if let Ok(json) = serde_json::to_string(secret) {
        if json.len() >= 2 {
            variants.push(json[1..json.len() - 1].to_string());
        }
    }
    // Rust `Debug` escaping (e.g. a credential echoed in a Debug dump):
    // the quoted interior of `format!("{secret:?}")`.
    let dbg = format!("{secret:?}");
    if dbg.len() >= 2 {
        variants.push(dbg[1..dbg.len() - 1].to_string());
    }
    // Debug-style `\u{..}` escaping of every non-alphanumeric char, as
    // in a URL/userinfo Debug dump (`s3cr3t\u{2b}key\u{2f}\u{3d}`).
    let mut rust_escaped = String::with_capacity(secret.len());
    for c in secret.chars() {
        if c.is_ascii_alphanumeric() {
            rust_escaped.push(c);
        } else {
            rust_escaped.push_str(&format!("\\u{{{:x}}}", c as u32));
        }
    }
    variants.push(rust_escaped);
    variants.retain(|v| !v.is_empty());
    // Longest-first: a short/raw or JSON-escaped variant that is a
    // substring of a longer percent-/Debug-escaped variant must not
    // be replaced first, leaving a mangled partial secret behind.
    variants.sort_by(|a, b| b.len().cmp(&a.len()).then_with(|| a.cmp(b)));
    variants.dedup();
    variants
}

/// Per-row caps on warehouse-supplied strings (F-8): a hostile row must
/// not force unbounded allocation via a giant identifier/payload before
/// the event-count cap applies. Checked on the borrowed `&str` before
/// any `to_string`/parse copies it.
pub const MAX_ID_STRING_BYTES: usize = 1024;
/// Cap on one row's `payload_json` (F-6/F-8).
pub const MAX_PAYLOAD_JSON_BYTES: usize = 1_048_576;

fn check_string_len(s: &str, row: usize, name: &str, max: usize) -> Result<(), String> {
    if s.len() > max {
        return Err(format!(
            "row {row}: column {name} is {} bytes, exceeds the {max}-byte cap",
            s.len()
        ));
    }
    Ok(())
}

fn endpoint_host(value: &str) -> Option<String> {
    url::Url::parse(value)
        .ok()
        .and_then(|u| u.host_str().map(str::to_string))
}

/// Reject non-http(s) endpoints and plaintext `http` to any host that
/// is neither loopback nor a tailnet (100.64.0.0/10) address (F-7):
/// S3 credentials/AWS signing must never cross cleartext to the public
/// internet because of a misconfigured endpoint. Parsing uses the real
/// WHATWG URL parser (the `url` crate, as downstream HTTP stacks do),
/// so fragment/userinfo/backslash tricks (`http://evil.com#@127.0.0.1/`,
/// `http://evil.com\@127.0.0.1/`) and non-decimal IPv4 spellings
/// (`100.064.0.1` == 100.52.0.1) classify by their *parsed* host, and
/// allowlisting is by parsed IP/host — never string prefixes, so
/// `127.evil.com` does not pass as loopback.
///
/// Errors never echo any part of `value`: a misconfigured endpoint may
/// hold a credential, and the parser rewrites it (e.g. lowercases the
/// host) beyond what [`redact_secrets`] can match.
fn validate_endpoint(name: &str, value: &str) -> Result<(), String> {
    let url = url::Url::parse(value).map_err(|_| format!("{name} must be an http(s) URL"))?;
    let scheme = url.scheme();
    if scheme != "http" && scheme != "https" {
        return Err(format!("{name} must use http or https"));
    }
    let Some(host) = url.host() else {
        return Err(format!("{name} has no host"));
    };
    if scheme == "https" {
        return Ok(());
    }
    let allowed = match host {
        url::Host::Domain(d) => d.eq_ignore_ascii_case("localhost"),
        url::Host::Ipv4(ip) => {
            ip.is_loopback() || (ip.octets()[0] == 100 && (64..=127).contains(&ip.octets()[1]))
        }
        url::Host::Ipv6(ip) => ip.is_loopback(),
    };
    if allowed {
        Ok(())
    } else {
        Err(format!(
            "{name} uses plaintext http to a non-loopback/non-tailnet host \
             (S3 credentials would cross cleartext); use https, or a \
             loopback/tailnet endpoint"
        ))
    }
}

/// Upper bound for `max_events` (F-6): `usize::MAX` would make the
/// remaining-cap `saturating_sub` pre-check unreachable and let a
/// hostile/broken warehouse grow the in-memory set without bound.
/// 10,000,000 is 10x the default cap.
pub const MAX_MAX_EVENTS: usize = 10_000_000;

/// Percent-decode `s` repeatedly until stable (bounded), so encoded
/// traversal (`%2e%2e`, `.%2e`, `%2e.`, double-encoded `%252e%252e`)
/// is seen in the form a downstream decoder would produce.
fn percent_decode_fully(s: &str) -> String {
    let mut cur = s.to_string();
    for _ in 0..8 {
        if !cur.contains('%') {
            break;
        }
        let bytes = cur.as_bytes();
        let mut out = Vec::with_capacity(bytes.len());
        let mut i = 0;
        let mut changed = false;
        while i < bytes.len() {
            let hex = |b: u8| (b as char).to_digit(16);
            if bytes[i] == b'%'
                && i + 2 < bytes.len()
                && hex(bytes[i + 1]).is_some()
                && hex(bytes[i + 2]).is_some()
            {
                let v = hex(bytes[i + 1]).unwrap() * 16 + hex(bytes[i + 2]).unwrap();
                out.push(v as u8);
                i += 3;
                changed = true;
            } else {
                out.push(bytes[i]);
                i += 1;
            }
        }
        match String::from_utf8(out) {
            Ok(decoded) if changed && decoded != cur => cur = decoded,
            _ => break,
        }
    }
    cur
}

/// True if decoding `raw` (repeatedly, F-7) yields a `.`/`..` segment,
/// splitting decoded `/`/`\\` too (e.g. `%2e%2e%2f`).
fn is_dot_segment(raw: &str) -> bool {
    percent_decode_fully(raw)
        .split(['/', '\\'])
        .any(|s| s == "." || s == "..")
}

/// Validate the warehouse location (F-5): only `s3://bucket[/prefix]`
/// is accepted — the configured S3 endpoint serves it. `file://`,
/// `http(s)://`, relative, or userinfo/query/fragment/traversal forms
/// would redirect reads outside the intended bucket/path via a
/// misconfiguration, so they are rejected here rather than passed
/// unchecked into the catalog properties.
fn validate_warehouse(value: &str) -> Result<(), String> {
    let bad = || "ICEBERG_WAREHOUSE must be an s3://bucket[/prefix] location".to_string();
    if value.is_empty()
        || value.contains('\\')
        || value.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(bad());
    }
    let url = url::Url::parse(value).map_err(|_| bad())?;
    if url.scheme() != "s3" {
        return Err("ICEBERG_WAREHOUSE must use the s3:// scheme \
                    (a file/http(s) warehouse would redirect reads outside \
                    the configured bucket)"
            .to_string());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err("ICEBERG_WAREHOUSE must not contain userinfo credentials".to_string());
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err(bad());
    }
    let Some(host) = url.host_str() else {
        return Err(bad());
    };
    if host.is_empty() || host == "." || host == ".." || is_dot_segment(host) {
        return Err(bad());
    }
    // Check the raw value too: the URL parser may normalise dot
    // segments away, but the original string is what catalog props carry.
    // Percent-encoded dots are decoded first (F-7): `%2e%2e`, `.%2e`
    // and `%2e.` are `..` segments under WHATWG/downstream decoding.
    if value.split('/').any(is_dot_segment) {
        return Err("ICEBERG_WAREHOUSE must not contain . or .. path segments".to_string());
    }
    if let Some(segments) = url.path_segments() {
        if segments.clone().any(is_dot_segment) {
            return Err("ICEBERG_WAREHOUSE must not contain . or .. path segments".to_string());
        }
    }
    Ok(())
}

fn parse_max_events(raw: &str) -> Result<usize, String> {
    let v: usize = raw
        .trim()
        .parse()
        .map_err(|_| "ICEBERG_REPLAY_MAX_EVENTS must be a positive integer".to_string())?;
    if v == 0 {
        return Err("ICEBERG_REPLAY_MAX_EVENTS must be > 0".to_string());
    }
    if v > MAX_MAX_EVENTS {
        return Err(format!(
            "ICEBERG_REPLAY_MAX_EVENTS must be <= {MAX_MAX_EVENTS}, got {v}"
        ));
    }
    Ok(v)
}

/// Sane upper bound (24h) for any deadline/timeout value: an absurd
/// value such as `u64::MAX` is rejected at parse/validation time
/// instead of overflowing `Instant + Duration` inside tokio.
pub const MAX_REPLAY_TIMEOUT_SECS: u64 = 86_400;

fn parse_deadline_secs(raw: &str) -> Result<u64, String> {
    let v: u64 = raw
        .trim()
        .parse()
        .map_err(|_| "ICEBERG_REPLAY_DEADLINE_SECS must be a positive integer".to_string())?;
    if v == 0 {
        return Err("ICEBERG_REPLAY_DEADLINE_SECS must be > 0".to_string());
    }
    if v > MAX_REPLAY_TIMEOUT_SECS {
        return Err(format!(
            "ICEBERG_REPLAY_DEADLINE_SECS must be <= {MAX_REPLAY_TIMEOUT_SECS}, got {v}"
        ));
    }
    Ok(v)
}

fn parse_operation_timeout_secs(raw: &str) -> Result<Duration, String> {
    let v: u64 = raw
        .trim()
        .parse()
        .map_err(|_| "ICEBERG_REPLAY_TIMEOUT_SECS must be a positive integer".to_string())?;
    if v == 0 {
        return Err("ICEBERG_REPLAY_TIMEOUT_SECS must be > 0".to_string());
    }
    if v > MAX_REPLAY_TIMEOUT_SECS {
        return Err(format!(
            "ICEBERG_REPLAY_TIMEOUT_SECS must be <= {MAX_REPLAY_TIMEOUT_SECS}, got {v}"
        ));
    }
    Ok(Duration::from_secs(v))
}

/// Default bound for one catalog/scan operation; overridable via
/// `ICEBERG_REPLAY_TIMEOUT_SECS` (positive integer seconds).
pub const DEFAULT_OPERATION_TIMEOUT_SECS: u64 = 120;

/// Resolve a bound env var: unset is `None`, but present-but-empty
/// or non-Unicode is an explicit error, never a silent default (F-5).
fn resolve_bound_env(
    name: &str,
    result: Result<String, std::env::VarError>,
) -> Result<Option<String>, String> {
    match result {
        Ok(v) if v.is_empty() => Err(format!(
            "{name} is set but empty; set it to a positive integer or unset it"
        )),
        Ok(v) => Ok(Some(v)),
        Err(std::env::VarError::NotPresent) => Ok(None),
        Err(std::env::VarError::NotUnicode(_)) => Err(format!(
            "{name} is not valid Unicode; set it to a positive integer or unset it"
        )),
    }
}

fn bound_env(name: &str) -> Result<Option<String>, String> {
    resolve_bound_env(name, std::env::var(name))
}

fn operation_timeout() -> Result<Duration, String> {
    // Invalid/zero/empty/non-Unicode values are an explicit error,
    // never a silent fallback to the default (F-3/F-5); only a
    // genuinely unset variable takes the default.
    match bound_env("ICEBERG_REPLAY_TIMEOUT_SECS")? {
        Some(v) => parse_operation_timeout_secs(&v),
        None => Ok(Duration::from_secs(DEFAULT_OPERATION_TIMEOUT_SECS)),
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
        // Invalid or zero bound env vars are explicit errors here,
        // never a silent fallback to the default (F-3).
        let max_events = match bound_env("ICEBERG_REPLAY_MAX_EVENTS")? {
            Some(v) => parse_max_events(&v)?,
            None => DEFAULT_MAX_EVENTS,
        };
        let deadline_secs = match bound_env("ICEBERG_REPLAY_DEADLINE_SECS")? {
            Some(v) => parse_deadline_secs(&v)?,
            None => DEFAULT_DEADLINE_SECS,
        };
        // Validate the per-operation timeout eagerly too (F-3).
        let _ = operation_timeout()?;
        let cfg = Self {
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
            max_events,
            deadline_secs,
        };
        cfg.validate()?;
        Ok(cfg)
    }

    /// Reject a zero/degenerate bound or a cleartext non-loopback
    /// endpoint (F-3/F-7). Called by `from_env` and at every load
    /// entry point, so directly-constructed configs are held to the
    /// same rules.
    fn validate(&self) -> Result<(), String> {
        if self.s3_access_key_id.is_empty() {
            return Err("s3_access_key_id must be non-empty".to_string());
        }
        if self.s3_secret_access_key.is_empty() {
            return Err("s3_secret_access_key must be non-empty".to_string());
        }
        if self.max_events == 0 {
            return Err("max_events must be > 0".to_string());
        }
        if self.max_events > MAX_MAX_EVENTS {
            return Err(format!(
                "max_events must be <= {MAX_MAX_EVENTS}, got {}",
                self.max_events
            ));
        }
        if self.deadline_secs == 0 {
            return Err("deadline_secs must be > 0".to_string());
        }
        if self.deadline_secs > MAX_REPLAY_TIMEOUT_SECS {
            return Err(format!(
                "deadline_secs must be <= {MAX_REPLAY_TIMEOUT_SECS}, got {}",
                self.deadline_secs
            ));
        }
        validate_endpoint("ICEBERG_REST_URI", &self.rest_uri)?;
        validate_endpoint("ICEBERG_S3_ENDPOINT", &self.s3_endpoint)?;
        validate_warehouse(&self.warehouse)?;
        Ok(())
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
        // Path-style access is for MinIO-style loopback/tailnet
        // endpoints; AWS S3 over https uses virtual-host style (F-7).
        let aws = endpoint_host(&self.s3_endpoint)
            .map(|h| h.to_ascii_lowercase().ends_with(".amazonaws.com"))
            .unwrap_or(false);
        props.insert(
            "s3.path-style-access".to_string(),
            if aws { "false" } else { "true" }.to_string(),
        );
        props
    }
}

/// Storage factory for the replay path. The catalog and table metadata
/// name every file a scan opens, at run time, so those locations are
/// held to the same rules as operator config: `s3://` in the configured
/// warehouse bucket, served by the configured endpoint. Everything else
/// (`file://`, `memory://`, other buckets) is refused before any IO.
#[derive(Debug, Serialize, Deserialize)]
struct ReplayStorageFactory {
    bucket: String,
    s3_endpoint: String,
}

impl ReplayStorageFactory {
    /// `config` must already have passed [`IcebergReplayConfig::validate`].
    fn new(config: &IcebergReplayConfig) -> Result<Self, String> {
        let bucket = url::Url::parse(&config.warehouse)
            .ok()
            .and_then(|u| u.host_str().map(str::to_string))
            .ok_or("ICEBERG_WAREHOUSE has no bucket")?;
        Ok(Self {
            bucket,
            s3_endpoint: config.s3_endpoint.clone(),
        })
    }
}

#[typetag::serde]
impl StorageFactory for ReplayStorageFactory {
    fn build(&self, config: &StorageConfig) -> iceberg::Result<Arc<dyn Storage>> {
        // Catalog-supplied table config is merged into these props.
        if config.get("s3.endpoint") != Some(&self.s3_endpoint) {
            return Err(refused("catalog changed the configured S3 endpoint"));
        }
        Ok(Arc::new(ReplayStorage {
            bucket: self.bucket.clone(),
            inner: Some(OpenDalResolvingStorageFactory::new().build(config)?),
        }))
    }
}

/// Read-only [`Storage`] that checks each location before delegating.
/// A deserialized instance has no backend and refuses everything.
#[derive(Clone, Debug, Serialize, Deserialize)]
struct ReplayStorage {
    bucket: String,
    #[serde(skip)]
    inner: Option<Arc<dyn Storage>>,
}

/// Fixed text only: never echo a warehouse-supplied location.
fn refused(why: &'static str) -> iceberg::Error {
    iceberg::Error::new(ErrorKind::DataInvalid, why)
}

impl ReplayStorage {
    fn checked(&self, path: &str) -> iceberg::Result<&dyn Storage> {
        let in_bucket = validate_warehouse(path).is_ok()
            && url::Url::parse(path).is_ok_and(|u| u.host_str() == Some(self.bucket.as_str()));
        if !in_bucket {
            return Err(refused(
                "table metadata location is not s3:// in the configured warehouse bucket",
            ));
        }
        self.inner
            .as_deref()
            .ok_or_else(|| refused("replay storage has no backend"))
    }
}

const READ_ONLY: &str = "replay storage is read-only";

#[async_trait]
#[typetag::serde]
impl Storage for ReplayStorage {
    async fn exists(&self, path: &str) -> iceberg::Result<bool> {
        self.checked(path)?.exists(path).await
    }

    async fn metadata(&self, path: &str) -> iceberg::Result<FileMetadata> {
        self.checked(path)?.metadata(path).await
    }

    async fn read(&self, path: &str) -> iceberg::Result<Bytes> {
        self.checked(path)?.read(path).await
    }

    async fn reader(&self, path: &str) -> iceberg::Result<Box<dyn FileRead>> {
        self.checked(path)?.reader(path).await
    }

    async fn write(&self, _path: &str, _bs: Bytes) -> iceberg::Result<()> {
        Err(refused(READ_ONLY))
    }

    async fn writer(&self, _path: &str) -> iceberg::Result<Box<dyn FileWrite>> {
        Err(refused(READ_ONLY))
    }

    async fn delete(&self, _path: &str) -> iceberg::Result<()> {
        Err(refused(READ_ONLY))
    }

    async fn delete_prefix(&self, _path: &str) -> iceberg::Result<()> {
        Err(refused(READ_ONLY))
    }

    async fn delete_stream(&self, _paths: BoxStream<'static, String>) -> iceberg::Result<()> {
        Err(refused(READ_ONLY))
    }

    fn new_input(&self, path: &str) -> iceberg::Result<InputFile> {
        self.checked(path)?;
        // Keep `self` as the file's storage so later reads stay checked.
        Ok(InputFile::new(Arc::new(self.clone()), path.to_string()))
    }

    fn new_output(&self, _path: &str) -> iceberg::Result<OutputFile> {
        Err(refused(READ_ONLY))
    }
}

/// Load every event in `archive.trading_events` **as of `snapshot_id`**
/// (an Iceberg time-travel read: later appends are invisible), in table
/// scan order. Callers wanting archive order apply
/// [`crate::archive::canonical_order`] — the `replay_bytes_*`
/// entry points already do.
///
/// This blocking entry point builds its own Tokio runtime and calls
/// `block_on`, so it must be called from outside any Tokio runtime
/// (e.g. not directly in a `#[tokio::main]` future; offload via
/// `tokio::task::spawn_blocking` from async code). Inside a runtime
/// it returns an `Err` rather than panicking in `block_on`.
pub fn load_events_at_snapshot(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<Vec<MarketEvent>, String> {
    config.validate()?;
    if snapshot_id < 0 {
        return Err(format!(
            "snapshot_id must be non-negative, got {snapshot_id}"
        ));
    }
    if tokio::runtime::Handle::try_current().is_ok() {
        return Err(
            "load_events_at_snapshot must be called from outside a Tokio runtime: \
             it builds its own runtime and cannot block_on from within an existing \
             runtime (e.g. #[tokio::main]); call it from a blocking/non-async \
             context or via spawn_blocking"
                .to_string(),
        );
    }
    let deadline = Duration::from_secs(config.deadline_secs);
    // Multi-thread runtime + the load on a spawned task (F-5): the
    // deadline timer then fires even if a worker thread is stuck in
    // synchronous scanner/parquet work inside a stream poll, which a
    // current-thread runtime + `tokio::time::timeout` cannot preempt.
    // Residual limit, stated plainly: Rust cannot preempt a thread
    // blocked in synchronous code, so that worker keeps running until
    // its poll returns; `shutdown_background` below ensures the
    // *caller* still returns at the deadline instead of hanging.
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("tokio runtime: {e}"))?;
    let cfg = config.clone();
    // Cooperative cancellation for blocking batch decodes (F-6):
    // spawn_blocking work cannot be aborted, so the deadline branch
    // sets this flag and the decode loop stops at the next row.
    let decode_cancel = Arc::new(AtomicBool::new(false));
    let decode_cancel_spawn = Arc::clone(&decode_cancel);
    let result = runtime.block_on(async move {
        let handle = tokio::spawn(load_events_at_snapshot_async_owned(
            cfg,
            snapshot_id,
            decode_cancel_spawn,
        ));
        let abort = handle.abort_handle();
        match tokio::time::timeout(deadline, handle).await {
            Ok(Ok(result)) => result,
            Ok(Err(e)) => Err(format!("snapshot load task failed: {e}")),
            Err(_) => {
                decode_cancel.store(true, Ordering::SeqCst);
                abort.abort();
                Err(format!(
                    "snapshot load exceeded the total deadline of {}s",
                    deadline.as_secs()
                ))
            }
        }
    });
    runtime.shutdown_background();
    result
}

async fn load_events_at_snapshot_async_owned(
    config: IcebergReplayConfig,
    snapshot_id: i64,
    decode_cancel: Arc<AtomicBool>,
) -> Result<Vec<MarketEvent>, String> {
    load_events_at_snapshot_async(&config, snapshot_id, decode_cancel).await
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
    decode_cancel: Arc<AtomicBool>,
) -> Result<Vec<MarketEvent>, String> {
    // Every network operation is bounded: a hung catalog/S3 endpoint
    // must fail the replay, not hang it indefinitely. Each phase gets
    // `operation_timeout()`; the per-batch read is an idle bound.
    let err = |config: &IcebergReplayConfig, m: String| redact_secrets(config, m);
    let timeout = operation_timeout().map_err(|m| err(config, m))?;
    let catalog = with_timeout(
        "REST catalog load",
        timeout,
        RestCatalogBuilder::default()
            .with_storage_factory(Arc::new(
                ReplayStorageFactory::new(config).map_err(|m| err(config, m))?,
            ))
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
                // Pre-check the whole batch against the *remaining*
                // cap before any conversion allocates (F-6), and run
                // the synchronous decode on the blocking pool so it
                // cannot stall the async deadline watchdog (F-5).
                let remaining = config.max_events.saturating_sub(events.len());
                if batch.num_rows() > remaining {
                    return Err(format!(
                        "replay exceeds the event cap: batch of {} rows with {} events \
                         already loaded exceeds max_events={} (raise \
                         ICEBERG_REPLAY_MAX_EVENTS if this dataset is legitimate)",
                        batch.num_rows(),
                        events.len(),
                        config.max_events
                    ));
                }
                let cancel = Arc::clone(&decode_cancel);
                let batch_events = tokio::task::spawn_blocking(move || {
                    events_from_batch_inner(&batch, remaining, Some(&cancel))
                })
                .await
                .map_err(|e| err(config, format!("batch decode task failed: {e}")))?
                // F-3: the inner decode error is warehouse-derived
                // (e.g. parse_payload serde text echoing payload_json);
                // redact it like every other load error.
                .map_err(|m| err(config, m))?;
                events.extend(batch_events);
                check_event_cap(events.len(), config.max_events)?;
            }
            None => break,
        }
    }
    Ok(events)
}

/// The replay primitive: load the snapshot's events, canonicalise,
/// and emit the archive bytes. Private, so no caller can reach the
/// unverified path without going through a name that says so
/// (PR #248 finding F-12): the public surface is
/// [`replay_bytes_at_snapshot_verified`] (manifest-checked) and
/// [`replay_bytes_at_snapshot_unverified`] (explicit opt-out).
fn replay_bytes_at_snapshot_unchecked(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<String, String> {
    let mut events = load_events_at_snapshot(config, snapshot_id)?;
    canonical_order(&mut events);
    Ok(archive_bytes(&events))
}

/// Replay a snapshot **without any integrity check**: the returned
/// bytes are exactly what the warehouse served, verified against
/// nothing. `sha256_hex` of the result is directly comparable with
/// the archive manifest's `sha256` — by the caller, manually. Prefer
/// [`replay_bytes_at_snapshot_verified`]; this entry point exists
/// for exploratory reads where being unverified is the caller's
/// explicit, visible choice (PR #248 finding F-12).
pub fn replay_bytes_at_snapshot_unverified(
    config: &IcebergReplayConfig,
    snapshot_id: i64,
) -> Result<String, String> {
    replay_bytes_at_snapshot_unchecked(config, snapshot_id)
}

// NOTE (F-12 vs the round-2 breaking-change finding): the pre-F-12
// name `replay_bytes_at_snapshot` is deliberately NOT kept, not even
// as a deprecated shim — a shim would keep the unverified path
// reachable under the original neutral name, which is exactly what
// F-12 closes. The rename is a recorded breaking change: this crate
// is `publish = false`, internal to the Cosmo workspace, and a
// workspace-wide search shows no remaining caller of the old name
// (the one in-repo caller, the iceberg_replay binary, is migrated).

/// Verify replay bytes against an expected SHA-256 (PR #248 finding
/// F-2): the integrity check lives in the library, not only in the
/// proof binary, so any consumer can pin a replay to a manifest.
pub fn verify_replay_sha256(bytes: &str, expected_sha256: &str) -> Result<(), String> {
    // Normalise here (trim + lowercase) so library callers are not
    // held to an undocumented exact-case requirement (F-4); this is
    // the same normalisation the binary applies.
    let expected = expected_sha256.trim().to_ascii_lowercase();
    if expected.len() != 64 || !expected.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("expected sha256 must be a 64-character hex digest".to_string());
    }
    let actual = crate::archive::sha256_hex(bytes);
    if actual != expected {
        return Err(format!(
            "replay sha256 mismatch: expected {expected}, replay produced {actual}"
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
    let bytes = replay_bytes_at_snapshot_unchecked(config, snapshot_id)?;
    verify_replay_sha256(&bytes, expected_sha256)?;
    Ok(bytes)
}

/// Reconstruct events from one Arrow batch in the W1 table schema.
/// Column order is not assumed; columns are looked up by name. This is
/// a pure function of the batch — unit-tested without a catalog.
///
/// Bounded by [`DEFAULT_MAX_EVENTS`] (F-3): there is no uncapped
/// public entry point, so a hostile batch handed to this API cannot
/// bypass the loader caps and force unbounded column/string allocation.
pub fn events_from_batch(batch: &RecordBatch) -> Result<Vec<MarketEvent>, String> {
    events_from_batch_capped(batch, DEFAULT_MAX_EVENTS)
}

/// Like [`events_from_batch`] but rejects a batch whose row count
/// exceeds `max_rows` *before* allocating any column/output Vec (F-6).
/// The loader passes the remaining event cap, so one huge batch cannot
/// allocate far beyond the cap before the check runs (the batch
/// itself was already allocated by the scanner; per-string caps in
/// the core loop bound what this conversion copies out of it).
/// `max_rows` above [`MAX_MAX_EVENTS`] (including `usize::MAX`) is
/// rejected rather than treated as uncapped (F-3).
pub fn events_from_batch_capped(
    batch: &RecordBatch,
    max_rows: usize,
) -> Result<Vec<MarketEvent>, String> {
    if max_rows > MAX_MAX_EVENTS {
        return Err(format!(
            "max_rows must be <= {MAX_MAX_EVENTS}, got {max_rows} \
             (no uncapped batch conversion)"
        ));
    }
    events_from_batch_inner(batch, max_rows, None)
}

fn events_from_batch_inner(
    batch: &RecordBatch,
    max_rows: usize,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<MarketEvent>, String> {
    // Defence in depth (F-3): even an internal caller passing
    // `usize::MAX` is clamped to the absolute ceiling, and the check
    // runs before any column Vecs are allocated below.
    let max_rows = max_rows.min(MAX_MAX_EVENTS);
    if batch.num_rows() > max_rows {
        return Err(format!(
            "batch has {} rows, exceeds the remaining event cap of {max_rows}",
            batch.num_rows()
        ));
    }
    // Cooperative cancellation (PR #248 finding F-11): every column
    // extraction helper checks the flag on entry and every
    // CANCEL_CHECK_STRIDE rows inside its materialisation loop (see
    // `check_decode_cancel`), it is checked again after the last
    // extraction, and once per row in the decode loop below — so the
    // span of a blocking decode that cannot observe cancellation is
    // one stride of scalar copies, never the whole batch. The
    // expensive per-row JSON decode stays checked per row. Without
    // the in-extraction checks a deadline-expired decode ran the
    // full extraction detached, and loader retries accumulated
    // orphaned blocking threads behind it.
    // Compatible Arrow types by column name (F-9): Utf8/LargeUtf8 and
    // dictionary-encoded strings, Int32/Int64 integers, and
    // second/milli/micro/nanosecond timestamps are all accepted.
    let schema_version = int_values(batch, "schema_version", decode_cancel)?;
    let event_id = string_values(batch, "event_id", decode_cancel)?;
    let kind = string_values(batch, "kind", decode_cancel)?;
    let source = string_values(batch, "source", decode_cancel)?;
    let instrument = string_values(batch, "instrument", decode_cancel)?;
    let chain = string_values(batch, "chain", decode_cancel)?;
    let event_ts = timestamp_micros_values(batch, "event_ts", decode_cancel)?;
    let ingest_ts = timestamp_micros_values(batch, "ingest_ts", decode_cancel)?;
    let confidence_bps = int_values(batch, "confidence_bps", decode_cancel)?;
    let payload_json = string_values(batch, "payload_json", decode_cancel)?;
    check_decode_cancel(decode_cancel)?;

    // Every column is required: reject nulls instead of fabricating
    // events from the buffer default behind a null slot.
    fn req<T>(v: Option<T>, row: usize, name: &str) -> Result<T, String> {
        v.ok_or_else(|| format!("row {row}: column {name} is null (required)"))
    }
    // Signed Arrow values must be validated before the u32 cast: a
    // negative would silently wrap to a huge u32 and corrupt the bytes.
    fn checked_u32(v: i64, row: usize, name: &str) -> Result<u32, String> {
        // F-8: distinguish negative from overflow instead of always
        // reporting "is negative" for values > u32::MAX.
        if v < 0 {
            Err(format!("row {row}: column {name}={v} is negative"))
        } else if v > i64::from(u32::MAX) {
            Err(format!(
                "row {row}: column {name}={v} exceeds u32::MAX ({})",
                u32::MAX
            ))
        } else {
            Ok(v as u32)
        }
    }
    let mut out = Vec::with_capacity(batch.num_rows());
    for row in 0..batch.num_rows() {
        // Cooperative cancellation (F-6/F-11): checked once per row
        // so a deadline-expired decode stops promptly instead of
        // running to the end of an already-materialised batch
        // detached.
        check_decode_cancel(decode_cancel)?;
        let sv = req(schema_version[row], row, "schema_version")?;
        let event_id_s = req(event_id[row], row, "event_id")?;
        let kind_str = req(kind[row], row, "kind")?;
        let source_s = req(source[row], row, "source")?;
        let instrument_s = req(instrument[row], row, "instrument")?;
        let chain_s = req(chain[row], row, "chain")?;
        let event_ts_us = req(event_ts[row], row, "event_ts")?;
        let ingest_ts_us = req(ingest_ts[row], row, "ingest_ts")?;
        let confidence_raw = req(confidence_bps[row], row, "confidence_bps")?;
        let payload = req(payload_json[row], row, "payload_json")?;
        // Bound every warehouse-supplied string on the borrowed value
        // before any copy/parse allocates from it (F-6/F-8).
        check_string_len(event_id_s, row, "event_id", MAX_ID_STRING_BYTES)?;
        check_string_len(kind_str, row, "kind", MAX_ID_STRING_BYTES)?;
        check_string_len(source_s, row, "source", MAX_ID_STRING_BYTES)?;
        check_string_len(instrument_s, row, "instrument", MAX_ID_STRING_BYTES)?;
        check_string_len(chain_s, row, "chain", MAX_ID_STRING_BYTES)?;
        check_string_len(payload, row, "payload_json", MAX_PAYLOAD_JSON_BYTES)?;
        let confidence = checked_u32(confidence_raw, row, "confidence_bps")?;
        if confidence > 10_000 {
            return Err(format!(
                "row {row}: column confidence_bps={confidence} exceeds 10000"
            ));
        }
        let schema_version_value = checked_u32(sv, row, "schema_version")?;
        if schema_version_value != SCHEMA_VERSION {
            return Err(format!(
                "row {row}: column schema_version={schema_version_value} is \
                 unsupported (expected {SCHEMA_VERSION})"
            ));
        }
        let mut ev = MarketEvent {
            schema_version: schema_version_value,
            event_id: event_id_s.to_string(),
            kind: parse_kind(kind_str)?,
            source: source_s.to_string(),
            instrument: instrument_s.to_string(),
            chain: chain_s.to_string(),
            event_ts: micros_to_seconds(event_ts_us, "event_ts")?,
            ingest_ts: micros_to_seconds(ingest_ts_us, "ingest_ts")?,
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

/// Rows between cancellation checks inside one column pass (F-11): the
/// extraction loops observe the flag at least this often, so the
/// un-cancellable span of a blocking decode is one stride of scalar
/// copies — not a column, and never the whole batch.
const CANCEL_CHECK_STRIDE: usize = 4096;

/// The one cancellation check for batch decode (F-11): every column
/// extraction helper calls it on entry and every
/// [`CANCEL_CHECK_STRIDE`] rows inside its materialisation loop, and
/// `events_from_batch_inner` calls it again after the last
/// extraction and once per row.
fn check_decode_cancel(decode_cancel: Option<&AtomicBool>) -> Result<(), String> {
    if decode_cancel
        .map(|c| c.load(Ordering::SeqCst))
        .unwrap_or(false)
    {
        Err("batch decode cancelled: total deadline exceeded".to_string())
    } else {
        Ok(())
    }
}

fn col_array<'a>(batch: &'a RecordBatch, name: &str) -> Result<&'a dyn Array, String> {
    let idx = batch
        .schema()
        .index_of(name)
        .map_err(|_| format!("batch is missing column {name}"))?;
    Ok(batch.column(idx).as_ref())
}

fn utf8_values<'a>(
    arr: &'a dyn Array,
    name: &str,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<Option<&'a str>>, String> {
    // One materialisation loop for both string widths, with the
    // cancellation flag observed every CANCEL_CHECK_STRIDE rows
    // (F-11): the pass itself is inside the deadline's reach.
    macro_rules! materialise {
        ($a:expr) => {{
            let a = $a;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) { None } else { Some(a.value(i)) });
            }
            Ok(out)
        }};
    }
    match arr.data_type() {
        DataType::Utf8 => {
            let a = arr
                .as_any()
                .downcast_ref::<StringArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            materialise!(a)
        }
        DataType::LargeUtf8 => {
            let a = arr
                .as_any()
                .downcast_ref::<LargeStringArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            materialise!(a)
        }
        _ => Err(format!("column {name} has an unexpected Arrow type")),
    }
}

fn string_values<'a>(
    batch: &'a RecordBatch,
    name: &str,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<Option<&'a str>>, String> {
    check_decode_cancel(decode_cancel)?;
    let arr = col_array(batch, name)?;
    match arr.data_type() {
        DataType::Utf8 | DataType::LargeUtf8 => utf8_values(arr, name, decode_cancel),
        DataType::Dictionary(_, _) => {
            if let Some(d) = arr.as_any().downcast_ref::<DictionaryArray<Int32Type>>() {
                let vals = utf8_values(d.values().as_ref(), name, decode_cancel)?;
                let mut out = Vec::with_capacity(d.len());
                for i in 0..d.len() {
                    if i % CANCEL_CHECK_STRIDE == 0 {
                        check_decode_cancel(decode_cancel)?;
                    }
                    if d.is_null(i) {
                        out.push(None);
                    } else {
                        // F-6: mirror the Int64 checked conversion; a
                        // negative key must not wrap to a huge index.
                        let k = d.keys().value(i);
                        if k < 0 {
                            return Err(format!("column {name}: dictionary key {k} is negative"));
                        }
                        // F-4: an out-of-bounds key is corruption, not a
                        // null — fail explicitly instead of `get().flatten()`
                        // masking it as "column is null" downstream. A
                        // legitimately null dictionary *value* still maps
                        // to None via `Some(None)`.
                        match vals.get(k as usize) {
                            Some(v) => out.push(*v),
                            None => {
                                return Err(format!(
                                    "column {name}: dictionary key {k} out of bounds \
                                     at row {i} (values len {})",
                                    vals.len()
                                ))
                            }
                        }
                    }
                }
                Ok(out)
            } else if let Some(d) = arr.as_any().downcast_ref::<DictionaryArray<Int64Type>>() {
                let vals = utf8_values(d.values().as_ref(), name, decode_cancel)?;
                let mut out = Vec::with_capacity(d.len());
                for i in 0..d.len() {
                    if i % CANCEL_CHECK_STRIDE == 0 {
                        check_decode_cancel(decode_cancel)?;
                    }
                    if d.is_null(i) {
                        out.push(None);
                    } else {
                        let k = d.keys().value(i);
                        let idx = usize::try_from(k).map_err(|_| {
                            format!("column {name}: dictionary key {k} is negative")
                        })?;
                        match vals.get(idx) {
                            Some(v) => out.push(*v),
                            None => {
                                return Err(format!(
                                    "column {name}: dictionary key {k} out of bounds \
                                     at row {i} (values len {})",
                                    vals.len()
                                ))
                            }
                        }
                    }
                }
                Ok(out)
            } else {
                Err(format!("column {name} has an unexpected Arrow type"))
            }
        }
        _ => Err(format!("column {name} has an unexpected Arrow type")),
    }
}

fn int_values_from_array(
    arr: &dyn Array,
    name: &str,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<Option<i64>>, String> {
    match arr.data_type() {
        DataType::Int32 => {
            let a = arr
                .as_any()
                .downcast_ref::<Int32Array>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) {
                    None
                } else {
                    Some(a.value(i) as i64)
                });
            }
            Ok(out)
        }
        DataType::Int64 => {
            let a = arr
                .as_any()
                .downcast_ref::<Int64Array>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) { None } else { Some(a.value(i)) });
            }
            Ok(out)
        }
        DataType::Dictionary(_, _) => {
            // Dictionary-encoded integers: resolve via the values array.
            if let Some(d) = arr.as_any().downcast_ref::<DictionaryArray<Int32Type>>() {
                let v = int_values_from_array(d.values().as_ref(), name, decode_cancel)?;
                let mut out = Vec::with_capacity(d.len());
                for i in 0..d.len() {
                    if i % CANCEL_CHECK_STRIDE == 0 {
                        check_decode_cancel(decode_cancel)?;
                    }
                    if d.is_null(i) {
                        out.push(None);
                    } else {
                        // F-6: mirror the Int64 checked conversion; a
                        // negative key must not wrap to a huge index.
                        let k = d.keys().value(i);
                        if k < 0 {
                            return Err(format!("column {name}: dictionary key {k} is negative"));
                        }
                        match v.get(k as usize) {
                            Some(val) => out.push(*val),
                            None => {
                                return Err(format!(
                                    "column {name}: dictionary key {k} out of bounds \
                                     at row {i} (values len {})",
                                    v.len()
                                ))
                            }
                        }
                    }
                }
                Ok(out)
            } else if let Some(d) = arr.as_any().downcast_ref::<DictionaryArray<Int64Type>>() {
                let v = int_values_from_array(d.values().as_ref(), name, decode_cancel)?;
                let mut out = Vec::with_capacity(d.len());
                for i in 0..d.len() {
                    if i % CANCEL_CHECK_STRIDE == 0 {
                        check_decode_cancel(decode_cancel)?;
                    }
                    if d.is_null(i) {
                        out.push(None);
                    } else {
                        let k = d.keys().value(i);
                        let idx = usize::try_from(k).map_err(|_| {
                            format!("column {name}: dictionary key {k} is negative")
                        })?;
                        match v.get(idx) {
                            Some(val) => out.push(*val),
                            None => {
                                return Err(format!(
                                    "column {name}: dictionary key {k} out of bounds \
                                     at row {i} (values len {})",
                                    v.len()
                                ))
                            }
                        }
                    }
                }
                Ok(out)
            } else {
                Err(format!("column {name} has an unexpected Arrow type"))
            }
        }
        _ => Err(format!("column {name} has an unexpected Arrow type")),
    }
}

fn int_values(
    batch: &RecordBatch,
    name: &str,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<Option<i64>>, String> {
    check_decode_cancel(decode_cancel)?;
    int_values_from_array(col_array(batch, name)?, name, decode_cancel)
}

fn timestamp_micros_values(
    batch: &RecordBatch,
    name: &str,
    decode_cancel: Option<&AtomicBool>,
) -> Result<Vec<Option<i64>>, String> {
    check_decode_cancel(decode_cancel)?;
    let arr = col_array(batch, name)?;
    let unit = match arr.data_type() {
        DataType::Timestamp(unit, _) => unit,
        _ => return Err(format!("column {name} has an unexpected Arrow type")),
    };
    // Convert to microseconds; sub-microsecond remainders are caught
    // later by micros_to_seconds for nanosecond inputs. Every branch
    // is an explicit loop observing the cancel flag every
    // CANCEL_CHECK_STRIDE rows (F-11).
    match unit {
        arrow_schema::TimeUnit::Second => {
            let a = arr
                .as_any()
                .downcast_ref::<TimestampSecondArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) {
                    None
                } else {
                    Some(
                        a.value(i)
                            .checked_mul(1_000_000)
                            .ok_or_else(|| format!("column {name}: timestamp overflow"))?,
                    )
                });
            }
            Ok(out)
        }
        arrow_schema::TimeUnit::Millisecond => {
            let a = arr
                .as_any()
                .downcast_ref::<TimestampMillisecondArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) {
                    None
                } else {
                    Some(
                        a.value(i)
                            .checked_mul(1_000)
                            .ok_or_else(|| format!("column {name}: timestamp overflow"))?,
                    )
                });
            }
            Ok(out)
        }
        arrow_schema::TimeUnit::Microsecond => {
            let a = arr
                .as_any()
                .downcast_ref::<TimestampMicrosecondArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) { None } else { Some(a.value(i)) });
            }
            Ok(out)
        }
        arrow_schema::TimeUnit::Nanosecond => {
            let a = arr
                .as_any()
                .downcast_ref::<TimestampNanosecondArray>()
                .ok_or_else(|| format!("column {name} has an unexpected Arrow type"))?;
            // Reject any sub-second remainder BEFORE scaling: dividing
            // by 1_000 first would truncate e.g. 2_000_000_500ns to
            // exactly 2_000_000µs and let it pass as a whole second.
            let mut out = Vec::with_capacity(a.len());
            for i in 0..a.len() {
                if i % CANCEL_CHECK_STRIDE == 0 {
                    check_decode_cancel(decode_cancel)?;
                }
                out.push(if a.is_null(i) {
                    None
                } else {
                    let v = a.value(i);
                    if v % 1_000_000_000 != 0 {
                        return Err(format!(
                            "column {name}: timestamp {v}ns is not a whole second; \
                             the event schema is second-precision"
                        ));
                    }
                    Some(v / 1_000)
                });
            }
            Ok(out)
        }
    }
}

fn parse_kind(s: &str) -> Result<EventKind, String> {
    match s {
        "chain_block" => Ok(EventKind::ChainBlock),
        "chain_tx" => Ok(EventKind::ChainTx),
        "chain_log" => Ok(EventKind::ChainLog),
        "price_tick" => Ok(EventKind::PriceTick),
        // Do not echo the warehouse-supplied kind string into the
        // error: it is untrusted, unbounded table content (F-8).
        _other => Err("unknown event kind".to_string()),
    }
}

fn parse_payload<T: serde::de::DeserializeOwned>(payload: &str, kind: &str) -> Result<T, String> {
    // Config-free scrub (F-3): do not embed the serde error — it can
    // echo payload_json content (e.g. invalid-type string values),
    // and this public path has no config to redact credentials with.
    // `kind` is already validated by parse_kind at the call site.
    serde_json::from_str(payload)
        .map_err(|_| format!("payload_json for kind {kind}: invalid payload"))
}

/// Iceberg timestamps are microseconds; the event schema's timestamps
/// are whole unix seconds (the seeding loader wrote second-precision
/// values). A non-zero microsecond remainder would mean the table holds
/// precision the event schema cannot represent — that is an error, not
/// a rounding opportunity.
fn micros_to_seconds(micros: i64, field: &str) -> Result<i64, String> {
    // F-7: event timestamps are unix seconds >= 0 (as snapshot_id);
    // a negative whole-second value must not be emitted.
    if micros < 0 {
        return Err(format!(
            "{field}: timestamp {micros}µs is negative; \
             event timestamps are unix seconds >= 0"
        ));
    }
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

    fn test_config(deadline_secs: u64) -> IcebergReplayConfig {
        IcebergReplayConfig {
            rest_uri: "http://127.0.0.1:18184".to_string(),
            warehouse: "s3://warehouse/".to_string(),
            s3_endpoint: "http://127.0.0.1:19000".to_string(),
            s3_access_key_id: "AKIDEXAMPLE".to_string(),
            s3_secret_access_key: "s3cr3t+key/=".to_string(),
            s3_region: "us-east-1".to_string(),
            max_events: 100,
            deadline_secs,
        }
    }

    #[test]
    fn endpoint_validation_uses_parsed_host() {
        for ok in [
            "http://127.0.0.1:19000",
            "http://127.0.0.5/",
            "http://localhost:18184",
            "http://[::1]:9000/",
            "http://100.64.0.1/",
            "http://100.127.255.254/",
            "https://evil.com/",
            "https://s3.amazonaws.com/",
        ] {
            assert!(validate_endpoint("TEST", ok).is_ok(), "expected ok: {ok}");
        }
        for bad in [
            "http://evil.com#@127.0.0.1/",
            "http://evil.com\\@127.0.0.1/",
            "http://127.evil.com/",
            "http://localhost.evil.com/",
            "http://100.128.0.1/",
            "http://100.63.0.1/",
            "http://100.064.0.1/",
            "http://8.8.8.8/",
            "http://[::2]/",
            "ftp://127.0.0.1/",
            "127.0.0.1:19000",
            "http://",
        ] {
            assert!(
                validate_endpoint("TEST", bad).is_err(),
                "expected err: {bad}"
            );
        }
    }

    #[test]
    fn deadline_and_timeout_caps_and_env_parsing() {
        assert_eq!(parse_deadline_secs("300"), Ok(300));
        assert_eq!(parse_deadline_secs("86400"), Ok(MAX_REPLAY_TIMEOUT_SECS));
        assert!(parse_deadline_secs("0").is_err());
        assert!(parse_deadline_secs("86401").is_err());
        assert!(parse_deadline_secs(&u64::MAX.to_string()).is_err());
        assert!(parse_deadline_secs("abc").is_err());
        assert_eq!(
            parse_operation_timeout_secs("120"),
            Ok(Duration::from_secs(120))
        );
        assert!(parse_operation_timeout_secs("0").is_err());
        assert!(parse_operation_timeout_secs("86401").is_err());
        assert!(parse_operation_timeout_secs(&u64::MAX.to_string()).is_err());
        assert_eq!(parse_max_events("42"), Ok(42));
        assert!(parse_max_events("0").is_err());
        assert!(parse_max_events("abc").is_err());
        assert!(test_config(300).validate().is_ok());
        assert!(test_config(0).validate().is_err());
        assert!(test_config(MAX_REPLAY_TIMEOUT_SECS + 1).validate().is_err());
        assert!(test_config(u64::MAX).validate().is_err());
    }

    #[test]
    fn round2_regressions() {
        // F-3: empty credentials fail validation.
        let mut cfg = test_config(300);
        cfg.s3_access_key_id = String::new();
        assert!(cfg.validate().is_err());
        cfg = test_config(300);
        cfg.s3_secret_access_key = String::new();
        assert!(cfg.validate().is_err());
        // F-6: max_events upper bound in parse and validate.
        assert_eq!(
            parse_max_events(&MAX_MAX_EVENTS.to_string()),
            Ok(MAX_MAX_EVENTS)
        );
        assert!(parse_max_events(&(MAX_MAX_EVENTS + 1).to_string()).is_err());
        assert!(parse_max_events(&usize::MAX.to_string()).is_err());
        let mut cfg = test_config(300);
        cfg.max_events = MAX_MAX_EVENTS + 1;
        assert!(cfg.validate().is_err());
        cfg.max_events = usize::MAX;
        assert!(cfg.validate().is_err());
        // F-5: empty/non-Unicode bound env vars are errors, unset is None.
        assert_eq!(
            resolve_bound_env("X", Err(std::env::VarError::NotPresent)),
            Ok(None)
        );
        assert_eq!(
            resolve_bound_env("X", Ok("42".to_string())),
            Ok(Some("42".to_string()))
        );
        assert!(resolve_bound_env("X", Ok(String::new())).is_err());
        #[cfg(unix)]
        {
            use std::os::unix::ffi::OsStringExt;
            let bad = std::ffi::OsString::from_vec(vec![0xff]);
            assert!(resolve_bound_env("X", Err(std::env::VarError::NotUnicode(bad))).is_err());
        }
        // F-7: percent-encoded dot segments are rejected.
        for bad in [
            "s3://warehouse/%2e%2e/etc",
            "s3://warehouse/.%2e",
            "s3://warehouse/%2e.",
            "s3://warehouse/a/%2E%2E/b",
            "s3://warehouse/%252e%252e",
            "s3://warehouse/%2e",
        ] {
            assert!(validate_warehouse(bad).is_err(), "expected err: {bad}");
        }
        assert!(validate_warehouse("s3://warehouse/a%20b").is_ok());
    }

    #[tokio::test]
    async fn load_inside_runtime_returns_err_not_panic() {
        let e = load_events_at_snapshot(&test_config(300), 1).unwrap_err();
        assert!(e.contains("outside a Tokio runtime"), "{e}");
    }

    #[test]
    fn secrets_are_redacted_from_debug_and_errors() {
        let cfg = test_config(300);
        let dbg = format!("{cfg:?}");
        assert!(!dbg.contains("s3cr3t+key/="), "{dbg}");
        assert!(!dbg.contains("AKIDEXAMPLE"), "{dbg}");
        assert!(dbg.contains("<redacted>"));
        let scrubbed = redact_secrets(
            &cfg,
            "leaked s3cr3t+key/= and s3cr3t%2Bkey%2F%3D and s3cr3t%2bkey%2f%3d AKIDEXAMPLE"
                .to_string(),
        );
        assert!(!scrubbed.contains("s3cr3t"), "{scrubbed}");
        assert!(!scrubbed.contains("AKIDEXAMPLE"), "{scrubbed}");
    }

    fn batch_from_cols(cols: Vec<ArrayRef>) -> RecordBatch {
        let names = [
            "schema_version",
            "event_id",
            "kind",
            "source",
            "instrument",
            "chain",
            "event_ts",
            "ingest_ts",
            "confidence_bps",
            "payload_json",
        ];
        let schema = ArrowSchema::new(
            names
                .iter()
                .zip(&cols)
                .map(|(n, c)| Field::new(*n, c.data_type().clone(), true))
                .collect::<Vec<_>>(),
        );
        RecordBatch::try_new(StdArc::new(schema), cols).expect("batch")
    }

    fn base_cols() -> Vec<ArrayRef> {
        vec![
            StdArc::new(Int32Array::from(vec![1])),
            StdArc::new(StringArray::from(vec!["e1"])),
            StdArc::new(StringArray::from(vec!["price_tick"])),
            StdArc::new(StringArray::from(vec!["dia"])),
            StdArc::new(StringArray::from(vec!["PLUME"])),
            StdArc::new(StringArray::from(vec!["ethereum"])),
            StdArc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
            StdArc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
            StdArc::new(Int32Array::from(vec![10_000])),
            StdArc::new(StringArray::from(vec![
                r#"{"price":"0.0088","quote":"USD"}"#,
            ])),
        ]
    }

    fn one_row(mutate: impl FnOnce(&mut Vec<ArrayRef>)) -> RecordBatch {
        let mut cols = base_cols();
        mutate(&mut cols);
        batch_from_cols(cols)
    }

    fn dict_array(values: ArrayRef) -> ArrayRef {
        StdArc::new(DictionaryArray::<Int32Type>::new(
            Int32Array::from(vec![0]),
            values,
        ))
    }

    #[test]
    fn compatible_types_reconstruct_and_bad_rows_are_rejected() {
        // LargeUtf8 strings.
        let b = one_row(|c| {
            for i in [1usize, 2, 3, 4, 5, 9] {
                let s = c[i]
                    .as_any()
                    .downcast_ref::<StringArray>()
                    .unwrap()
                    .value(0)
                    .to_string();
                c[i] = StdArc::new(LargeStringArray::from(vec![s]));
            }
        });
        assert_eq!(events_from_batch(&b).expect("large utf8")[0].event_ts, 2);
        // Dictionary-encoded strings and integers.
        let b = one_row(|c| {
            for i in [1usize, 2, 3, 4, 5, 9] {
                let v = StdArc::new(c[i].as_any().downcast_ref::<StringArray>().unwrap().clone());
                c[i] = dict_array(v);
            }
            c[0] = dict_array(StdArc::new(Int32Array::from(vec![1])));
            c[8] = dict_array(StdArc::new(Int32Array::from(vec![10_000])));
        });
        let ev = events_from_batch(&b).expect("dictionary");
        assert_eq!(ev[0].confidence_bps, 10_000);
        assert_eq!(ev[0].price.as_ref().unwrap().price, "0.0088");
        // Int64 integers.
        let b = one_row(|c| {
            c[0] = StdArc::new(Int64Array::from(vec![1]));
            c[8] = StdArc::new(Int64Array::from(vec![9_000]));
        });
        assert_eq!(
            events_from_batch(&b).expect("int64")[0].confidence_bps,
            9_000
        );
        // Second/milli/micro/nanosecond whole-second timestamps.
        let ts_variants: Vec<(ArrayRef, ArrayRef)> = vec![
            (
                StdArc::new(TimestampSecondArray::from(vec![2])),
                StdArc::new(TimestampSecondArray::from(vec![2])),
            ),
            (
                StdArc::new(TimestampMillisecondArray::from(vec![2_000])),
                StdArc::new(TimestampMillisecondArray::from(vec![2_000])),
            ),
            (
                StdArc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
                StdArc::new(TimestampMicrosecondArray::from(vec![2_000_000])),
            ),
            (
                StdArc::new(TimestampNanosecondArray::from(vec![2_000_000_000])),
                StdArc::new(TimestampNanosecondArray::from(vec![2_000_000_000])),
            ),
        ];
        for (e, g) in ts_variants {
            let b = one_row(|c| {
                c[6] = e;
                c[7] = g;
            });
            assert_eq!(
                events_from_batch(&b).expect("timestamp unit")[0].event_ts,
                2
            );
        }
        // Rejections: nanosecond remainders (F-4 regression), sub-second
        // milli/micro, nulls, negatives, over-range confidence, oversized.
        let bad_ns = one_row(|c| {
            c[6] = StdArc::new(TimestampNanosecondArray::from(vec![2_000_000_500]));
        });
        assert!(events_from_batch(&bad_ns).is_err());
        let bad_ns2 = one_row(|c| {
            c[6] = StdArc::new(TimestampNanosecondArray::from(vec![1_500_000_000]));
        });
        assert!(events_from_batch(&bad_ns2).is_err());
        let bad_ms = one_row(|c| {
            c[6] = StdArc::new(TimestampMillisecondArray::from(vec![1_500]));
        });
        assert!(events_from_batch(&bad_ms).is_err());
        let bad_us = one_row(|c| {
            c[6] = StdArc::new(TimestampMicrosecondArray::from(vec![1_500_000]));
        });
        assert!(events_from_batch(&bad_us).is_err());
        assert!(events_from_batch(&one_row(|c| {
            c[1] = StdArc::new(StringArray::from(vec![None::<&str>]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            c[8] = StdArc::new(Int32Array::from(vec![None::<i32>]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            c[8] = StdArc::new(Int32Array::from(vec![-1]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            c[0] = StdArc::new(Int32Array::from(vec![-1]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            c[8] = StdArc::new(Int32Array::from(vec![10_001]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            let p = "x".repeat(MAX_PAYLOAD_JSON_BYTES + 1);
            c[9] = StdArc::new(StringArray::from(vec![p.as_str()]));
        }))
        .is_err());
        assert!(events_from_batch(&one_row(|c| {
            let p = "x".repeat(MAX_ID_STRING_BYTES + 1);
            c[1] = StdArc::new(StringArray::from(vec![p.as_str()]));
        }))
        .is_err());
        // Cooperative decode cancellation (F-6).
        let flag = AtomicBool::new(true);
        assert!(events_from_batch_inner(&sample_batch(), usize::MAX, Some(&flag)).is_err());
    }

    #[test]
    fn round1_regressions() {
        // F-4: Rust-Debug \u{..} escaped secret variants are redacted.
        let cfg = test_config(300);
        let scrubbed = redact_secrets(&cfg, r"leaked s3cr3t\u{2b}key\u{2f}\u{3d}".to_string());
        assert!(!scrubbed.contains("s3cr3t"), "{scrubbed}");
        // F-5: warehouse must be s3://bucket[/prefix] only.
        for ok in ["s3://warehouse/", "s3://warehouse", "s3://my-bucket/a/b"] {
            assert!(validate_warehouse(ok).is_ok(), "expected ok: {ok}");
        }
        for bad in [
            "file:///tmp/x",
            "http://bucket/",
            "https://bucket/",
            "/local/path",
            "s3://",
            "s3://bucket/../etc",
            "s3://user:pass@bucket/",
            "s3://bucket/path?q=1",
            "",
        ] {
            assert!(validate_warehouse(bad).is_err(), "expected err: {bad}");
        }
        assert!(test_config(300).validate().is_ok());
        // F-6: negative Int32 dictionary keys are an explicit error in
        // both string and int dictionary columns. The malicious arrays
        // cannot be built with the safe DictionaryArray constructors
        // (they validate keys, and this crate forbids unsafe code), so
        // those two cases live in the integration test
        // `tests/f6_negative_dict_keys.rs`, which builds them with
        // `new_unchecked` exactly as a crafted Parquet file could
        // present them via a reader's unchecked path.
        // F-7: negative whole-second timestamps are rejected.
        assert!(micros_to_seconds(-1_000_000, "event_ts").is_err());
        let neg_ts = one_row(|c| {
            c[6] = StdArc::new(TimestampMicrosecondArray::from(vec![-2_000_000]));
        });
        assert!(events_from_batch(&neg_ts).is_err());
        let neg_ts2 = one_row(|c| {
            c[7] = StdArc::new(TimestampSecondArray::from(vec![-2]));
        });
        assert!(events_from_batch(&neg_ts2).is_err());
        // F-8: overflow is distinguished from negative.
        let over = one_row(|c| {
            c[0] = StdArc::new(Int64Array::from(vec![i64::from(u32::MAX) + 1]));
        });
        let e = events_from_batch(&over).unwrap_err();
        assert!(e.contains("exceeds u32::MAX"), "{e}");
        assert!(!e.contains("is negative"), "{e}");
    }

    #[test]
    fn round3_regressions() {
        // F-3: parse_payload errors must not echo payload content.
        let b = one_row(|c| {
            c[9] = StdArc::new(StringArray::from(vec!["\"SENTINEL_SECRET_TOKEN\""]));
        });
        let e = events_from_batch(&b).unwrap_err();
        assert!(!e.contains("SENTINEL_SECRET_TOKEN"), "{e}");
        assert!(e.contains("payload_json"), "{e}");
        // F-5: only the crate's SCHEMA_VERSION is accepted.
        for v in [0, 2, 999_999] {
            let b = one_row(|c| {
                c[0] = StdArc::new(Int32Array::from(vec![v]));
            });
            let e = events_from_batch(&b).unwrap_err();
            assert!(e.contains("schema_version"), "{e}");
            assert!(e.contains(&v.to_string()), "{e}");
        }
        assert_eq!(
            events_from_batch(&one_row(|_| {})).expect("v1 ok")[0].schema_version,
            1
        );
    }

    #[test]
    fn f11_cancel_is_observed_before_column_extraction() {
        // A batch whose extraction would fail (no payload_json
        // column): with the cancel flag set, the cancellation error
        // must win — proving the flag is checked before/during
        // extraction (F-11), not only in the per-row loop after all
        // column Vecs are materialised.
        let full = sample_batch();
        let fields: Vec<Field> = full
            .schema()
            .fields()
            .iter()
            .filter(|f| f.name() != "payload_json")
            .map(|f| (**f).clone())
            .collect();
        let columns: Vec<ArrayRef> = (0..full.num_columns())
            .filter(|&i| full.schema().field(i).name() != "payload_json")
            .map(|i| full.column(i).clone())
            .collect();
        let batch = RecordBatch::try_new(StdArc::new(ArrowSchema::new(fields)), columns)
            .expect("batch without payload_json");
        // Without cancellation, extraction itself errors.
        let e = events_from_batch_inner(&batch, usize::MAX, None).unwrap_err();
        assert!(e.contains("payload_json"), "{e}");
        // With the flag set, cancellation is reported instead.
        let flag = AtomicBool::new(true);
        let e = events_from_batch_inner(&batch, usize::MAX, Some(&flag)).unwrap_err();
        assert!(e.contains("cancelled"), "{e}");
    }

    #[test]
    fn f11_in_loop_stride_checks_fire_inside_the_helpers() {
        // Mutation-sensitive coverage for the in-loop checks (F-11):
        // utf8_values and int_values_from_array have no entry check
        // of their own — the ONLY cancellation check on these paths
        // is the stride check inside the materialisation loop. With
        // the flag set and a valid wide array, both must return the
        // cancellation error; deleting the stride checks makes this
        // test fail (both calls would return Ok).
        let rows = CANCEL_CHECK_STRIDE + 16;
        let flag = AtomicBool::new(true);
        let strings = StringArray::from(vec!["x"; rows]);
        let e = utf8_values(&strings, "kind", Some(&flag)).unwrap_err();
        assert!(e.contains("cancelled"), "{e}");
        let ints = Int64Array::from(vec![7i64; rows]);
        let e = int_values_from_array(&ints, "schema_version", Some(&flag)).unwrap_err();
        assert!(e.contains("cancelled"), "{e}");
        // And with the flag unset the same calls succeed.
        let flag = AtomicBool::new(false);
        assert_eq!(
            utf8_values(&strings, "kind", Some(&flag)).unwrap().len(),
            rows
        );
        assert_eq!(
            int_values_from_array(&ints, "schema_version", Some(&flag))
                .unwrap()
                .len(),
            rows
        );
    }

    #[test]
    fn f11_wide_batch_decodes_across_cancel_stride_boundaries() {
        // More rows than CANCEL_CHECK_STRIDE, flag unset: the
        // strided in-loop checks must not disturb a normal decode.
        let rows = CANCEL_CHECK_STRIDE + 904;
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
        let batch = RecordBatch::try_new(
            StdArc::new(schema),
            vec![
                StdArc::new(Int32Array::from(vec![1; rows])),
                StdArc::new(StringArray::from(vec!["dia:ethereum:PLUME:price:0"; rows])),
                StdArc::new(StringArray::from(vec!["price_tick"; rows])),
                StdArc::new(StringArray::from(vec!["dia"; rows])),
                StdArc::new(StringArray::from(vec!["PLUME"; rows])),
                StdArc::new(StringArray::from(vec!["ethereum"; rows])),
                StdArc::new(TimestampMicrosecondArray::from(vec![
                    1_798_111_800_000_000;
                    rows
                ])),
                StdArc::new(TimestampMicrosecondArray::from(vec![
                    1_798_112_000_000_000;
                    rows
                ])),
                StdArc::new(Int32Array::from(vec![10_000; rows])),
                StdArc::new(StringArray::from(vec![
                    r#"{"price":"0.0088","quote":"USD"}"#;
                    rows
                ])),
            ],
        )
        .expect("wide batch");
        let flag = AtomicBool::new(false);
        let events = events_from_batch_inner(&batch, usize::MAX, Some(&flag))
            .expect("wide batch decodes with the flag unset");
        assert_eq!(events.len(), rows);
    }

    #[test]
    fn f3_public_batch_errors_never_echo_warehouse_strings() {
        const SENTINEL: &str = "SENTINEL_SECRET_TOKEN";
        // Column 2 is `kind`, column 9 is `payload_json`.
        let json_string = format!("\"{SENTINEL}\"");
        let wrong_type = format!("{{\"price\":\"1\",\"quote\":{{\"{SENTINEL}\":1}}}}");
        for (col, value) in [(2, SENTINEL), (9, &json_string), (9, &wrong_type)] {
            let b = one_row(|c| c[col] = StdArc::new(StringArray::from(vec![value])));
            for e in [
                events_from_batch(&b).unwrap_err(),
                events_from_batch_capped(&b, 1).unwrap_err(),
            ] {
                assert!(!e.contains(SENTINEL), "{e}");
            }
        }
    }

    #[test]
    fn f4_config_errors_never_echo_the_input() {
        // Mixed case: the URL parser lowercases hosts and schemes, so
        // exact-match redaction alone would miss the echo.
        let mut cfg = test_config(300);
        cfg.s3_secret_access_key = "S3cr3tToken".to_string();
        let bad_endpoints = ["http://S3cr3tToken/", "S3cr3tToken://host/"];
        for (endpoint, warehouse) in bad_endpoints
            .map(|e| (e, "s3://warehouse/"))
            .into_iter()
            .chain([("http://127.0.0.1:19000", "S3cr3tToken://bucket/")])
        {
            cfg.s3_endpoint = endpoint.to_string();
            cfg.warehouse = warehouse.to_string();
            let e = load_events_at_snapshot(&cfg, 1).unwrap_err();
            assert!(!e.to_ascii_lowercase().contains("s3cr3ttoken"), "{e}");
        }
        for e in [
            parse_max_events("S3cr3tToken").unwrap_err(),
            parse_deadline_secs("S3cr3tToken").unwrap_err(),
            parse_operation_timeout_secs("S3cr3tToken").unwrap_err(),
        ] {
            assert!(!e.contains("S3cr3tToken"), "{e}");
        }
    }

    #[test]
    fn f10_metadata_locations_are_held_to_the_configured_bucket() {
        let cfg = test_config(300);
        let factory = Arc::new(ReplayStorageFactory::new(&cfg).expect("factory"));
        let io = iceberg::io::FileIOBuilder::new(factory.clone())
            .with_props(cfg.catalog_props())
            .build();
        assert!(io
            .new_input("s3://warehouse/archive/trading_events/data/a.parquet")
            .is_ok());
        for bad in [
            "file:///etc/passwd",
            "/etc/passwd",
            "memory://warehouse/a",
            "http://evil.example/a",
            "s3://other-bucket/a",
            "s3://user@warehouse/a",
            "s3://warehouse/%2e%2e/a",
        ] {
            assert!(io.new_input(bad).is_err(), "expected err: {bad}");
        }
        let mut props = cfg.catalog_props();
        props.insert("s3.endpoint".to_string(), "http://evil.example".to_string());
        let io = iceberg::io::FileIOBuilder::new(factory)
            .with_props(props)
            .build();
        assert!(io.new_input("s3://warehouse/a").is_err());
    }
}
