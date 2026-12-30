//! DIA PLUME series ingestion (Cosmo Trading Revival, Wave 2 unit A1).
//!
//! Why this module exists: the paper-session runner consumes **one
//! snapshot per feed** — in P3 session 1 DIA contributed exactly one
//! event, so no session ever evaluated a strategy over a price
//! *series*. DIA is the price source of record (charter §4: live,
//! keyless, `GET /v1/quotation/PLUME`, freshness bound 900s), so the
//! series of record is built here: a polling ingestion that appends
//! every poll — raw payload, ingest timestamp, HTTP status — to a
//! poll log under the paper archive, and a deterministic rebuild that
//! replays the log through the DIA adapter into the canonical
//! archive of [`crate::archive`].
//!
//! Shape of an archive directory:
//! - `polls.jsonl` — the append-only poll log: one [`PollRecord`]
//!   per poll, in poll order. This is the provenance layer: the raw
//!   DIA bytes are preserved verbatim, so the series can always be
//!   re-derived and audited against what the source actually said.
//! - `archive.jsonl` + `manifest.json` — the canonical archive built
//!   from the log by [`rebuild_series`]: one `MarketEvent` per
//!   **distinct** DIA quotation, with the manifest's count + SHA-256
//!   from [`crate::archive`]. Rebuilding the same log reproduces the
//!   identical bytes, count and hash.
//!
//! Distinctness: DIA re-serves the current quotation until it
//! updates (measured 2026-12-30: the quotation `Time` advanced
//! ~every 2 minutes; a 40s-apart re-poll returned the identical
//! quotation). A re-fetch of the same quotation — same source
//! timestamp, price and 24h volume — is the same observation, not a
//! new series point: it is counted in the completeness detail as a
//! re-fetch and contributes no second event (two events for one
//! observation would share an event id and fabricate a denser series
//! than the source published). Every event keeps the ingest
//! timestamp of the poll that **first** observed its quotation.
//!
//! Paper only: this module reads market data and writes an archive.
//! It places no orders, holds no keys and touches no session state.

use std::collections::BTreeSet;
use std::io::Write;
use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::archive::{build_archive_with_completeness, Manifest, SourceCompleteness};
use crate::event::MarketEvent;
use crate::source::{DiaAdapter, SourceAdapter};

/// The DIA quotation route for PLUME — the price source of record
/// (charter §4). Keyless; the only route this ingestion polls.
pub const DIA_PLUME_URL: &str = "https://api.diadata.org/v1/quotation/PLUME";

/// Schema version of the poll-log record. Bump on any field change.
pub const POLL_SCHEMA_VERSION: u32 = 1;

/// Bounds (PR #424 finding F-8): a DIA quotation body is ~300 bytes;
/// a payload beyond this cap is not a quotation, and a log beyond
/// this many records is not a polling window — both are refused
/// rather than buffered whole.
pub const MAX_PAYLOAD_BYTES: usize = 1_048_576;
pub const MAX_POLL_RECORDS: usize = 100_000;

/// Cap on the poll log's total size, checked from file metadata
/// BEFORE the file is read (PR #424 findings F-21/F-25): without a
/// pre-read bound, a planted multi-gigabyte log is buffered whole
/// before the per-record caps can fire. A real window is ~600 polls
/// of ~400 bytes; 64 MiB is generous headroom, not a working limit.
pub const MAX_LOG_BYTES: u64 = 67_108_864;

/// File names inside a series archive directory.
pub const POLL_LOG_FILE: &str = "polls.jsonl";
pub const ARCHIVE_FILE: &str = "archive.jsonl";
pub const MANIFEST_FILE: &str = "manifest.json";

/// One poll of the DIA route, recorded verbatim. The payload is the
/// exact response body; `ingest_ts` is when this component polled
/// (unix seconds), stamped by the caller so a rebuild reproduces the
/// series byte-for-byte — the same envelope discipline as the W1
/// sample builder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PollRecord {
    pub schema_version: u32,
    /// Position in the poll log, 0-based and gap-free. Validated on
    /// read: a reordered or truncated log is an error, never a
    /// silently different series.
    pub seq: u64,
    pub ingest_ts: i64,
    /// HTTP status of the poll (0 when the transport itself failed
    /// before any response — the payload then holds the transport
    /// error text, and the record contributes no event).
    pub http_status: u32,
    /// The route polled. Pinned to [`DIA_PLUME_URL`] on read: a log
    /// that names another route is not a DIA series.
    pub url: String,
    /// The raw response body, verbatim.
    pub payload: String,
}

impl PollRecord {
    /// A record for one poll of the DIA PLUME route.
    pub fn new(seq: u64, ingest_ts: i64, http_status: u32, payload: String) -> Self {
        PollRecord {
            schema_version: POLL_SCHEMA_VERSION,
            seq,
            ingest_ts,
            http_status,
            url: DIA_PLUME_URL.to_string(),
            payload,
        }
    }

    /// The canonical one-line serialisation written to the poll log.
    pub fn to_line(&self) -> Result<String, String> {
        serde_json::to_string(self).map_err(|e| format!("dia series: record serialise: {e}"))
    }
}

/// Parse a whole poll log, validating the envelope discipline:
/// schema version, the pinned DIA route, a gap-free 0-based
/// sequence in file order, non-decreasing ingest timestamps (a poll
/// log is append-only in time; a regression is a doctored or
/// corrupted log, PR #424 finding F-7), and the size bounds of
/// [`MAX_POLL_RECORDS`]/[`MAX_PAYLOAD_BYTES`] (F-8).
///
/// **Trust boundary** (the archive layer's F-13 boundary, restated
/// for this log): these checks prove the log's *internal
/// consistency*. Nothing here is signed, so they do not prove the
/// payloads' origin — origin trust rests on the per-event provenance
/// plus the data-quality gates, and payload signing remains a
/// future wave, exactly as in [`crate::archive`].
pub fn parse_poll_log(text: &str) -> Result<Vec<PollRecord>, String> {
    let mut records: Vec<PollRecord> = Vec::new();
    let mut seen_blank = false;
    for (lineno, line) in text.lines().enumerate() {
        if line.trim().is_empty() {
            // The writer never emits blank lines except the file's
            // trailing newline (PR #424 finding F-15): a record after
            // a blank line is a tampered or truncated log, refused.
            seen_blank = true;
            continue;
        }
        if seen_blank {
            return Err(format!(
                "dia series: poll log line {}: record after a blank line (blank lines are only the trailing newline)",
                lineno + 1
            ));
        }
        if records.len() >= MAX_POLL_RECORDS {
            return Err(format!(
                "dia series: poll log exceeds {MAX_POLL_RECORDS} records (ingestion bound)"
            ));
        }
        let rec: PollRecord = serde_json::from_str(line)
            .map_err(|e| format!("dia series: poll log line {}: {e}", lineno + 1))?;
        if rec.schema_version != POLL_SCHEMA_VERSION {
            return Err(format!(
                "dia series: poll log line {}: schema_version {}, supported {}",
                lineno + 1,
                rec.schema_version,
                POLL_SCHEMA_VERSION
            ));
        }
        if rec.url != DIA_PLUME_URL {
            return Err(format!(
                "dia series: poll log line {}: url {:?} is not the DIA PLUME route",
                lineno + 1,
                rec.url
            ));
        }
        if rec.seq != records.len() as u64 {
            return Err(format!(
                "dia series: poll log line {}: seq {} out of order (expected {})",
                lineno + 1,
                rec.seq,
                records.len()
            ));
        }
        if let Some(prev) = records.last() {
            if rec.ingest_ts < prev.ingest_ts {
                return Err(format!(
                    "dia series: poll log line {}: ingest_ts {} regresses below previous {} (append-only in time)",
                    lineno + 1,
                    rec.ingest_ts,
                    prev.ingest_ts
                ));
            }
        }
        if rec.payload.len() > MAX_PAYLOAD_BYTES {
            return Err(format!(
                "dia series: poll log line {}: payload of {} bytes exceeds the {MAX_PAYLOAD_BYTES}-byte cap",
                lineno + 1,
                rec.payload.len()
            ));
        }
        records.push(rec);
    }
    Ok(records)
}

/// Append one record to the poll log at `path`, creating the file if
/// needed. The record's `seq` must continue the log already on disk —
/// appending out of sequence is refused rather than corrupting the
/// series' provenance.
pub fn append_poll_record(path: &Path, record: &PollRecord) -> Result<(), String> {
    if record.payload.len() > MAX_PAYLOAD_BYTES {
        return Err(format!(
            "dia series: record payload of {} bytes exceeds the {MAX_PAYLOAD_BYTES}-byte cap",
            record.payload.len()
        ));
    }
    // F-20: the incoming record must satisfy the same envelope
    // rules parse_poll_log enforces on read — schema, pinned route,
    // and non-decreasing ingest time against the log's tail — so an
    // invalid record is refused at append, not discovered at rebuild.
    if record.schema_version != POLL_SCHEMA_VERSION {
        return Err(format!(
            "dia series: record schema_version {}, supported {}",
            record.schema_version, POLL_SCHEMA_VERSION
        ));
    }
    if record.url != DIA_PLUME_URL {
        return Err(format!(
            "dia series: record url {:?} is not the DIA PLUME route",
            record.url
        ));
    }
    let existing = if path.exists() {
        read_poll_log(path)?
    } else {
        Vec::new()
    };
    if record.seq != existing.len() as u64 {
        return Err(format!(
            "dia series: append seq {} does not continue the log ({} records present)",
            record.seq,
            existing.len()
        ));
    }
    // F-26: never append a log into unreadability — the record
    // that would cross the read-side cap is refused here, so the
    // log on disk always stays inside what read_poll_log accepts.
    if existing.len() >= MAX_POLL_RECORDS {
        return Err(format!(
            "dia series: log already holds {} records (cap {MAX_POLL_RECORDS}); start a new series directory",
            existing.len()
        ));
    }
    if let Some(prev) = existing.last() {
        if record.ingest_ts < prev.ingest_ts {
            return Err(format!(
                "dia series: append ingest_ts {} regresses below the log tail {} (append-only in time)",
                record.ingest_ts, prev.ingest_ts
            ));
        }
    }
    let mut options = std::fs::OpenOptions::new();
    options.create(true).append(true).read(true);
    // F-13/F-19: never append through a symlink — if the log path
    // has been swapped for a link since any earlier check, the open
    // itself fails (O_NOFOLLOW) instead of following it.
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(0o400000); // O_NOFOLLOW
    }
    let mut file = options
        .open(path)
        .map_err(|e| format!("dia series: open poll log {}: {e}", path.display()))?;
    // F-9: the line and its newline go out in ONE write, so a
    // concurrent reader can never observe a torn final line.
    // F-27: a pre-existing log whose last line has no trailing
    // newline (parseable, but not written by this tool) gets the
    // separator first — the new record never glues onto its tail.
    let mut line = Vec::new();
    if !existing.is_empty() {
        use std::io::{Read, Seek, SeekFrom};
        let mut tail = [0u8; 1];
        let size = file
            .seek(SeekFrom::End(0))
            .map_err(|e| format!("dia series: seek poll log {}: {e}", path.display()))?;
        if size > 0 {
            file.seek(SeekFrom::End(-1))
                .and_then(|_| file.read_exact(&mut tail))
                .map_err(|e| format!("dia series: read poll log tail {}: {e}", path.display()))?;
            file.seek(SeekFrom::End(0))
                .map_err(|e| format!("dia series: seek poll log {}: {e}", path.display()))?;
            if tail[0] != b'\n' {
                line.push(b'\n');
            }
        }
    }
    line.extend_from_slice(record.to_line()?.as_bytes());
    line.push(b'\n');
    file.write_all(&line)
        .map_err(|e| format!("dia series: append poll log {}: {e}", path.display()))?;
    Ok(())
}

/// Read and validate the poll log at `path`. The file's size is
/// checked from its metadata first (F-21/F-25): an oversized log is
/// refused before a single byte is buffered.
pub fn read_poll_log(path: &Path) -> Result<Vec<PollRecord>, String> {
    let meta = std::fs::metadata(path)
        .map_err(|e| format!("dia series: stat poll log {}: {e}", path.display()))?;
    if meta.len() > MAX_LOG_BYTES {
        return Err(format!(
            "dia series: poll log {} is {} bytes, over the {MAX_LOG_BYTES}-byte cap (refused before reading)",
            path.display(),
            meta.len()
        ));
    }
    let text = std::fs::read_to_string(path)
        .map_err(|e| format!("dia series: read poll log {}: {e}", path.display()))?;
    parse_poll_log(&text)
}

/// The outcome of replaying a poll log into series events.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SeriesBuild {
    /// One event per distinct DIA quotation, in first-observation
    /// order (the archive builder applies the canonical order).
    pub events: Vec<MarketEvent>,
    /// Polls recorded in the log.
    pub polls: usize,
    /// Polls that returned HTTP 200 with a parseable quotation.
    pub http_ok: usize,
    /// Polls that failed (non-200, transport error, or an unparseable
    /// 200 body — an error body is a failed poll, never a point).
    pub http_failed: usize,
    /// Successful polls that re-served the previous quotation(s):
    /// counted, but contributing no duplicate event.
    pub refetches: usize,
    /// The completeness attestation for the DIA source, derived from
    /// the log itself (never from an operator note).
    pub completeness: SourceCompleteness,
}

/// Replay a poll log into the series' events. A poll counts as
/// failed — contributing no event and breaking completeness — when
/// it did not return HTTP 200, **or** when its body does not parse
/// as exactly one DIA quotation (PR #424 finding F-2: a transfer
/// truncated mid-body can carry a 200 status; such a record must
/// degrade the attestation, never brick the append-only log or
/// pose as a series point).
pub fn series_events(records: &[PollRecord]) -> Result<SeriesBuild, String> {
    let adapter = DiaAdapter;
    let mut events: Vec<MarketEvent> = Vec::new();
    let mut seen: BTreeSet<(i64, String, Option<String>)> = BTreeSet::new();
    let mut http_ok = 0usize;
    let mut http_failed = 0usize;
    let mut refetches = 0usize;
    for rec in records {
        if rec.http_status != 200 {
            http_failed += 1;
            continue;
        }
        let parsed = match adapter.parse(&rec.payload, rec.ingest_ts) {
            Ok(parsed) if parsed.len() == 1 => parsed,
            _ => {
                http_failed += 1;
                continue;
            }
        };
        http_ok += 1;
        let event = parsed.into_iter().next().expect("len checked above");
        let price = event
            .price
            .as_ref()
            .ok_or("dia series: parsed event carries no price payload")?;
        // Distinctness key (PR #424 finding F-16): it spans every
        // field the normalised event itself carries — source
        // timestamp, price, 24h volume. Payload fields the adapter
        // drops (e.g. DIA's PriceYesterday) never enter the event
        // schema, so two payloads differing only there produce the
        // *same event* and are one observation by construction.
        let key = (
            event.event_ts,
            price.price.clone(),
            price.volume_24h.clone(),
        );
        if !seen.insert(key) {
            refetches += 1;
            continue;
        }
        events.push(event);
    }
    let first_ingest = records.first().map(|r| r.ingest_ts);
    let last_ingest = records.last().map(|r| r.ingest_ts);
    let completeness = SourceCompleteness {
        source: "dia".to_string(),
        // The fetch unit for DIA is the distinct quotation: the
        // series set out to capture every distinct quotation DIA
        // published in the window, and `received` is how many the
        // log holds. A failed poll breaks completeness — the window
        // may have missed a quotation — so the archive cannot claim
        // `verified` over a gap.
        expected: Some(events.len()),
        received: events.len(),
        complete: http_failed == 0 && !records.is_empty(),
        detail: format!(
            "polls={} http_ok={} http_failed={} refetches={} distinct_quotations={} ingest_window={:?}..{:?} route={} note=complete attests every poll in the window succeeded; DIA publishes no quotation sequence number, so capture of every published quotation additionally depends on the poll interval staying below DIA's quotation cadence (measured ~2min, 2026-12-30)",
            records.len(),
            http_ok,
            http_failed,
            refetches,
            events.len(),
            first_ingest,
            last_ingest,
            DIA_PLUME_URL
        ),
        events: events.len(),
    };
    Ok(SeriesBuild {
        events,
        polls: records.len(),
        http_ok,
        http_failed,
        refetches,
        completeness,
    })
}

/// Rebuild the canonical archive from a poll log: replay the log
/// through the DIA adapter and build the archive + manifest with the
/// DIA completeness attestation attached. Deterministic — the same
/// log always yields the same bytes, count and hash.
pub fn rebuild_series(records: &[PollRecord]) -> Result<(String, Manifest, SeriesBuild), String> {
    let build = series_events(records)?;
    let (bytes, manifest) =
        build_archive_with_completeness(build.events.clone(), vec![build.completeness.clone()]);
    Ok((bytes, manifest, build))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn quotation(time: &str, price: &str, volume: &str) -> String {
        format!(
            r#"{{"Address":"0x4C1746A800D224393fE2470C70A35717eD4eA5F1","Blockchain":"Ethereum","Name":"Plume","Price":{price},"PriceYesterday":0.0078,"Source":"diadata.org","Symbol":"PLUME","Time":"{time}","VolumeYesterdayUSD":{volume}}}"#
        )
    }

    fn log_of(records: &[PollRecord]) -> String {
        records
            .iter()
            .map(|r| r.to_line().unwrap())
            .collect::<Vec<_>>()
            .join("\n")
            + "\n"
    }

    #[test]
    fn poll_log_round_trips_and_validates_sequence() {
        let records = vec![
            PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        ];
        let parsed = parse_poll_log(&log_of(&records)).unwrap();
        assert_eq!(parsed, records);

        let mut gap = records.clone();
        gap[1].seq = 7;
        assert!(parse_poll_log(&log_of(&gap))
            .unwrap_err()
            .contains("out of order"));

        let mut foreign = records.clone();
        foreign[0].url = "https://example.invalid/v1/quotation/PLUME".to_string();
        assert!(parse_poll_log(&log_of(&foreign))
            .unwrap_err()
            .contains("not the DIA PLUME route"));
    }

    #[test]
    fn series_dedupes_refetches_and_keeps_first_ingest() {
        // DIA re-serves the same quotation until it updates: polls 0
        // and 1 see the same quotation, poll 2 a new one.
        let records = vec![
            PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                2,
                1_700_000_060,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        ];
        let build = series_events(&records).unwrap();
        assert_eq!(build.polls, 3);
        assert_eq!(build.http_ok, 3);
        assert_eq!(build.http_failed, 0);
        assert_eq!(build.refetches, 1);
        assert_eq!(build.events.len(), 2);
        // The surviving event carries the FIRST poll's ingest_ts.
        assert_eq!(build.events[0].ingest_ts, 1_700_000_000);
        assert_eq!(build.events[0].source, "dia");
        assert_eq!(build.events[0].instrument, "PLUME");
        assert_eq!(build.events[1].ingest_ts, 1_700_000_060);
        assert!(build.completeness.complete);
    }

    #[test]
    fn failed_poll_breaks_completeness_but_not_the_series() {
        let records = vec![
            PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_030,
                0,
                "curl: (28) operation timed out".to_string(),
            ),
            PollRecord::new(
                2,
                1_700_000_060,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        ];
        let build = series_events(&records).unwrap();
        assert_eq!(build.http_failed, 1);
        assert_eq!(build.events.len(), 2);
        assert!(!build.completeness.complete);
    }

    #[test]
    fn unparseable_200_body_is_a_failed_poll_not_a_point() {
        // F-2: a truncated/corrupt 200 body degrades the attestation
        // instead of bricking the log or posing as a point.
        let records = vec![
            PollRecord::new(0, 1_700_000_000, 200, "not json".to_string()),
            PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
        ];
        let build = series_events(&records).unwrap();
        assert_eq!(build.http_ok, 1);
        assert_eq!(build.http_failed, 1);
        assert_eq!(build.events.len(), 1);
        assert!(!build.completeness.complete);
    }

    #[test]
    fn poll_log_rejects_ingest_regression_and_oversize_payload() {
        let backwards = vec![
            PollRecord::new(
                0,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        ];
        assert!(parse_poll_log(&log_of(&backwards))
            .unwrap_err()
            .contains("regresses"));
        let oversize = vec![PollRecord::new(
            0,
            1_700_000_000,
            200,
            "x".repeat(MAX_PAYLOAD_BYTES + 1),
        )];
        assert!(parse_poll_log(&log_of(&oversize))
            .unwrap_err()
            .contains("exceeds"));
    }

    #[test]
    fn poll_log_rejects_record_after_blank_line() {
        let records = [
            PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        ];
        let mut text = records[0].to_line().unwrap();
        text.push_str("\n\n");
        text.push_str(&records[1].to_line().unwrap());
        text.push('\n');
        assert!(parse_poll_log(&text)
            .unwrap_err()
            .contains("after a blank line"));
    }

    #[test]
    fn rebuild_reproduces_identical_count_and_hash() {
        let records = vec![
            PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
            PollRecord::new(
                2,
                1_700_000_060,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
            PollRecord::new(
                3,
                1_700_000_090,
                200,
                quotation("2026-12-30T00:04:00Z", "0.0105", "102"),
            ),
        ];
        let (bytes1, manifest1, _) = rebuild_series(&records).unwrap();
        // Re-read the log from its serialised form and rebuild: the
        // A1 done-state — identical count and hash.
        let reparsed = parse_poll_log(&log_of(&records)).unwrap();
        let (bytes2, manifest2, _) = rebuild_series(&reparsed).unwrap();
        assert_eq!(bytes1, bytes2);
        assert_eq!(manifest1.event_count, 3);
        assert_eq!(manifest1.event_count, manifest2.event_count);
        assert_eq!(manifest1.sha256, manifest2.sha256);
        crate::archive::verify_archive(&bytes1, &manifest1).unwrap();
        assert!(
            manifest1.verified,
            "clean window must verify: {manifest1:?}"
        );
    }

    #[test]
    fn append_refuses_out_of_sequence_records() {
        let dir = std::env::temp_dir().join(format!("dia-series-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(POLL_LOG_FILE);
        let _ = std::fs::remove_file(&path);
        append_poll_record(
            &path,
            &PollRecord::new(
                0,
                1_700_000_000,
                200,
                quotation("2026-12-30T00:00:00Z", "0.01", "100"),
            ),
        )
        .unwrap();
        let err = append_poll_record(
            &path,
            &PollRecord::new(
                5,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        )
        .unwrap_err();
        assert!(err.contains("does not continue the log"), "{err}");
        append_poll_record(
            &path,
            &PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        )
        .unwrap();
        assert_eq!(read_poll_log(&path).unwrap().len(), 2);
        // F-20: the incoming record's own envelope is validated at
        // append — regressed ingest, foreign route, wrong schema.
        let mut bad = PollRecord::new(
            2,
            1_700_000_000,
            200,
            quotation("2026-12-30T00:04:00Z", "0.0105", "102"),
        );
        assert!(append_poll_record(&path, &bad)
            .unwrap_err()
            .contains("regresses"));
        bad.ingest_ts = 1_700_000_060;
        bad.url = "https://example.invalid/".to_string();
        assert!(append_poll_record(&path, &bad)
            .unwrap_err()
            .contains("not the DIA PLUME route"));
        bad.url = DIA_PLUME_URL.to_string();
        bad.schema_version = 99;
        assert!(append_poll_record(&path, &bad)
            .unwrap_err()
            .contains("schema_version"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn append_repairs_missing_trailing_newline() {
        // F-27: a parseable log written without a trailing newline
        // (not by this tool) must not absorb the next record into
        // its last line.
        let dir = std::env::temp_dir().join(format!("dia-series-nolf-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(POLL_LOG_FILE);
        let first = PollRecord::new(
            0,
            1_700_000_000,
            200,
            quotation("2026-12-30T00:00:00Z", "0.01", "100"),
        );
        std::fs::write(&path, first.to_line().unwrap()).unwrap();
        append_poll_record(
            &path,
            &PollRecord::new(
                1,
                1_700_000_030,
                200,
                quotation("2026-12-30T00:02:00Z", "0.011", "101"),
            ),
        )
        .unwrap();
        assert_eq!(read_poll_log(&path).unwrap().len(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn read_poll_log_refuses_oversize_file_before_reading() {
        // F-21/F-25: a sparse file over the cap is refused from its
        // metadata alone — the test never allocates the bytes.
        let dir = std::env::temp_dir().join(format!("dia-series-big-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(POLL_LOG_FILE);
        let file = std::fs::File::create(&path).unwrap();
        file.set_len(MAX_LOG_BYTES + 1).unwrap();
        drop(file);
        assert!(read_poll_log(&path).unwrap_err().contains("over the"));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
