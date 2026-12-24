//! Live sample builder for the W1 data foundation.
//!
//! Modes:
//! - `fetch <dir>` — fetch a bounded real sample from the four
//!   egress-allowlisted sources with `curl` (the estate's transport) and
//!   record the raw payloads plus a `meta.json` envelope carrying the
//!   ingest timestamp and per-source outcomes. Fetching is a live-sample
//!   activity only; it never runs in CI.
//! - `build <dir> <out>` — parse the recorded envelopes through the
//!   adapters, build the canonical archive + manifest. Running `build`
//!   twice on the same envelope directory reproduces the archive
//!   byte-for-byte (the W1 rebuild check).
//! - `verify <out>` — verify an archive against its manifest.
//!
//! Paper only: data reads only, no keys, no credentials.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use trading_core::archive::{
    build_archive_with_completeness, verify_archive, Manifest, SourceCompleteness,
};
use trading_core::event::EventKind;
use trading_core::source::{CmcAdapter, DiaAdapter, PythHermesAdapter, SourceAdapter, SqdPortalAdapter, PYTH_FEEDS};

const SQD_BASE: &str = "https://portal.sqd.dev/datasets/plume-mainnet";
const DIA_URL: &str = "https://api.diadata.org/v1/quotation/PLUME";
const PYTH_BASE: &str = "https://hermes.pyth.network";
const CMC_URL: &str =
    "https://pro-api.coinmarketcap.com/public-api/v3/cryptocurrency/quotes/latest?id=35364&convert=USD";

fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Run curl, write the body to `out`, return the HTTP status code.
fn curl_to_file(args: &[&str], out: &Path) -> Result<u32, String> {
    let output = Command::new("curl")
        .args(args)
        .arg("-o")
        .arg(out)
        .arg("-w")
        .arg("%{http_code}")
        .output()
        .map_err(|e| format!("curl spawn: {e}"))?;
    let code = String::from_utf8_lossy(&output.stdout).trim().to_string();
    code.parse::<u32>()
        .map_err(|_| format!("curl: unexpected status output {code:?} stderr={}", String::from_utf8_lossy(&output.stderr)))
}

fn curl_stdout(args: &[&str]) -> Result<String, String> {
    let output = Command::new("curl")
        .args(args)
        .output()
        .map_err(|e| format!("curl spawn: {e}"))?;
    Ok(String::from_utf8_lossy(&output.stdout).to_string())
}

fn fetch(dir: &Path) -> Result<(), String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("mkdir: {e}"))?;
    let ingest_ts = now_unix();
    let mut meta = BTreeMap::new();
    meta.insert("ingest_ts".to_string(), json!(ingest_ts));

    // --- SQD: anchor a fixed 1,000-block range at the current head.
    let head_body = curl_stdout(&["-s", "-m", "30", &format!("{SQD_BASE}/head")])?;
    let head_json: Value = serde_json::from_str(&head_body)
        .map_err(|e| format!("sqd head: {e} (body: {head_body})"))?;
    let head = head_json
        .get("number")
        .and_then(Value::as_u64)
        .ok_or("sqd head: number missing")?;
    let to_block = head;
    let from_block = head.saturating_sub(999);
    let sqd_path = dir.join("sqd_stream.jsonl");
    let mut sqd_file = String::new();
    let mut chunks_ok = 0u32;
    let mut attempts = 0u32;
    let mut chunk_start = from_block;
    while chunk_start <= to_block {
        let chunk_end = (chunk_start + 99).min(to_block);
        let body = json!({
            "type": "evm",
            "fromBlock": chunk_start,
            "toBlock": chunk_end,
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
        let mut done = false;
        for _ in 0..10 {
            attempts += 1;
            let resp = curl_stdout(&[
                "-s",
                "-m",
                "60",
                "-X",
                "POST",
                &format!("{SQD_BASE}/stream"),
                "-H",
                "Content-Type: application/json",
                "-d",
                &body,
            ])?;
            if resp.contains("\"header\"") && !resp.contains("rate_limit_error") {
                sqd_file.push_str(&resp);
                if !resp.ends_with('\n') {
                    sqd_file.push('\n');
                }
                chunks_ok += 1;
                done = true;
                break;
            }
            std::thread::sleep(std::time::Duration::from_secs(3));
        }
        if !done {
            meta.insert(
                "sqd_incomplete_at".to_string(),
                json!({"from_block": chunk_start, "to_block": chunk_end}),
            );
            break;
        }
        chunk_start = chunk_end + 1;
        std::thread::sleep(std::time::Duration::from_millis(500));
    }
    std::fs::write(&sqd_path, &sqd_file).map_err(|e| format!("write sqd: {e}"))?;
    // Completeness record (F-6): the build step attests from these
    // numbers, so fetch records the full outcome — chunks expected vs
    // landed and every failed attempt, not just the successes.
    let chunks_total = (to_block - from_block) / 100 + 1;
    meta.insert(
        "sqd".to_string(),
        json!({
            "from_block": from_block,
            "to_block": to_block,
            "chunks_ok": chunks_ok,
            "chunks_total": chunks_total,
            "attempts": attempts,
            "failed_attempts": attempts - chunks_ok,
        }),
    );

    // --- DIA PLUME quotation.
    let dia_code = curl_to_file(&["-s", "-m", "30", DIA_URL], &dir.join("dia_plume.json"))?;
    meta.insert("dia".to_string(), json!({"http": dia_code, "url": DIA_URL}));

    // --- Pyth: feed catalogue (PLUME lookup) + latest prices for the universe.
    let feeds_code = curl_to_file(
        &["-s", "-m", "30", &format!("{PYTH_BASE}/v2/price_feeds?query=PLUME&asset_type=crypto")],
        &dir.join("pyth_feeds_plume.json"),
    )?;
    let mut latest_url = format!("{PYTH_BASE}/v2/updates/price/latest?");
    for (i, (id, _)) in PYTH_FEEDS.iter().enumerate() {
        if i > 0 {
            latest_url.push('&');
        }
        latest_url.push_str(&format!("ids[]={id}"));
    }
    let latest_code = curl_to_file(&["-s", "-m", "30", &latest_url], &dir.join("pyth_latest.json"))?;
    meta.insert(
        "pyth".to_string(),
        json!({"feeds_http": feeds_code, "latest_http": latest_code, "url": latest_url}),
    );

    // --- CoinMarketCap reference price (keyless public route).
    let cmc_code = curl_to_file(&["-s", "-m", "30", CMC_URL], &dir.join("cmc_plume.json"))?;
    meta.insert("cmc".to_string(), json!({"http": cmc_code, "url": CMC_URL}));

    let meta_json = Value::Object(meta.into_iter().collect());
    std::fs::write(
        dir.join("meta.json"),
        serde_json::to_string_pretty(&meta_json).unwrap(),
    )
    .map_err(|e| format!("write meta: {e}"))?;
    println!("fetch complete: {}", serde_json::to_string(&meta_json).unwrap());
    Ok(())
}

fn read_opt(path: &Path) -> Option<String> {
    std::fs::read_to_string(path).ok()
}

fn build(dir: &Path, out: &Path) -> Result<(), String> {
    let meta_raw = std::fs::read_to_string(dir.join("meta.json"))
        .map_err(|e| format!("meta.json: {e}"))?;
    let meta: Value = serde_json::from_str(&meta_raw).map_err(|e| format!("meta.json: {e}"))?;
    let ingest_ts = meta
        .get("ingest_ts")
        .and_then(Value::as_i64)
        .ok_or("meta.json: ingest_ts missing")?;

    let mut events = Vec::new();
    let mut notes: Vec<String> = Vec::new();
    let mut counts: Vec<(String, usize)> = Vec::new();
    // Per-source completeness attestation (F-6), built alongside the
    // events: every source gets an entry — including sources whose
    // payload is missing or unparseable — and any incompleteness keeps
    // the archive unverified in the manifest.
    let mut completeness: Vec<SourceCompleteness> = Vec::new();

    // --- SQD: completeness is measured in blocks and chunks. Expected
    // blocks come from the fetch record in meta.json; a chunk that
    // never landed (sqd_incomplete_at), a chunk shortfall, or a block
    // shortfall each make the source incomplete.
    let sqd_meta = meta.get("sqd");
    let sqd_expected_blocks = match (
        sqd_meta.and_then(|m| m.get("from_block")).and_then(Value::as_u64),
        sqd_meta.and_then(|m| m.get("to_block")).and_then(Value::as_u64),
    ) {
        (Some(from), Some(to)) if to >= from => Some((to - from + 1) as usize),
        _ => None,
    };
    match read_opt(&dir.join("sqd_stream.jsonl")) {
        Some(raw) => match SqdPortalAdapter.parse(&raw, ingest_ts) {
            Ok(evs) => {
                counts.push(("sqd_portal".into(), evs.len()));
                let blocks_received = evs
                    .iter()
                    .filter(|e| e.kind == EventKind::ChainBlock)
                    .count();
                let chunks_ok = sqd_meta
                    .and_then(|m| m.get("chunks_ok"))
                    .and_then(Value::as_u64);
                let chunks_total = sqd_meta
                    .and_then(|m| m.get("chunks_total"))
                    .and_then(Value::as_u64)
                    .or_else(|| sqd_expected_blocks.map(|n| ((n - 1) / 100 + 1) as u64));
                let attempts = sqd_meta
                    .and_then(|m| m.get("attempts"))
                    .and_then(Value::as_u64);
                let stopped_early = meta.get("sqd_incomplete_at").is_some();
                let complete = !stopped_early
                    && chunks_ok.is_some()
                    && chunks_ok == chunks_total
                    && sqd_expected_blocks == Some(blocks_received);
                completeness.push(SourceCompleteness {
                    source: "sqd_portal".into(),
                    expected: sqd_expected_blocks,
                    received: blocks_received,
                    complete,
                    detail: format!(
                        "blocks {blocks_received}/{}; chunks {}/{}; attempts {}; stopped_early={stopped_early}",
                        sqd_expected_blocks.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        chunks_ok.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        chunks_total.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        attempts.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                    ),
                });
                events.extend(evs);
            }
            Err(e) => {
                notes.push(format!("sqd_portal: {e}"));
                completeness.push(SourceCompleteness {
                    source: "sqd_portal".into(),
                    expected: sqd_expected_blocks,
                    received: 0,
                    complete: false,
                    detail: format!("payload unparseable: {e}"),
                });
            }
        },
        None => {
            notes.push("sqd_portal: no payload file".into());
            completeness.push(SourceCompleteness {
                source: "sqd_portal".into(),
                expected: sqd_expected_blocks,
                received: 0,
                complete: false,
                detail: "payload file missing".into(),
            });
        }
    }

    // --- Single-quotation sources (DIA, CMC): expected exactly 1 event;
    // complete only on an HTTP 200 fetch record plus a clean parse.
    let single = |name: &str,
                  file: &str,
                  meta_key: &str,
                  parse: &dyn Fn(&str) -> Result<Vec<trading_core::event::MarketEvent>, String>,
                  events: &mut Vec<trading_core::event::MarketEvent>,
                  counts: &mut Vec<(String, usize)>,
                  notes: &mut Vec<String>,
                  completeness: &mut Vec<SourceCompleteness>| {
        let http = meta
            .get(meta_key)
            .and_then(|m| m.get("http"))
            .and_then(Value::as_u64);
        match read_opt(&dir.join(file)) {
            Some(raw) => match parse(&raw) {
                Ok(evs) => {
                    counts.push((name.into(), evs.len()));
                    let received = evs.len();
                    completeness.push(SourceCompleteness {
                        source: name.into(),
                        expected: Some(1),
                        received,
                        complete: http == Some(200) && received == 1,
                        detail: format!(
                            "http {}; events {received}/1",
                            http.map(|n| n.to_string()).unwrap_or_else(|| "?".into())
                        ),
                    });
                    events.extend(evs);
                }
                Err(e) => {
                    notes.push(format!("{name}: {e}"));
                    completeness.push(SourceCompleteness {
                        source: name.into(),
                        expected: Some(1),
                        received: 0,
                        complete: false,
                        detail: format!("payload unparseable: {e}"),
                    });
                }
            },
            None => {
                notes.push(format!("{name}: no payload file"));
                completeness.push(SourceCompleteness {
                    source: name.into(),
                    expected: Some(1),
                    received: 0,
                    complete: false,
                    detail: "payload file missing".into(),
                });
            }
        }
    };
    single(
        "dia",
        "dia_plume.json",
        "dia",
        &|raw| DiaAdapter.parse(raw, ingest_ts),
        &mut events,
        &mut counts,
        &mut notes,
        &mut completeness,
    );

    // --- Pyth: expected one tick per feed in the requested universe.
    let pyth_http = meta
        .get("pyth")
        .and_then(|m| m.get("latest_http"))
        .and_then(Value::as_u64);
    match read_opt(&dir.join("pyth_latest.json")) {
        Some(raw) => match PythHermesAdapter.parse(&raw, ingest_ts) {
            Ok(evs) => {
                counts.push(("pyth_hermes".into(), evs.len()));
                let received = evs.len();
                completeness.push(SourceCompleteness {
                    source: "pyth_hermes".into(),
                    expected: Some(PYTH_FEEDS.len()),
                    received,
                    complete: pyth_http == Some(200) && received == PYTH_FEEDS.len(),
                    detail: format!(
                        "http {}; feeds {received}/{}",
                        pyth_http.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        PYTH_FEEDS.len()
                    ),
                });
                events.extend(evs);
            }
            Err(e) => {
                notes.push(format!(
                    "pyth_hermes: live payload not parseable ({e}); 0 events from this source"
                ));
                completeness.push(SourceCompleteness {
                    source: "pyth_hermes".into(),
                    expected: Some(PYTH_FEEDS.len()),
                    received: 0,
                    complete: false,
                    detail: format!(
                        "http {}; payload unparseable: {e}",
                        pyth_http.map(|n| n.to_string()).unwrap_or_else(|| "?".into())
                    ),
                });
            }
        },
        None => {
            notes.push("pyth_hermes: no payload file".into());
            completeness.push(SourceCompleteness {
                source: "pyth_hermes".into(),
                expected: Some(PYTH_FEEDS.len()),
                received: 0,
                complete: false,
                detail: "payload file missing".into(),
            });
        }
    }

    single(
        "coinmarketcap",
        "cmc_plume.json",
        "cmc",
        &|raw| CmcAdapter.parse(raw, ingest_ts),
        &mut events,
        &mut counts,
        &mut notes,
        &mut completeness,
    );

    let (bytes, manifest) = build_archive_with_completeness(events, completeness);
    std::fs::create_dir_all(out).map_err(|e| format!("mkdir out: {e}"))?;
    std::fs::write(out.join("archive.jsonl"), &bytes).map_err(|e| format!("write archive: {e}"))?;
    std::fs::write(
        out.join("manifest.json"),
        serde_json::to_string_pretty(&manifest).unwrap(),
    )
    .map_err(|e| format!("write manifest: {e}"))?;

    for (name, n) in &counts {
        println!("source {name}: {n} events");
    }
    for c in &manifest.completeness {
        println!(
            "completeness {}: complete={} received={} expected={} ({})",
            c.source,
            c.complete,
            c.received,
            c.expected.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
            c.detail
        );
    }
    for note in &notes {
        println!("note: {note}");
    }
    println!(
        "archive: {} events, sha256 {}, verified {}",
        manifest.event_count, manifest.sha256, manifest.verified
    );
    Ok(())
}

fn verify(out: &Path) -> Result<(), String> {
    let bytes = std::fs::read_to_string(out.join("archive.jsonl"))
        .map_err(|e| format!("archive: {e}"))?;
    let manifest_raw = std::fs::read_to_string(out.join("manifest.json"))
        .map_err(|e| format!("manifest: {e}"))?;
    let manifest: Manifest =
        serde_json::from_str(&manifest_raw).map_err(|e| format!("manifest: {e}"))?;
    verify_archive(&bytes, &manifest)?;
    println!(
        "verify OK: {} events, sha256 {}, verified {}",
        manifest.event_count, manifest.sha256, manifest.verified
    );
    for c in &manifest.completeness {
        println!(
            "completeness {}: complete={} received={} expected={} ({})",
            c.source,
            c.complete,
            c.received,
            c.expected.map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
            c.detail
        );
    }
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let result = match args.get(1).map(String::as_str) {
        Some("fetch") if args.len() == 3 => fetch(Path::new(&args[2])),
        Some("build") if args.len() == 4 => build(Path::new(&args[2]), Path::new(&args[3])),
        Some("verify") if args.len() == 3 => verify(Path::new(&args[2])),
        _ => Err("usage: build_sample fetch <dir> | build <dir> <out> | verify <out>".to_string()),
    };
    if let Err(e) = result {
        eprintln!("error: {e}");
        std::process::exit(1);
    }
}
