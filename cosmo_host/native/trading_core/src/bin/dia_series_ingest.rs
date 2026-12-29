//! DIA PLUME series ingestion driver (Cosmo Trading Revival, A1).
//!
//! Modes:
//! - `poll <archive_dir> <polls> <interval_secs>` — poll the DIA
//!   PLUME quotation route (keyless, the estate's `curl` transport)
//!   `polls` times, `interval_secs` apart, appending every poll —
//!   raw payload, ingest timestamp, HTTP status — to
//!   `<archive_dir>/polls.jsonl`. Polling continues any log already
//!   present, so a series can be extended window over window.
//! - `rebuild <archive_dir>` — replay the poll log through the DIA
//!   adapter and (re)write the canonical `archive.jsonl` +
//!   `manifest.json`, then verify the written archive against its
//!   manifest. Rebuilding the same log reproduces the identical
//!   event count and SHA-256.
//! - `verify <archive_dir>` — read-only: rebuild in memory and
//!   compare count + hash against the archive on disk.
//!
//! Paper only: data reads only, no keys, no credentials, no trading
//! action. This is a separate path from the P3 paper-session runner:
//! it never reads or writes the P3 artefact tree (refused below),
//! its binary, or its records.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::json;
use trading_core::archive::verify_archive;
use trading_core::dia_series::{
    append_poll_record, read_poll_log, rebuild_series, PollRecord, ARCHIVE_FILE, DIA_PLUME_URL,
    MANIFEST_FILE, POLL_LOG_FILE,
};
use trading_core::source::{DiaAdapter, SourceAdapter};

/// The running P3 window's artefact tree. This ingestion is a
/// separate path and must never write there (programme hard line).
const P3_ARTEFACT_TREE: &str = "/data/administrator/paper-run-2026-12-29";

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Lexically normalise a path (resolving `.`/`..` against the
/// process working directory for relative paths) without touching
/// the filesystem, so the guard below behaves identically whether
/// or not the directory exists yet.
fn normalise(path: &Path) -> PathBuf {
    use std::path::Component;
    let mut out = if path.is_absolute() {
        PathBuf::new()
    } else {
        std::env::current_dir().unwrap_or_default()
    };
    for component in path.components() {
        match component {
            Component::RootDir => out.push("/"),
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(part) => out.push(part),
            Component::Prefix(_) => {}
        }
    }
    out
}

/// Refuse any archive directory inside the P3 artefact tree.
fn guard_archive_dir(dir: &Path) -> Result<PathBuf, String> {
    let normalised = normalise(dir);
    if normalised.starts_with(normalise(Path::new(P3_ARTEFACT_TREE))) {
        return Err(format!(
            "refusing archive dir {}: inside the P3 artefact tree {} (separate path, programme hard line)",
            dir.display(),
            P3_ARTEFACT_TREE
        ));
    }
    Ok(normalised)
}

/// One DIA poll via curl (the estate's transport, as in
/// `build_sample`). Returns (http_status, body); a transport failure
/// is status 0 with the error text as the body, so the poll log
/// records the failure instead of the poll vanishing.
fn poll_dia_once() -> (u32, String) {
    let output = Command::new("curl")
        .args(["-s", "-m", "30", "-w", "\n%{http_code}", DIA_PLUME_URL])
        .output();
    match output {
        Ok(out) => {
            let text = String::from_utf8_lossy(&out.stdout).into_owned();
            match text.rsplit_once('\n') {
                Some((body, code)) => {
                    let status: u32 = code.trim().parse().unwrap_or(0);
                    (status, body.to_string())
                }
                None => (0, text),
            }
        }
        Err(e) => (0, format!("curl spawn: {e}")),
    }
}

fn poll(dir: &Path, polls: u64, interval_secs: u64) -> Result<(), String> {
    if !(1..=600).contains(&polls) {
        return Err(format!("polls must be 1..=600, got {polls}"));
    }
    if !(5..=300).contains(&interval_secs) {
        return Err(format!(
            "interval_secs must be 5..=300, got {interval_secs}"
        ));
    }
    // Guard BEFORE creating anything: a refused path must leave no
    // trace inside the P3 tree.
    let dir = guard_archive_dir(dir)?;
    std::fs::create_dir_all(&dir)
        .map_err(|e| format!("create archive dir {}: {e}", dir.display()))?;
    let log_path = dir.join(POLL_LOG_FILE);
    let start_seq = if log_path.exists() {
        read_poll_log(&log_path)?.len() as u64
    } else {
        0
    };
    for i in 0..polls {
        let seq = start_seq + i;
        let ingest_ts = now_unix();
        let (http_status, body) = poll_dia_once();
        let record = PollRecord::new(seq, ingest_ts, http_status, body);
        append_poll_record(&log_path, &record)?;
        // Human/machine-readable per-poll line: the quotation's own
        // provenance when the poll parsed, the failure otherwise.
        let summary = if http_status == 200 {
            match DiaAdapter.parse(&record.payload, ingest_ts) {
                Ok(events) if events.len() == 1 => {
                    let ev = &events[0];
                    json!({
                        "seq": seq, "ingest_ts": ingest_ts, "http": http_status,
                        "source": ev.source, "instrument": ev.instrument, "chain": ev.chain,
                        "event_ts": ev.event_ts, "confidence_bps": ev.confidence_bps,
                        "price": ev.price.as_ref().map(|p| p.price.clone()),
                        "volume_24h": ev.price.as_ref().and_then(|p| p.volume_24h.clone()),
                    })
                }
                Ok(events) => json!({"seq": seq, "ingest_ts": ingest_ts, "http": http_status,
                    "error": format!("parsed to {} events", events.len())}),
                Err(e) => {
                    json!({"seq": seq, "ingest_ts": ingest_ts, "http": http_status, "error": e})
                }
            }
        } else {
            json!({"seq": seq, "ingest_ts": ingest_ts, "http": http_status, "error": "non-200 poll"})
        };
        println!("{summary}");
        if i + 1 < polls {
            std::thread::sleep(Duration::from_secs(interval_secs));
        }
    }
    Ok(())
}

fn rebuild(dir: &Path, write: bool) -> Result<(), String> {
    let dir = guard_archive_dir(dir)?;
    let records = read_poll_log(&dir.join(POLL_LOG_FILE))?;
    let (bytes, manifest, build) = rebuild_series(&records)?;
    let manifest_json =
        serde_json::to_string_pretty(&manifest).map_err(|e| format!("manifest serialise: {e}"))?;
    if write {
        std::fs::write(dir.join(ARCHIVE_FILE), &bytes)
            .map_err(|e| format!("write archive: {e}"))?;
        std::fs::write(dir.join(MANIFEST_FILE), format!("{manifest_json}\n"))
            .map_err(|e| format!("write manifest: {e}"))?;
        // Verify what was actually written, not just what was built.
        let disk_bytes = std::fs::read_to_string(dir.join(ARCHIVE_FILE))
            .map_err(|e| format!("re-read archive: {e}"))?;
        let disk_manifest: trading_core::archive::Manifest = serde_json::from_str(
            &std::fs::read_to_string(dir.join(MANIFEST_FILE))
                .map_err(|e| format!("re-read manifest: {e}"))?,
        )
        .map_err(|e| format!("manifest parse: {e}"))?;
        verify_archive(&disk_bytes, &disk_manifest)?;
        if disk_bytes != bytes || disk_manifest != manifest {
            return Err("written archive differs from the in-memory rebuild".to_string());
        }
    } else {
        let disk_bytes = std::fs::read_to_string(dir.join(ARCHIVE_FILE))
            .map_err(|e| format!("read archive: {e}"))?;
        let disk_manifest: trading_core::archive::Manifest = serde_json::from_str(
            &std::fs::read_to_string(dir.join(MANIFEST_FILE))
                .map_err(|e| format!("read manifest: {e}"))?,
        )
        .map_err(|e| format!("manifest parse: {e}"))?;
        verify_archive(&disk_bytes, &disk_manifest)?;
        if disk_bytes != bytes {
            return Err(format!(
                "on-disk archive differs from a fresh rebuild of the poll log (disk sha256 {}, rebuilt {})",
                disk_manifest.sha256, manifest.sha256
            ));
        }
        if disk_manifest.event_count != manifest.event_count
            || disk_manifest.sha256 != manifest.sha256
        {
            return Err("on-disk manifest count/hash differ from a fresh rebuild".to_string());
        }
    }
    println!(
        "{}",
        json!({
            "mode": if write { "rebuild" } else { "verify" },
            "archive_dir": dir.display().to_string(),
            "polls": build.polls,
            "http_ok": build.http_ok,
            "http_failed": build.http_failed,
            "refetches": build.refetches,
            "event_count": manifest.event_count,
            "sha256": manifest.sha256,
            "verified": manifest.verified,
            "first_event_ts": manifest.first_event_ts,
            "last_event_ts": manifest.last_event_ts,
            "dq": {
                "stale": manifest.dq.stale,
                "price_disagreement": manifest.dq.price_disagreement,
            },
            "completeness_detail": build.completeness.detail,
        })
    );
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let result = match args.get(1).map(String::as_str) {
        Some("poll") if args.len() == 5 => {
            let polls: Result<u64, String> =
                args[3].parse().map_err(|_| "polls must be a number".to_string());
            let interval: Result<u64, String> = args[4]
                .parse()
                .map_err(|_| "interval_secs must be a number".to_string());
            match (polls, interval) {
                (Ok(p), Ok(i)) => poll(Path::new(&args[2]), p, i),
                (Err(e), _) | (_, Err(e)) => Err(e),
            }
        }
        Some("rebuild") if args.len() == 3 => rebuild(Path::new(&args[2]), true),
        Some("verify") if args.len() == 3 => rebuild(Path::new(&args[2]), false),
        _ => Err(
            "usage: dia_series_ingest poll <archive_dir> <polls> <interval_secs> | rebuild <archive_dir> | verify <archive_dir>"
                .to_string(),
        ),
    };
    if let Err(e) = result {
        eprintln!("dia_series_ingest: {e}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn p3_artefact_tree_is_refused() {
        let err = guard_archive_dir(Path::new(P3_ARTEFACT_TREE)).unwrap_err();
        assert!(err.contains("P3 artefact tree"), "{err}");
        let err = guard_archive_dir(Path::new(
            "/data/administrator/paper-run-2026-12-29/2026-12-30",
        ))
        .unwrap_err();
        assert!(err.contains("P3 artefact tree"), "{err}");
    }

    #[test]
    fn archive_dir_outside_p3_is_admitted() {
        let dir = std::env::temp_dir().join("dia-series-bin-test");
        std::fs::create_dir_all(&dir).unwrap();
        assert!(guard_archive_dir(&dir).is_ok());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
