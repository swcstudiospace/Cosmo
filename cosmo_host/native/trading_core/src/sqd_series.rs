//! SQD Portal series materialisation + Portal health check
//! (Cosmo Trading Revival, Wave 2 unit A2).
//!
//! Two pieces, both pure over recorded payloads (all network IO lives
//! in the `sqd_series` binary, mirroring the crate's adapter split):
//!
//! 1. **Series materialisation.** [`build_series`] parses a recorded
//!    SQD `/stream` payload through [`SqdPortalAdapter`], builds the
//!    canonical archive (see [`crate::archive`]) with a completeness
//!    attestation measured against the *requested* block range, and
//!    computes a [`ContinuityReport`] in which every missing block in
//!    the requested range is named as an explicit gap range — gaps are
//!    recorded, never smoothed over, interpolated or silently
//!    dropped. [`write_series`] persists archive + manifest + a
//!    provenance-carrying series receipt.
//!
//! 2. **Portal health check.** [`portal_health_check_step`] is the
//!    session health-check step for the SQD Portal yield: a yield of
//!    **zero events halts loudly** — the step returns a
//!    [`PortalHaltReceipt`] as an error and the driving binary prints
//!    a `HALT` line to stderr and exits non-zero. A silent zero is
//!    the failure mode this kills: in the P3 paper run (sessions 1–2,
//!    2026-12-29/30) the SQD "warm-up" fetched only the Portal `/head`
//!    endpoint — whose body is `{number, hash}` and carries no block
//!    batches at all — and entered the session with a hard-coded empty
//!    event list, so the recorded "0 events" was a property of the
//!    subscription *shape*, not of warm-up timing or of the Portal
//!    rate limit (the `/head` calls answered HTTP 200; the rate limit
//!    is real on `/stream` — HTTP 529 `rate_limit_error` — but is
//!    retry-recoverable and was never on the warm-up path). See the
//!    A2 record in the revival programme folder for the probe
//!    evidence.
//!
//! Scope guard: this module and its binary are built and proven in
//! shadow. Nothing here is wired into the live P3 session path, the
//! deployed P3 binary or the P3 crons; live wiring is a
//! post-window/P4 matter.
//!
//! Paper only: archive data work. No trading action, no keys.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::archive::{build_archive_with_completeness, sha256_hex, Manifest, SourceCompleteness};
use crate::event::{EventKind, MarketEvent};
use crate::source::{SourceAdapter, SqdPortalAdapter};

/// The SQD Portal dataset this series materialises.
pub const SQD_DATASET: &str = "plume-mainnet";
/// The Portal base URL the series binary fetches from.
pub const SQD_PORTAL_BASE: &str = "https://portal.sqd.dev/datasets/plume-mainnet";

// ------------------------------------------------------------- continuity

/// One inclusive range of missing block numbers inside the requested
/// series range. Gaps are named, never smoothed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct GapRange {
    pub from_block: u64,
    pub to_block: u64,
}

impl GapRange {
    /// Number of missing blocks in this gap. An inverted range
    /// (`from_block > to_block`) is empty and reports 0 — checked
    /// arithmetic, never a wrap or a panic (review F-3/F-13).
    pub fn len(&self) -> u64 {
        self.to_block
            .checked_sub(self.from_block)
            .map(|d| d.saturating_add(1))
            .unwrap_or(0)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// Continuity of one materialised series over its requested range:
/// which blocks are present, which are missing (named as gaps), and
/// how many events the present blocks carried.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ContinuityReport {
    pub source: String,
    pub chain: String,
    pub requested_from_block: u64,
    pub requested_to_block: u64,
    /// Blocks in the requested range (`to - from + 1`).
    pub blocks_expected: usize,
    /// Distinct block numbers actually present in the series.
    pub blocks_present: usize,
    /// `chain_block` events beyond the first for a block number —
    /// duplicates are counted here, never merged silently.
    pub duplicate_blocks: usize,
    /// Total events (blocks + transactions + logs) in the series.
    pub events: usize,
    /// Missing blocks, as named inclusive ranges, in order.
    pub gaps: Vec<GapRange>,
    pub first_block_ts: Option<i64>,
    pub last_block_ts: Option<i64>,
}

impl ContinuityReport {
    /// True only when every requested block is present exactly once.
    pub fn is_continuous(&self) -> bool {
        self.gaps.is_empty()
            && self.blocks_present == self.blocks_expected
            && self.duplicate_blocks == 0
    }

    /// Total missing blocks across all named gaps.
    pub fn missing_blocks(&self) -> usize {
        self.gaps.iter().map(|g| g.len() as usize).sum()
    }
}

/// Compute the continuity report for an event set over the requested
/// inclusive block range. Only `sqd_portal` chain-block events count
/// toward presence; out-of-range blocks are ignored here (the caller
/// requests exactly the range it materialises).
pub fn continuity_report(
    events: &[MarketEvent],
    requested_from_block: u64,
    requested_to_block: u64,
) -> ContinuityReport {
    let blocks: Vec<&MarketEvent> = events
        .iter()
        .filter(|e| e.source == "sqd_portal" && e.kind == EventKind::ChainBlock)
        .collect();
    let present: BTreeSet<u64> = blocks
        .iter()
        .filter_map(|e| e.block_number())
        .filter(|n| (requested_from_block..=requested_to_block).contains(n))
        .collect();
    let in_range_block_events = blocks
        .iter()
        .filter_map(|e| e.block_number())
        .filter(|n| (requested_from_block..=requested_to_block).contains(n))
        .count();
    let duplicate_blocks = in_range_block_events.saturating_sub(present.len());

    // Gaps are derived from the sorted present set, never by
    // iterating every block number in the range: the cost is
    // O(present), so an extreme requested range cannot hang the
    // report (review F-4/F-14). An inverted range contains no
    // blocks, so `present` is empty and there is nothing to walk.
    let mut gaps = Vec::new();
    if requested_from_block <= requested_to_block {
        let mut cursor = requested_from_block;
        for &n in &present {
            if n > cursor {
                gaps.push(GapRange {
                    from_block: cursor,
                    to_block: n - 1,
                });
            }
            match n.checked_add(1) {
                Some(next) => cursor = next,
                None => {
                    cursor = n;
                    break;
                }
            }
        }
        if cursor <= requested_to_block
            && present
                .iter()
                .next_back()
                .map(|&last| last < requested_to_block)
                .unwrap_or(true)
        {
            gaps.push(GapRange {
                from_block: cursor,
                to_block: requested_to_block,
            });
        }
    }
    // Block count of the requested range, computed in u128 so a
    // range ending at u64::MAX cannot overflow (review F-4).
    let blocks_expected = if requested_to_block < requested_from_block {
        0
    } else {
        let n = requested_to_block as u128 - requested_from_block as u128 + 1;
        n.min(usize::MAX as u128) as usize
    };

    let block_ts: Vec<i64> = blocks
        .iter()
        .filter(|e| {
            e.block_number()
                .map(|n| present.contains(&n))
                .unwrap_or(false)
        })
        .map(|e| e.event_ts)
        .collect();

    ContinuityReport {
        source: "sqd_portal".to_string(),
        chain: SQD_DATASET.to_string(),
        requested_from_block,
        requested_to_block,
        blocks_expected,
        blocks_present: present.len(),
        duplicate_blocks,
        events: events.len(),
        gaps,
        first_block_ts: block_ts.iter().min().copied(),
        last_block_ts: block_ts.iter().max().copied(),
    }
}

// ------------------------------------------------------- series building

/// Provenance carried by every materialised series: where the bytes
/// came from, when they were fetched, what the Portal head was at
/// fetch time, and the hash of the raw stream payload they were
/// parsed from. (Origin *authenticity* is not claimed — the payloads
/// are unsigned; see the trust boundary in [`crate::archive`].)
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SeriesProvenance {
    pub source: String,
    pub dataset: String,
    pub portal_base: String,
    /// Unix seconds when the stream payload was fetched.
    pub fetched_at_unix: i64,
    /// Ingest stamp applied to every event (the fetch time recorded
    /// with the payload, so a rebuild reproduces identical bytes).
    pub ingest_ts: i64,
    /// Portal head block number observed at fetch time, when known.
    pub head_at_fetch: Option<u64>,
    /// SHA-256 of the raw `/stream` payload bytes.
    pub stream_sha256: String,
}

/// A materialised SQD series: canonical archive bytes + manifest +
/// continuity + provenance.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SqdSeries {
    pub archive_bytes: String,
    pub manifest: Manifest,
    pub continuity: ContinuityReport,
    pub provenance: SeriesProvenance,
}

/// The receipt written next to a materialised series on disk: the
/// series' identity, provenance, continuity and archive hash in one
/// record, so a consumer (A3 shadow sessions, B2 backtests) can
/// verify what it is reading without re-deriving anything.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SeriesReceipt {
    pub series_kind: String,
    pub archive_file: String,
    pub manifest_file: String,
    pub archive_sha256: String,
    pub manifest_verified: bool,
    pub continuity: ContinuityReport,
    pub provenance: SeriesProvenance,
}

/// Build a series from a recorded SQD `/stream` payload.
///
/// Errors — never a silent empty series — when the payload parses to
/// zero events: a zero-event materialisation is exactly the failure
/// mode the health check exists to halt on, so it cannot be built
/// here either. Parse errors from the adapter propagate unchanged.
pub fn build_series(
    raw_stream: &str,
    ingest_ts: i64,
    requested_from_block: u64,
    requested_to_block: u64,
    fetched_at_unix: i64,
    head_at_fetch: Option<u64>,
) -> Result<SqdSeries, String> {
    if requested_to_block < requested_from_block {
        return Err(format!(
            "sqd series: requested range {requested_from_block}..={requested_to_block} is inverted"
        ));
    }
    // Bound the materialisation: a series is an archive range a
    // session or backtest will actually replay, and an unbounded
    // range is a caller error, not a fetch plan (review F-4).
    const MAX_SERIES_BLOCKS: u128 = 10_000_000;
    if requested_to_block as u128 - requested_from_block as u128 + 1 > MAX_SERIES_BLOCKS {
        return Err(format!(
            "sqd series: requested range {requested_from_block}..={requested_to_block} exceeds \
             the {MAX_SERIES_BLOCKS}-block materialisation bound"
        ));
    }
    let events = SqdPortalAdapter.parse(raw_stream, ingest_ts)?;
    if events.is_empty() {
        return Err(
            "sqd series: HALT zero-event yield — the stream payload parsed to 0 events; \
             refusing to materialise an empty series"
                .to_string(),
        );
    }
    let continuity = continuity_report(&events, requested_from_block, requested_to_block);
    let completeness = vec![SourceCompleteness {
        source: "sqd_portal".to_string(),
        expected: Some(continuity.blocks_expected),
        received: continuity.blocks_present,
        complete: continuity.is_continuous(),
        detail: format!(
            "stream range {requested_from_block}..={requested_to_block}: {} of {} blocks \
             present, {} missing in {} named gap(s), {} duplicate block(s)",
            continuity.blocks_present,
            continuity.blocks_expected,
            continuity.missing_blocks(),
            continuity.gaps.len(),
            continuity.duplicate_blocks,
        ),
        events: 0, // stamped by the archive builder from the event set
    }];
    let (archive_bytes, manifest) = build_archive_with_completeness(events, completeness);
    Ok(SqdSeries {
        archive_bytes,
        manifest,
        continuity,
        provenance: SeriesProvenance {
            source: "sqd_portal".to_string(),
            dataset: SQD_DATASET.to_string(),
            portal_base: SQD_PORTAL_BASE.to_string(),
            fetched_at_unix,
            ingest_ts,
            head_at_fetch,
            stream_sha256: sha256_hex(raw_stream),
        },
    })
}

/// Write a series to `dir` as `archive.jsonl` + `manifest.json` +
/// `series.json` (the [`SeriesReceipt`]). Returns the receipt.
pub fn write_series(dir: &Path, series: &SqdSeries) -> Result<SeriesReceipt, String> {
    std::fs::create_dir_all(dir)
        .map_err(|e| format!("sqd series: cannot create {}: {e}", dir.display()))?;
    std::fs::write(dir.join("archive.jsonl"), &series.archive_bytes)
        .map_err(|e| format!("sqd series: cannot write archive.jsonl: {e}"))?;
    let manifest_json = serde_json::to_string_pretty(&series.manifest)
        .map_err(|e| format!("sqd series: manifest serialisation: {e}"))?;
    std::fs::write(dir.join("manifest.json"), manifest_json)
        .map_err(|e| format!("sqd series: cannot write manifest.json: {e}"))?;
    let receipt = SeriesReceipt {
        series_kind: "sqd_portal_archive_series".to_string(),
        archive_file: "archive.jsonl".to_string(),
        manifest_file: "manifest.json".to_string(),
        archive_sha256: series.manifest.sha256.clone(),
        manifest_verified: series.manifest.verified,
        continuity: series.continuity.clone(),
        provenance: series.provenance.clone(),
    };
    let receipt_json = serde_json::to_string_pretty(&receipt)
        .map_err(|e| format!("sqd series: receipt serialisation: {e}"))?;
    std::fs::write(dir.join("series.json"), receipt_json)
        .map_err(|e| format!("sqd series: cannot write series.json: {e}"))?;
    Ok(receipt)
}

/// The on-disk location a series was written to (for receipts/logs).
pub fn series_files(dir: &Path) -> (PathBuf, PathBuf, PathBuf) {
    (
        dir.join("archive.jsonl"),
        dir.join("manifest.json"),
        dir.join("series.json"),
    )
}

// ------------------------------------------------------------ health check

/// The shape of a Portal yield — what was actually asked for.
/// `HeadOnly` is the P3 warm-up shape: a `/head` liveness check whose
/// body (`{number, hash}`) contains no block batches, so its event
/// yield is zero *by construction*, whatever the Portal's state.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PortalYieldShape {
    HeadOnly,
    Stream,
}

/// One observed Portal yield, as a session health check sees it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PortalYieldObservation {
    pub source: String,
    /// HTTP status of the Portal call, when a call was made.
    pub http_status: Option<u32>,
    pub shape: PortalYieldShape,
    /// Events the yield produced for the session/series.
    pub events_received: usize,
    /// Distinct blocks the yield produced.
    pub blocks_received: usize,
    /// Human-readable fetch record (attempts, retries, error bodies).
    pub detail: String,
}

/// The loud halt receipt: a zero-event (or failed) Portal yield is a
/// halt with a receipt, never a silent stop — the same discipline
/// the governor's halts follow.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PortalHaltReceipt {
    pub step: String,
    pub source: String,
    pub reason: String,
    pub http_status: Option<u32>,
    pub shape: PortalYieldShape,
    pub events_received: usize,
    pub blocks_received: usize,
    pub detail: String,
}

impl std::fmt::Display for PortalHaltReceipt {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "HALT portal_health_check: source={} reason={} http={:?} shape={:?} \
             events_received={} blocks_received={} detail={}",
            self.source,
            self.reason,
            self.http_status,
            self.shape,
            self.events_received,
            self.blocks_received,
            self.detail
        )
    }
}

impl std::error::Error for PortalHaltReceipt {}

/// A healthy Portal yield, as passed by the health-check step.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PortalHealthPass {
    pub step: String,
    pub source: String,
    pub http_status: Option<u32>,
    pub shape: PortalYieldShape,
    pub events_received: usize,
    pub blocks_received: usize,
}

/// Classify a Portal `/head` response body into a yield observation.
/// The head body is `{number, hash}` — it carries no batches, so the
/// event yield is zero by construction; this function exists so that
/// fact is *measured from the payload*, not assumed.
pub fn observe_head_payload(body: &str, http_status: Option<u32>) -> PortalYieldObservation {
    let parsed = serde_json::from_str::<serde_json::Value>(body);
    let keys: Vec<String> = match &parsed {
        Ok(v) => v
            .as_object()
            .map(|o| o.keys().cloned().collect())
            .unwrap_or_default(),
        Err(_) => Vec::new(),
    };
    // Measured, not assumed (review F-2): if the body actually
    // carries batch keys, it is not a pure head body — count what it
    // really yields by parsing it as a stream payload, and say so.
    if keys
        .iter()
        .any(|k| matches!(k.as_str(), "header" | "transactions" | "logs"))
    {
        let mut obs = observe_stream_payload(body, 0, http_status, String::new());
        obs.shape = PortalYieldShape::HeadOnly;
        obs.detail = format!(
            "head-classified payload keys={keys:?}: batch keys present, so this is not a \
             pure head body; counted {} events by parsing it as a stream payload",
            obs.events_received
        );
        return obs;
    }
    let detail = match &parsed {
        Ok(v) => {
            let number = v.get("number").and_then(serde_json::Value::as_u64);
            format!(
                "head payload keys={keys:?} number={number:?}: no header/transactions/logs \
                 batches in a head body, so the event yield is 0 by construction"
            )
        }
        Err(e) => format!("head payload unparseable: {e}"),
    };
    PortalYieldObservation {
        source: "sqd_portal".to_string(),
        http_status,
        shape: PortalYieldShape::HeadOnly,
        events_received: 0,
        blocks_received: 0,
        detail,
    }
}

/// Classify a recorded `/stream` payload into a yield observation by
/// parsing it through the SQD adapter. A parse error is itself the
/// observation's detail (and yields zero events, which halts).
pub fn observe_stream_payload(
    raw: &str,
    ingest_ts: i64,
    http_status: Option<u32>,
    detail: String,
) -> PortalYieldObservation {
    match SqdPortalAdapter.parse(raw, ingest_ts) {
        Ok(events) => {
            let blocks = events
                .iter()
                .filter(|e| e.kind == EventKind::ChainBlock)
                .filter_map(|e| e.block_number())
                .collect::<BTreeSet<_>>()
                .len();
            PortalYieldObservation {
                source: "sqd_portal".to_string(),
                http_status,
                shape: PortalYieldShape::Stream,
                events_received: events.len(),
                blocks_received: blocks,
                detail,
            }
        }
        Err(e) => PortalYieldObservation {
            source: "sqd_portal".to_string(),
            http_status,
            shape: PortalYieldShape::Stream,
            events_received: 0,
            blocks_received: 0,
            detail: format!("{detail}; stream parse failed: {e}"),
        },
    }
}

/// The session health-check step for the SQD Portal yield.
///
/// - **Zero events → HALT, loudly.** Whatever the HTTP status and
///   whatever the shape, a yield of zero events returns
///   `Err(PortalHaltReceipt)` and prints a `HALT` line to stderr.
///   This is the P3 failure mode being killed: sessions 1–2 recorded
///   "present warm-up (http 200, 0 events)" and continued silently.
/// - A *known* non-200 HTTP status (`Some(code)`, code ≠ 200) with
///   events is impossible from a real Portal response (error bodies
///   parse to zero events), but is halted on explicitly so the rule
///   does not depend on that. An *unknown* status (`None` — a
///   recorded payload classified offline, e.g. the fixture drill
///   invoked without a status) is not a non-200 response and does
///   not halt a yield that produced events (review F-6/F-11).
/// - Otherwise the yield passes, with its counts receipted.
// The halt receipt IS the error payload by design (a halt is a
// report, carried whole to the caller), so the large-Err lint does
// not apply here.
#[allow(clippy::result_large_err)]
pub fn portal_health_check_step(
    observation: &PortalYieldObservation,
) -> Result<PortalHealthPass, PortalHaltReceipt> {
    let halt = |reason: String| -> PortalHaltReceipt {
        PortalHaltReceipt {
            step: "portal_health_check".to_string(),
            source: observation.source.clone(),
            reason,
            http_status: observation.http_status,
            shape: observation.shape,
            events_received: observation.events_received,
            blocks_received: observation.blocks_received,
            detail: observation.detail.clone(),
        }
    };
    if observation.events_received == 0 {
        let receipt = halt(match observation.shape {
            PortalYieldShape::HeadOnly => {
                "zero_event_yield_head_only_shape: the yield was a /head liveness check, \
                 whose body carries no block batches — 0 events by construction, \
                 independent of warm-up timing or Portal rate limits"
                    .to_string()
            }
            PortalYieldShape::Stream => {
                "zero_event_yield_stream: a /stream yield produced 0 events".to_string()
            }
        });
        eprintln!("{receipt}");
        return Err(receipt);
    }
    if matches!(observation.http_status, Some(code) if code != 200) {
        let receipt = halt(format!(
            "portal_http_not_200: http={:?} with {} events — refusing to treat a \
             non-200 Portal response as a healthy yield",
            observation.http_status, observation.events_received
        ));
        eprintln!("{receipt}");
        return Err(receipt);
    }
    Ok(PortalHealthPass {
        step: "portal_health_check".to_string(),
        source: observation.source.clone(),
        http_status: observation.http_status,
        shape: observation.shape,
        events_received: observation.events_received,
        blocks_received: observation.blocks_received,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const INGEST: i64 = 1_798_000_000;

    fn stream_payload(numbers: &[u64]) -> String {
        let mut out = String::new();
        for (i, n) in numbers.iter().enumerate() {
            let parent = if i == 0 {
                "\"0xparent\"".to_string()
            } else {
                format!("\"0xh{}\"", numbers[i - 1])
            };
            out.push_str(&format!(
                "{{\"header\":{{\"number\":{n},\"hash\":\"0xh{n}\",\"parentHash\":{parent},\"timestamp\":{}}},\"transactions\":[]}}\n",
                INGEST + *n as i64
            ));
        }
        out
    }

    #[test]
    fn continuity_names_gaps_never_smooths() {
        let raw = stream_payload(&[10, 11, 13]);
        let events = SqdPortalAdapter.parse(&raw, INGEST).unwrap();
        let report = continuity_report(&events, 10, 14);
        assert_eq!(report.blocks_expected, 5);
        assert_eq!(report.blocks_present, 3);
        assert_eq!(report.missing_blocks(), 2);
        assert_eq!(
            report.gaps,
            vec![
                GapRange {
                    from_block: 12,
                    to_block: 12
                },
                GapRange {
                    from_block: 14,
                    to_block: 14
                },
            ]
        );
        assert!(!report.is_continuous());
    }

    #[test]
    fn build_series_over_fixture_is_continuous_and_verified() {
        let raw = include_str!("../fixtures/sqd_batch.jsonl");
        let series = build_series(raw, INGEST, 114_380_000, 114_380_002, INGEST, None).unwrap();
        assert!(series.continuity.is_continuous());
        assert_eq!(series.continuity.blocks_present, 3);
        assert_eq!(series.manifest.event_count, series.continuity.events);
        assert!(series.manifest.verified, "manifest: {:?}", series.manifest);
        assert_eq!(series.manifest.sha256, sha256_hex(&series.archive_bytes));
        // A rebuild from the same payload reproduces identical bytes.
        let rebuilt = build_series(raw, INGEST, 114_380_000, 114_380_002, INGEST, None).unwrap();
        assert_eq!(rebuilt.archive_bytes, series.archive_bytes);
        assert_eq!(rebuilt.manifest.sha256, series.manifest.sha256);
    }

    #[test]
    fn build_series_with_a_gap_is_not_verified_and_names_it() {
        let raw = stream_payload(&[10, 12]);
        let series = build_series(&raw, INGEST, 10, 12, INGEST, None).unwrap();
        assert!(!series.manifest.verified);
        assert_eq!(
            series.continuity.gaps,
            vec![GapRange {
                from_block: 11,
                to_block: 11
            }]
        );
        let entry = &series.manifest.completeness[0];
        assert!(!entry.complete);
        assert_eq!(entry.expected, Some(3));
        assert_eq!(entry.received, 2);
    }

    #[test]
    fn build_series_refuses_a_zero_event_payload() {
        let err = build_series("", INGEST, 10, 12, INGEST, None).unwrap_err();
        assert!(err.contains("zero-event"), "{err}");
    }

    #[test]
    fn head_payload_observation_is_zero_by_construction() {
        let obs = observe_head_payload("{\"number\":115576463,\"hash\":\"0x945446bc\"}", Some(200));
        assert_eq!(obs.events_received, 0);
        assert_eq!(obs.shape, PortalYieldShape::HeadOnly);
        assert!(obs.detail.contains("by construction"), "{}", obs.detail);
    }

    /// The fixture drill, as a test: the exact P3 warm-up shape —
    /// HTTP 200, head-only, 0 events — HALTS, with a receipt naming
    /// the shape as the cause. A silent zero is the failure mode.
    #[test]
    fn health_check_halts_loudly_on_the_p3_warm_up_shape() {
        let obs = observe_head_payload("{\"number\":115576463,\"hash\":\"0x945446bc\"}", Some(200));
        let halt = portal_health_check_step(&obs).unwrap_err();
        assert_eq!(halt.step, "portal_health_check");
        assert_eq!(halt.events_received, 0);
        assert_eq!(halt.http_status, Some(200));
        assert!(
            halt.reason.contains("zero_event_yield_head_only_shape"),
            "{}",
            halt.reason
        );
    }

    #[test]
    fn health_check_halts_on_a_zero_event_stream() {
        let obs = observe_stream_payload("", INGEST, Some(200), "empty stream".to_string());
        assert_eq!(obs.events_received, 0);
        let halt = portal_health_check_step(&obs).unwrap_err();
        assert!(
            halt.reason.contains("zero_event_yield_stream"),
            "{}",
            halt.reason
        );
    }

    #[test]
    fn health_check_halts_on_an_overloaded_stream_error_body() {
        // The Portal's rate-limit shape (HTTP 529, rate_limit_error):
        // the adapter errors on the error body, the yield is zero,
        // and the step halts — the limit is named, never absorbed.
        let body = "{\"error\":{\"type\":\"rate_limit_error\",\"code\":\"overloaded\",\
                    \"message\":\"Service is overloaded, please try again later\"}}";
        let obs = observe_stream_payload(body, INGEST, Some(529), "http 529".to_string());
        assert_eq!(obs.events_received, 0);
        let halt = portal_health_check_step(&obs).unwrap_err();
        assert_eq!(halt.http_status, Some(529));
    }

    #[test]
    fn health_check_passes_a_real_stream_yield() {
        let raw = include_str!("../fixtures/sqd_batch.jsonl");
        let obs = observe_stream_payload(raw, INGEST, Some(200), "http 200".to_string());
        assert_eq!(obs.blocks_received, 3);
        assert!(obs.events_received > 3);
        let pass = portal_health_check_step(&obs).unwrap();
        assert_eq!(pass.events_received, obs.events_received);
        assert_eq!(pass.blocks_received, 3);
    }

    #[test]
    fn gap_range_inverted_is_empty_not_wrapped() {
        let gap = GapRange {
            from_block: 12,
            to_block: 11,
        };
        assert_eq!(gap.len(), 0);
        assert!(gap.is_empty());
        let one = GapRange {
            from_block: 12,
            to_block: 12,
        };
        assert_eq!(one.len(), 1);
        assert!(!one.is_empty());
    }

    #[test]
    fn continuity_over_a_huge_range_is_derived_not_iterated() {
        let raw = stream_payload(&[10, 12]);
        let events = SqdPortalAdapter.parse(&raw, INGEST).unwrap();
        let report = continuity_report(&events, 0, u64::MAX);
        assert_eq!(report.blocks_expected, usize::MAX);
        assert_eq!(report.blocks_present, 2);
        assert_eq!(
            report.gaps,
            vec![
                GapRange {
                    from_block: 0,
                    to_block: 9
                },
                GapRange {
                    from_block: 11,
                    to_block: 11
                },
                GapRange {
                    from_block: 13,
                    to_block: u64::MAX
                },
            ]
        );
    }

    #[test]
    fn build_series_rejects_an_unbounded_range() {
        let raw = stream_payload(&[10]);
        let err = build_series(&raw, INGEST, 0, 20_000_000, INGEST, None).unwrap_err();
        assert!(err.contains("materialisation bound"), "{err}");
    }

    #[test]
    fn head_observation_counts_a_body_that_actually_carries_batches() {
        // Review F-2: a head-classified payload with batch keys is
        // measured by parsing, not asserted to be zero.
        let raw = stream_payload(&[10, 11]);
        let first_line = raw.lines().next().unwrap();
        let obs = observe_head_payload(first_line, Some(200));
        assert_eq!(obs.events_received, 1);
        assert_eq!(obs.blocks_received, 1);
        assert!(obs.detail.contains("batch keys present"), "{}", obs.detail);
    }

    #[test]
    fn health_check_passes_a_stream_yield_with_unknown_http_status() {
        // Review F-6/F-11: None means "recorded payload, status not
        // captured" — not a non-200 response.
        let raw = include_str!("../fixtures/sqd_batch.jsonl");
        let obs = observe_stream_payload(raw, INGEST, None, "drill, no status".to_string());
        let pass = portal_health_check_step(&obs).unwrap();
        assert_eq!(pass.http_status, None);
        assert!(pass.events_received > 0);
    }

    #[test]
    fn write_series_round_trips_through_the_archive_reader() {
        let raw = include_str!("../fixtures/sqd_batch.jsonl");
        let series = build_series(raw, INGEST, 114_380_000, 114_380_002, INGEST, None).unwrap();
        let dir = std::env::temp_dir().join(format!("sqd-series-test-{}", std::process::id()));
        let receipt = write_series(&dir, &series).unwrap();
        assert_eq!(receipt.archive_sha256, series.manifest.sha256);
        let bytes = std::fs::read_to_string(dir.join("archive.jsonl")).unwrap();
        let events = crate::archive::read_archive(&bytes).unwrap();
        assert_eq!(events.len(), series.continuity.events);
        crate::archive::verify_archive(&bytes, &series.manifest).unwrap();
        std::fs::remove_dir_all(&dir).ok();
    }
}
