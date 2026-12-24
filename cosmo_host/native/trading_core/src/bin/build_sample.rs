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
//!
//! **Trust boundary** (PR #246 finding F-13): `meta.json` is an
//! *operator note* — a fetch-time record for humans (and the carrier
//! of the envelope's `ingest_ts`, without which replay could not
//! reproduce the archive). It is **not an input to the completeness
//! verdict**: since F-13 the build derives every completeness count
//! from the payload files themselves (parse outcomes, block ranges and
//! event counts computed from the actual payloads), because meta.json
//! sits unsigned in the same directory as the payloads and anyone who
//! can edit the payloads can edit it. What verification then proves is
//! the archive's *internal consistency against its payloads* — not the
//! authenticity of the payloads' origin. Origin trust rests on the
//! per-source provenance carried by every event plus the data-quality
//! gates recorded in the manifest; payload signing is a future wave.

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
    // Fetch record (F-6, demoted by F-13): these numbers are an
    // operator note for humans — the build step does NOT attest from
    // them (it derives completeness from the payloads themselves);
    // they are recorded in full — chunks expected vs landed and every
    // failed attempt, not just the successes — so a human can compare
    // the fetch record against the payload-derived verdict.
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

    // --- SQD: completeness is measured in blocks and derived from the
    // payload itself (F-13): the expected count is the size of the
    // block range the payload's own blocks span (max - min + 1), the
    // received count is the number of blocks actually parsed, and the
    // source is complete only when the payload parses cleanly and the
    // parsed blocks form that full contiguous range (no gaps). What
    // the payload cannot show — e.g. a fetch range truncated at either
    // end — is outside this verdict by design (see the trust boundary
    // in the module doc); the fetch-time range lives in meta.json as
    // an operator note for humans to compare against.
    match read_opt(&dir.join("sqd_stream.jsonl")) {
        Some(raw) => match SqdPortalAdapter.parse(&raw, ingest_ts) {
            Ok(evs) => {
                counts.push(("sqd_portal".into(), evs.len()));
                let mut block_numbers: Vec<u64> = evs
                    .iter()
                    .filter(|e| e.kind == EventKind::ChainBlock)
                    .filter_map(|e| e.block_number())
                    .collect();
                block_numbers.sort_unstable();
                block_numbers.dedup();
                let blocks_received = block_numbers.len();
                let sqd_expected_blocks = match (block_numbers.first(), block_numbers.last()) {
                    (Some(&lo), Some(&hi)) => Some((hi - lo + 1) as usize),
                    _ => None,
                };
                let complete = sqd_expected_blocks == Some(blocks_received)
                    && blocks_received > 0;
                completeness.push(SourceCompleteness {
                    source: "sqd_portal".into(),
                    expected: sqd_expected_blocks,
                    received: blocks_received,
                    complete,
                    detail: format!(
                        "payload-derived: blocks {blocks_received}/{} contiguous range {}..{}",
                        sqd_expected_blocks
                            .map(|n| n.to_string())
                            .unwrap_or_else(|| "?".into()),
                        block_numbers.first().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        block_numbers.last().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                    ),
                    events: 0,
                });
                events.extend(evs);
            }
            Err(e) => {
                notes.push(format!("sqd_portal: {e}"));
                completeness.push(SourceCompleteness {
                    source: "sqd_portal".into(),
                    expected: None,
                    received: 0,
                    complete: false,
                    detail: format!("payload unparseable: {e}"),
                    events: 0,
                });
            }
        },
        None => {
            notes.push("sqd_portal: no payload file".into());
            completeness.push(SourceCompleteness {
                source: "sqd_portal".into(),
                expected: None,
                received: 0,
                complete: false,
                detail: "payload file missing".into(),
                events: 0,
            });
        }
    }

    // --- Single-quotation sources (DIA, CMC): expected exactly 1
    // event, derived from the payload alone (F-13): complete only on a
    // clean parse yielding that one event. The fetch's HTTP status
    // stays in meta.json as an operator note and plays no part here —
    // a payload that parses *is* the evidence the fetch landed.
    let single = |name: &str,
                  file: &str,
                  parse: &dyn Fn(&str) -> Result<Vec<trading_core::event::MarketEvent>, String>,
                  events: &mut Vec<trading_core::event::MarketEvent>,
                  counts: &mut Vec<(String, usize)>,
                  notes: &mut Vec<String>,
                  completeness: &mut Vec<SourceCompleteness>| {
        match read_opt(&dir.join(file)) {
            Some(raw) => match parse(&raw) {
                Ok(evs) => {
                    counts.push((name.into(), evs.len()));
                    let received = evs.len();
                    completeness.push(SourceCompleteness {
                        source: name.into(),
                        expected: Some(1),
                        received,
                        complete: received == 1,
                        detail: format!("payload-derived: events {received}/1"),
                        events: 0,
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
                        events: 0,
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
                    events: 0,
                });
            }
        }
    };
    single(
        "dia",
        "dia_plume.json",
        &|raw| DiaAdapter.parse(raw, ingest_ts),
        &mut events,
        &mut counts,
        &mut notes,
        &mut completeness,
    );

    // --- Pyth: expected one tick per feed in the requested universe —
    // a constant of the code (PYTH_FEEDS), not a meta.json claim
    // (F-13). Complete only on a clean parse yielding every feed.
    match read_opt(&dir.join("pyth_latest.json")) {
        Some(raw) => match PythHermesAdapter.parse(&raw, ingest_ts) {
            Ok(evs) => {
                counts.push(("pyth_hermes".into(), evs.len()));
                let received = evs.len();
                completeness.push(SourceCompleteness {
                    source: "pyth_hermes".into(),
                    expected: Some(PYTH_FEEDS.len()),
                    received,
                    complete: received == PYTH_FEEDS.len(),
                    detail: format!(
                        "payload-derived: feeds {received}/{}",
                        PYTH_FEEDS.len()
                    ),
                    events: 0,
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
                    detail: format!("payload unparseable: {e}"),
                    events: 0,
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
                events: 0,
            });
        }
    }

    single(
        "coinmarketcap",
        "cmc_plume.json",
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
        "dq: stale {}, block_gap {}, price_disagreement {}, chain_link_break {}",
        manifest.dq.stale,
        manifest.dq.block_gap,
        manifest.dq.price_disagreement,
        manifest.dq.chain_link_break
    );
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
    println!(
        "dq: stale {}, block_gap {}, price_disagreement {}, chain_link_break {}",
        manifest.dq.stale,
        manifest.dq.block_gap,
        manifest.dq.price_disagreement,
        manifest.dq.chain_link_break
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

#[cfg(test)]
mod tests {
    use super::*;

    /// Regression (F-13): completeness is derived from the payloads,
    /// never from meta.json. This envelope's meta *lies* — it claims
    /// DIA's fetch was HTTP 500 and invents an SQD range — yet the DIA
    /// payload parses cleanly, so DIA is complete; and rewriting meta
    /// with the opposite claims changes nothing in the manifest.
    #[test]
    fn f13_completeness_derived_from_payloads_not_meta() {
        let base = std::env::temp_dir().join(format!(
            "trading-f13-{}",
            std::process::id()
        ));
        let dir = base.join("envelope");
        let out1 = base.join("out1");
        let out2 = base.join("out2");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("dia_plume.json"),
            include_str!("../../fixtures/dia_plume.json"),
        )
        .unwrap();

        let meta_lying = r#"{"ingest_ts":1798111800,
            "dia":{"http":500},
            "sqd":{"from_block":1,"to_block":999999,"chunks_ok":0,"chunks_total":9999,"attempts":0},
            "pyth":{"latest_http":401},"cmc":{"http":500}}"#;
        std::fs::write(dir.join("meta.json"), meta_lying).unwrap();
        build(&dir, &out1).unwrap();
        let m1 = std::fs::read_to_string(out1.join("manifest.json")).unwrap();
        let manifest1: Manifest = serde_json::from_str(&m1).unwrap();
        let dia = manifest1
            .completeness
            .iter()
            .find(|c| c.source == "dia")
            .unwrap();
        assert!(dia.complete, "payload parses, so DIA is complete: {dia:?}");
        assert!(!manifest1.verified, "other sources are missing");

        let meta_flattering = r#"{"ingest_ts":1798111800,
            "dia":{"http":200},
            "sqd":{"from_block":1,"to_block":1,"chunks_ok":1,"chunks_total":1,"attempts":1},
            "pyth":{"latest_http":200},"cmc":{"http":200}}"#;
        std::fs::write(dir.join("meta.json"), meta_flattering).unwrap();
        build(&dir, &out2).unwrap();
        let m2 = std::fs::read_to_string(out2.join("manifest.json")).unwrap();
        assert_eq!(m1, m2, "meta.json claims must not move the manifest");
        std::fs::remove_dir_all(&base).ok();
    }
}

