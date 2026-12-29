//! `sqd_series` binary (Cosmo Trading Revival, Wave 2 unit A2): the
//! operational driver for the SQD Portal archive series and the
//! Portal health-check step. All logic lives in
//! `trading_core::sqd_series`; this binary is IO + exit codes.
//!
//! Subcommands:
//!
//!   sqd_series fetch-materialise <series-dir> [blocks-back]
//!     Fetch the Portal head, then the `/stream` range ending at the
//!     head in 100-block chunks (bounded retries with backoff — the
//!     Portal's public endpoint answers HTTP 529 `rate_limit_error`
//!     intermittently), record the raw payload + fetch record under
//!     <series-dir>/raw/, materialise the series into <series-dir>
//!     (archive.jsonl + manifest.json + series.json), and run the
//!     Portal health-check step over the yield. A zero-event yield
//!     HALTS: exit code 2, a HALT line on stderr, and a halt receipt
//!     at <series-dir>/portal-halt.json.
//!
//!   sqd_series materialise <stream.jsonl> <series-dir> <from> <to> <ingest-ts>
//!     Materialise a recorded stream payload (no network).
//!
//!   sqd_series health-check <payload-file> <head|stream> [http-status]
//!     The fixture-drill vehicle for the health-check step: classify
//!     a recorded payload as a Portal yield and run the step. Exit 0
//!     = healthy (pass receipt on stdout); exit 2 = HALT (halt
//!     receipt on stdout, HALT line on stderr). This is how the P3
//!     warm-up shape (head-only, HTTP 200, 0 events) is proven to
//!     halt loudly without touching the live P3 path.
//!
//! Scope guard: shadow only. This binary is NOT wired into the live
//! P3 session path, the deployed P3 binary or the P3 crons; live
//! wiring is a post-window/P4 matter (A2 record, revival programme).
//!
//! Paper only: data-read against the egress-allowlisted Portal; no
//! trading action, no keys, no subscriptions.

use std::env;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::Duration;

use trading_core::sqd_series::{
    build_series, observe_head_payload, observe_stream_payload, portal_health_check_step,
    write_series, PortalYieldObservation, SQD_PORTAL_BASE,
};

fn now_unix_seconds() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// One curl call returning stdout. The URL goes last, behind `--`,
/// so a URL can never be parsed as curl options (the
/// witness_anchor F-22 discipline).
fn curl_stdout(args: &[&str]) -> Result<String, String> {
    let output = Command::new("curl")
        .args(args)
        .output()
        .map_err(|e| format!("curl spawn: {e}"))?;
    Ok(String::from_utf8_lossy(&output.stdout).to_string())
}

fn curl_head() -> Result<(u64, String), String> {
    let body = curl_stdout(&["-s", "-m", "30", "--", &format!("{SQD_PORTAL_BASE}/head")])?;
    let v: serde_json::Value =
        serde_json::from_str(&body).map_err(|e| format!("sqd head: {e} (body: {body})"))?;
    let number = v
        .get("number")
        .and_then(serde_json::Value::as_u64)
        .ok_or_else(|| format!("sqd head: number missing (body: {body})"))?;
    Ok((number, body))
}

/// Fetch one stream chunk with bounded retries: the Portal's public
/// endpoint is intermittently overloaded (HTTP 529 /
/// `rate_limit_error` bodies, and occasionally an HTTP 200 carrying
/// an error body) — retry with backoff, and record every attempt.
fn fetch_chunk(from: u64, to: u64, attempts_log: &mut Vec<String>) -> Result<String, String> {
    let body = serde_json::json!({
        "type": "evm",
        "fromBlock": from,
        "toBlock": to,
        "fields": {
            "block": {"number": true, "timestamp": true, "hash": true, "parentHash": true},
            "transaction": {"hash": true, "from": true, "to": true, "value": true},
            "log": {"address": true, "topics": true, "logIndex": true, "transactionHash": true}
        },
        "transactions": [{}],
        "logs": [{}],
        "includeAllBlocks": true
    })
    .to_string();
    for attempt in 1..=12u32 {
        // The URL goes last, behind `--`, so it can never be parsed
        // as curl options (the witness_anchor F-22 discipline). The
        // HTTP status is captured via `-w` and split off the body.
        let output = Command::new("curl")
            .args([
                "-s",
                "-m",
                "60",
                "-w",
                "\n%{http_code}",
                "-X",
                "POST",
                "-H",
                "Content-Type: application/json",
                "-d",
                &body,
                "--",
                &format!("{SQD_PORTAL_BASE}/stream"),
            ])
            .output()
            .map_err(|e| format!("curl spawn: {e}"))?;
        let stdout = String::from_utf8_lossy(&output.stdout).to_string();
        let (resp, http) = match stdout.rsplit_once('\n') {
            Some((body, code)) => (body.to_string(), code.trim().parse::<u32>().ok()),
            None => (stdout, None),
        };
        // Success is *validated*, not substring-guessed (review
        // F-5/F-12): HTTP 200, and every non-empty line parses as a
        // JSON object carrying a `header` and no `error` key. A
        // truncated or error body that merely mentions "header"
        // fails validation and is retried, never written to the raw
        // stream.
        if http == Some(200) && chunk_body_valid(&resp) {
            attempts_log.push(format!(
                "chunk {from}..={to}: attempt {attempt}: ok (http 200, {} bytes)",
                resp.len()
            ));
            return Ok(resp);
        }
        attempts_log.push(format!(
            "chunk {from}..={to}: attempt {attempt}: http={http:?} invalid/rate-limited \
             ({} bytes)",
            resp.len()
        ));
        std::thread::sleep(Duration::from_secs(3));
    }
    Err(format!(
        "sqd stream chunk {from}..={to}: no successful attempt in 12 tries"
    ))
}

/// A stream chunk body is valid only if every non-empty line is a
/// JSON object with a `header` object and no top-level `error` key.
fn chunk_body_valid(body: &str) -> bool {
    let mut lines = 0usize;
    for line in body.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        lines += 1;
        let Ok(v) = serde_json::from_str::<serde_json::Value>(line) else {
            return false;
        };
        let Some(obj) = v.as_object() else {
            return false;
        };
        if obj.contains_key("error") || !obj.get("header").map(|h| h.is_object()).unwrap_or(false) {
            return false;
        }
    }
    lines > 0
}

fn fetch_materialise(dir: &Path, blocks_back: u64) -> Result<String, String> {
    let fetched_at = now_unix_seconds();
    let (head, head_body) = curl_head()?;
    let to_block = head;
    let from_block = head.saturating_sub(blocks_back.saturating_sub(1));
    let raw_dir = dir.join("raw");
    std::fs::create_dir_all(&raw_dir).map_err(|e| format!("mkdir {}: {e}", raw_dir.display()))?;
    std::fs::write(raw_dir.join("sqd_head.json"), &head_body)
        .map_err(|e| format!("write head: {e}"))?;

    let mut stream = String::new();
    let mut attempts_log: Vec<String> = Vec::new();
    let mut chunk_start = from_block;
    while chunk_start <= to_block {
        let chunk_end = (chunk_start + 99).min(to_block);
        let resp = fetch_chunk(chunk_start, chunk_end, &mut attempts_log)?;
        stream.push_str(&resp);
        if !resp.ends_with('\n') {
            stream.push('\n');
        }
        match chunk_end.checked_add(1) {
            Some(next) => chunk_start = next,
            None => break,
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    std::fs::write(raw_dir.join("sqd_stream.jsonl"), &stream)
        .map_err(|e| format!("write stream: {e}"))?;
    let fetch_record = serde_json::json!({
        "fetched_by": "sqd_series fetch-materialise",
        "fetched_at_unix": fetched_at,
        "portal_base": SQD_PORTAL_BASE,
        "head_at_fetch": head,
        "from_block": from_block,
        "to_block": to_block,
        "stream_sha256": trading_core::archive::sha256_hex(&stream),
        "attempts": attempts_log,
    });
    std::fs::write(
        raw_dir.join("fetch_record.json"),
        serde_json::to_string_pretty(&fetch_record).expect("fetch record serialisation"),
    )
    .map_err(|e| format!("write fetch record: {e}"))?;

    // The health-check step runs FIRST, over the raw yield (review
    // F-1/F-10): a zero-event yield halts here — receipt written to
    // <series-dir>/portal-halt.json, HALT line on stderr from the
    // step, exit 2 via the returned error — before any series is
    // built. (Every chunk was validated HTTP 200 by fetch_chunk, so
    // Some(200) is the measured status, not an assumption.)
    let observation = observe_stream_payload(
        &stream,
        fetched_at,
        Some(200),
        format!("fetch-materialise range {from_block}..={to_block}"),
    );
    let pass = match portal_health_check_step(&observation) {
        Ok(pass) => pass,
        Err(halt) => {
            let halt_json =
                serde_json::to_string_pretty(&halt).map_err(|e| format!("halt serialise: {e}"))?;
            std::fs::write(dir.join("portal-halt.json"), halt_json)
                .map_err(|e| format!("write halt receipt: {e}"))?;
            return Err(format!("{halt}"));
        }
    };

    let series = build_series(
        &stream,
        fetched_at,
        from_block,
        to_block,
        fetched_at,
        Some(head),
    )?;
    let receipt = write_series(dir, &series)?;
    Ok(serde_json::json!({
        "series_receipt": receipt,
        "portal_health": pass,
    })
    .to_string())
}

fn materialise(
    stream_path: &Path,
    dir: &Path,
    from: u64,
    to: u64,
    ingest_ts: i64,
) -> Result<String, String> {
    let raw = std::fs::read_to_string(stream_path)
        .map_err(|e| format!("read {}: {e}", stream_path.display()))?;
    let series = build_series(&raw, ingest_ts, from, to, ingest_ts, None)?;
    let receipt = write_series(dir, &series)?;
    serde_json::to_string_pretty(&receipt).map_err(|e| format!("receipt serialise: {e}"))
}

fn health_check(payload_path: &Path, shape: &str, http: Option<u32>) -> ExitCode {
    let raw = match std::fs::read_to_string(payload_path) {
        Ok(raw) => raw,
        Err(e) => {
            eprintln!(
                "HALT portal_health_check: cannot read payload {}: {e}",
                payload_path.display()
            );
            return ExitCode::from(2);
        }
    };
    let observation: PortalYieldObservation = match shape {
        "head" => observe_head_payload(&raw, http),
        "stream" => observe_stream_payload(
            &raw,
            now_unix_seconds(),
            http,
            format!("fixture drill over {}", payload_path.display()),
        ),
        other => {
            eprintln!("HALT portal_health_check: unknown shape {other:?} (expected head|stream)");
            return ExitCode::from(2);
        }
    };
    let _ = shape;
    match portal_health_check_step(&observation) {
        Ok(pass) => {
            println!(
                "{}",
                serde_json::to_string_pretty(&pass).expect("pass serialisation")
            );
            eprintln!(
                "portal_health_check: PASS source={} shape={:?} events={} blocks={}",
                pass.source, pass.shape, pass.events_received, pass.blocks_received
            );
            ExitCode::SUCCESS
        }
        Err(halt) => {
            // The step already printed the HALT line to stderr; the
            // receipt goes to stdout so a drill can capture it.
            println!(
                "{}",
                serde_json::to_string_pretty(&halt).expect("halt serialisation")
            );
            ExitCode::from(2)
        }
    }
}

fn usage() -> ExitCode {
    eprintln!(
        "usage:\n  sqd_series fetch-materialise <series-dir> [blocks-back]\n  \
         sqd_series materialise <stream.jsonl> <series-dir> <from> <to> <ingest-ts>\n  \
         sqd_series health-check <payload-file> <head|stream> [http-status]"
    );
    ExitCode::from(64)
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    let cmd = args.get(1).map(|s| s.as_str()).unwrap_or("");
    match cmd {
        "fetch-materialise" => {
            let Some(dir) = args.get(2) else {
                return usage();
            };
            let blocks_back: u64 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(1000);
            match fetch_materialise(Path::new(dir), blocks_back.max(1)) {
                Ok(out) => {
                    println!("{out}");
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("sqd_series fetch-materialise failed: {e}");
                    ExitCode::from(2)
                }
            }
        }
        "materialise" => {
            let (Some(stream), Some(dir), Some(from), Some(to), Some(ingest)) = (
                args.get(2),
                args.get(3),
                args.get(4).and_then(|s| s.parse::<u64>().ok()),
                args.get(5).and_then(|s| s.parse::<u64>().ok()),
                args.get(6).and_then(|s| s.parse::<i64>().ok()),
            ) else {
                return usage();
            };
            match materialise(Path::new(stream), Path::new(dir), from, to, ingest) {
                Ok(out) => {
                    println!("{out}");
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("sqd_series materialise failed: {e}");
                    ExitCode::from(2)
                }
            }
        }
        "health-check" => {
            let (Some(payload), Some(shape)) = (args.get(2), args.get(3)) else {
                return usage();
            };
            let http = args.get(4).and_then(|s| s.parse::<u32>().ok());
            health_check(Path::new(payload), shape, http)
        }
        _ => usage(),
    }
}
