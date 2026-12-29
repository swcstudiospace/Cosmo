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

/// Resolve symlinks in the existing part of a path (PR #424
/// findings F-3/F-6): canonicalise the nearest existing ancestor —
/// which resolves every symlink in it — and re-append the
/// not-yet-existing remainder lexically.
fn resolve_existing(path: &Path) -> PathBuf {
    resolve_existing_bounded(path, 0)
}

/// Depth-bounded worker (PR #424 finding F-12): symlink following
/// is capped at the kernel's own 40-hop limit — a symlink cycle
/// degrades to the lexical path instead of recursing to a stack
/// overflow.
fn resolve_existing_bounded(path: &Path, depth: u32) -> PathBuf {
    if depth > 40 {
        return path.to_path_buf();
    }
    let mut rest: Vec<std::ffi::OsString> = Vec::new();
    let mut cur = path.to_path_buf();
    loop {
        // A symlink at `cur` is followed explicitly — including a
        // dangling one, whose target `canonicalize` cannot resolve
        // but whose destination the guard must still see.
        if let Ok(meta) = std::fs::symlink_metadata(&cur) {
            if meta.file_type().is_symlink() {
                if let Ok(target) = std::fs::read_link(&cur) {
                    let joined = if target.is_absolute() {
                        target
                    } else {
                        cur.parent().map(|p| p.join(&target)).unwrap_or(target)
                    };
                    let mut resolved = resolve_existing_bounded(&normalise(&joined), depth + 1);
                    for part in rest.iter().rev() {
                        resolved.push(part);
                    }
                    return resolved;
                }
            }
        }
        match cur.canonicalize() {
            Ok(mut canon) => {
                for part in rest.iter().rev() {
                    canon.push(part);
                }
                return canon;
            }
            Err(_) => match cur.file_name() {
                Some(name) => {
                    rest.push(name.to_os_string());
                    match cur.parent() {
                        Some(parent) if !parent.as_os_str().is_empty() => {
                            cur = parent.to_path_buf();
                        }
                        _ => return path.to_path_buf(),
                    }
                }
                None => return path.to_path_buf(),
            },
        }
    }
}

/// Refuse any archive directory inside the P3 artefact tree. The
/// check runs on the symlink-resolved path, so a symlinked route
/// into the tree is refused exactly like a lexical one (F-3/F-6).
fn guard_archive_dir(dir: &Path) -> Result<PathBuf, String> {
    let resolved = resolve_existing(&normalise(dir));
    let p3 = resolve_existing(&normalise(Path::new(P3_ARTEFACT_TREE)));
    if resolved.starts_with(&p3) {
        return Err(format!(
            "refusing archive dir {}: inside the P3 artefact tree {} (separate path, programme hard line)",
            dir.display(),
            P3_ARTEFACT_TREE
        ));
    }
    Ok(resolved)
}

/// Refuse to write through a symlinked series file (F-6): a planted
/// `polls.jsonl`/`archive.jsonl`/`manifest.json` symlink inside an
/// otherwise-admitted directory would redirect the write.
fn refuse_symlinked_files(dir: &Path) -> Result<(), String> {
    for name in [POLL_LOG_FILE, ARCHIVE_FILE, MANIFEST_FILE] {
        let path = dir.join(name);
        if let Ok(meta) = std::fs::symlink_metadata(&path) {
            if meta.file_type().is_symlink() {
                return Err(format!(
                    "refusing to write through symlinked series file {}",
                    path.display()
                ));
            }
        }
    }
    Ok(())
}

/// The single-writer lock for one archive dir (PR #424 findings
/// F-5/F-9): poll, rebuild and verify all take it, so a rebuild can
/// never read a half-appended log and two writers can never
/// interleave. The lock file carries an ownership token (pid +
/// nanosecond stamp); on drop the file is removed **only** if the
/// token still matches (F-11) — a lock another process recreated
/// after removing ours is theirs, never deleted by our drop.
struct PollLock {
    path: PathBuf,
    token: String,
}

impl PollLock {
    fn acquire(dir: &Path) -> Result<Self, String> {
        use std::io::Write;
        let path = dir.join(".poll.lock");
        let token = format!(
            "{}:{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        );
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
        {
            Ok(mut file) => {
                file.write_all(token.as_bytes())
                    .map_err(|e| format!("write poll lock {}: {e}", path.display()))?;
                Ok(PollLock { path, token })
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Err(format!(
                "another dia_series_ingest process holds {} — single-writer per archive dir; remove the lock only if no such process is running",
                path.display()
            )),
            Err(e) => Err(format!("create poll lock {}: {e}", path.display())),
        }
    }
}

impl Drop for PollLock {
    fn drop(&mut self) {
        if let Ok(content) = std::fs::read_to_string(&self.path) {
            if content == self.token {
                let _ = std::fs::remove_file(&self.path);
            }
        }
    }
}

/// Write a series file without following symlinks (F-13/F-19):
/// the open itself refuses a symlinked target (O_NOFOLLOW on unix),
/// so a link swapped in after any earlier check fails the write
/// instead of redirecting it.
fn write_series_file(path: &Path, contents: &str) -> Result<(), String> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(0o400000); // O_NOFOLLOW
    }
    let mut file = options
        .open(path)
        .map_err(|e| format!("open {}: {e}", path.display()))?;
    file.write_all(contents.as_bytes())
        .map_err(|e| format!("write {}: {e}", path.display()))
}

/// One DIA poll via curl (the estate's transport, as in
/// `build_sample`). Returns (http_status, body); a transport failure
/// is status 0 with the error text as the body, so the poll log
/// records the failure instead of the poll vanishing.
fn poll_dia_once() -> (u32, String) {
    let output = Command::new("curl")
        .args([
            "-s",
            "-m",
            "30",
            // F-8: a quotation is ~300 bytes; refuse absurd bodies
            // at the transport instead of buffering them whole.
            "--max-filesize",
            "1048576",
            "-w",
            "\n%{http_code}",
            DIA_PLUME_URL,
        ])
        .output();
    match output {
        Ok(out) => {
            // F-2: curl's exit status governs. A transfer that timed
            // out or truncated mid-body can still print http_code
            // 200 — recording that as a 200 poll would poison the
            // log with an unparseable "success". Any non-zero exit
            // is a failed poll (status 0, error text as payload).
            if !out.status.success() {
                return (
                    0,
                    format!(
                        "curl exit {}: {}",
                        out.status.code().unwrap_or(-1),
                        String::from_utf8_lossy(&out.stderr).trim()
                    ),
                );
            }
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
    // Re-guard after creation (the created path now resolves
    // fully), take the single-writer lock, and run the symlinked-
    // file check UNDER the lock (F-14), before writing anything.
    let dir = guard_archive_dir(&dir)?;
    let _lock = PollLock::acquire(&dir)?;
    refuse_symlinked_files(&dir)?;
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
    // F-9/F-14: hold the single-writer lock for the whole
    // read/build/write, and run the symlink check under it — a
    // concurrent poll can no longer append mid-read, and the
    // check-to-write window is closed to cooperating processes.
    // Verify stays genuinely read-only (F-22): it creates nothing —
    // it refuses to run while a lock shows a writer is active, and
    // a writer starting mid-verify can only make the comparisons
    // fail loudly, never pass silently.
    let _lock = if write {
        let lock = PollLock::acquire(&dir)?;
        refuse_symlinked_files(&dir)?;
        Some(lock)
    } else {
        if dir.join(".poll.lock").exists() {
            return Err(
                "a dia_series_ingest writer holds this archive dir's lock; verify during a write is refused"
                    .to_string(),
            );
        }
        None
    };
    let records = read_poll_log(&dir.join(POLL_LOG_FILE))?;
    let (bytes, manifest, build) = rebuild_series(&records)?;
    let manifest_json =
        serde_json::to_string_pretty(&manifest).map_err(|e| format!("manifest serialise: {e}"))?;
    if write {
        write_series_file(&dir.join(ARCHIVE_FILE), &bytes)?;
        write_series_file(&dir.join(MANIFEST_FILE), &format!("{manifest_json}\n"))?;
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
        // F-1: compare the FULL manifest, not just count + hash —
        // a disk manifest with tampered completeness/verified/dq
        // metadata must not pass by matching on two fields.
        if disk_manifest != manifest {
            return Err(
                "on-disk manifest differs from a fresh rebuild of the poll log (full-manifest comparison)"
                    .to_string(),
            );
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

    #[cfg(unix)]
    #[test]
    fn symlinked_route_into_p3_is_refused() {
        // F-3/F-6: a symlink whose target is the P3 tree must be
        // refused by the resolved-path guard, not admitted lexically.
        let base =
            std::env::temp_dir().join(format!("dia-series-link-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        let link = base.join("series");
        std::os::unix::fs::symlink(P3_ARTEFACT_TREE, &link).unwrap();
        let err = guard_archive_dir(&link).unwrap_err();
        assert!(err.contains("P3 artefact tree"), "{err}");
        let _ = std::fs::remove_dir_all(&base);
    }

    #[cfg(unix)]
    #[test]
    fn symlink_cycle_degrades_instead_of_overflowing() {
        // F-12: a -> b -> a cycle must terminate (bounded depth).
        let base =
            std::env::temp_dir().join(format!("dia-series-cycle-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        std::os::unix::fs::symlink(base.join("b"), base.join("a")).unwrap();
        std::os::unix::fs::symlink(base.join("a"), base.join("b")).unwrap();
        let _ = guard_archive_dir(&base.join("a"));
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn poll_lock_is_exclusive_and_token_owned() {
        // F-5/F-11: a second acquire fails while held; drop removes
        // only a lock whose token is still ours.
        let dir = std::env::temp_dir().join(format!("dia-series-lock-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        {
            let _lock = PollLock::acquire(&dir).unwrap();
            assert!(PollLock::acquire(&dir).is_err());
        }
        assert!(!dir.join(".poll.lock").exists(), "drop removed our lock");
        {
            // If the lock file's token is replaced mid-hold (another
            // process removed ours and created its own), our drop
            // must NOT delete the foreign lock (F-11).
            let _lock = PollLock::acquire(&dir).unwrap();
            std::fs::write(dir.join(".poll.lock"), "999999:1").unwrap();
        }
        assert!(
            dir.join(".poll.lock").exists(),
            "drop left the foreign lock in place"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn symlinked_series_file_is_refused() {
        let dir =
            std::env::temp_dir().join(format!("dia-series-file-link-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::os::unix::fs::symlink("/etc/hostname", dir.join(POLL_LOG_FILE)).unwrap();
        let err = refuse_symlinked_files(&dir).unwrap_err();
        assert!(err.contains("symlinked series file"), "{err}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
