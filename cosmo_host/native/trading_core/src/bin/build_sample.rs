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
//! **Round-3 amendment (F-15):** the SQD completeness verdict is the
//! one place a build input beyond the payloads enters — by necessity.
//! "Complete" for a ranged fetch means *the requested range arrived*;
//! a payload cannot state what was requested of it, so the requested
//! start/end block — the fetch parameters, recorded in `meta.json` at
//! fetch time alongside `ingest_ts` — is an operator-supplied build
//! input, and the build attests the payload's received blocks against
//! that requested range. (Round 2 derived "expected" from the
//! payload's own span, which any contiguous sub-range satisfies — a
//! truncated fetch attested itself complete.) Every other source's
//! verdict remains purely payload-derived, and `meta.json`'s other
//! claims (HTTP codes, chunk counts) remain operator notes that move
//! nothing.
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
    build_archive_with_completeness, sha256_hex, verify_archive, Manifest, SourceCompleteness,
};
use trading_core::event::EventKind;
use trading_core::source::{
    CmcAdapter, DiaAdapter, PythHermesAdapter, SourceAdapter, SqdPortalAdapter, PYTH_FEEDS,
};

const SQD_BASE: &str = "https://portal.sqd.dev/datasets/plume-mainnet";
const DIA_URL: &str = "https://api.diadata.org/v1/quotation/PLUME";
const PYTH_BASE: &str = "https://hermes.pyth.network";
// Website data-api detail route since the C1 probe (2026-12-29):
// the keyless pro-api quotes route measured 1 success in 11 attempts
// from the runner host; this route answered 9/9 HTTP 200.
const CMC_URL: &str =
    "https://api.coinmarketcap.com/data-api/v3/cryptocurrency/detail?id=35364";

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
    code.parse::<u32>().map_err(|_| {
        format!(
            "curl: unexpected status output {code:?} stderr={}",
            String::from_utf8_lossy(&output.stderr)
        )
    })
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
    // W7 (PR #246 F-35): bind the fetch record to the payload —
    // meta.json is an unsigned envelope sitting next to the
    // payloads, so the build step must not trust its SQD range
    // claim against a payload it cannot recognise. The fetch
    // records the stream's SHA-256 in meta; the build step
    // re-hashes the on-disk stream and refuses the range claim
    // on any mismatch. (Same-directory trust boundary stands —
    // see the F-13 note in the module docs: this binds the
    // record to the payload, it does not sign either.)
    meta.insert(
        "sqd_stream_sha256".to_string(),
        json!(sha256_hex(&sqd_file)),
    );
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
        &[
            "-s",
            "-m",
            "30",
            &format!("{PYTH_BASE}/v2/price_feeds?query=PLUME&asset_type=crypto"),
        ],
        &dir.join("pyth_feeds_plume.json"),
    )?;
    let mut latest_url = format!("{PYTH_BASE}/v2/updates/price/latest?");
    for (i, (id, _)) in PYTH_FEEDS.iter().enumerate() {
        if i > 0 {
            latest_url.push('&');
        }
        latest_url.push_str(&format!("ids[]={id}"));
    }
    let latest_code = curl_to_file(
        &["-s", "-m", "30", &latest_url],
        &dir.join("pyth_latest.json"),
    )?;
    meta.insert(
        "pyth".to_string(),
        json!({"feeds_http": feeds_code, "latest_http": latest_code, "url": latest_url}),
    );

    // --- CoinMarketCap reference price (keyless data-api route).
    let cmc_code = curl_to_file(&["-s", "-m", "30", CMC_URL], &dir.join("cmc_plume.json"))?;
    meta.insert("cmc".to_string(), json!({"http": cmc_code, "url": CMC_URL}));

    let meta_json = Value::Object(meta.into_iter().collect());
    std::fs::write(
        dir.join("meta.json"),
        serde_json::to_string_pretty(&meta_json).unwrap(),
    )
    .map_err(|e| format!("write meta: {e}"))?;
    println!(
        "fetch complete: {}",
        serde_json::to_string(&meta_json).unwrap()
    );
    Ok(())
}

fn read_opt(path: &Path) -> Option<String> {
    std::fs::read_to_string(path).ok()
}

/// W7 (PR #246 F-26): Pyth completeness by feed identity.
/// Returns (received, missing): how many of PYTH_FEEDS'
/// instruments are present at least once, and which are missing.
/// Extracted from build() so the masking cases are unit-testable
/// (PR #275 F-6).
fn pyth_completeness(evs: &[trading_core::event::MarketEvent]) -> (usize, Vec<&'static str>) {
    let present: std::collections::BTreeSet<&str> =
        evs.iter().map(|e| e.instrument.as_str()).collect();
    let expected_instruments: Vec<&str> = PYTH_FEEDS.iter().map(|(_, inst)| *inst).collect();
    let received = expected_instruments
        .iter()
        .filter(|inst| present.contains(*inst))
        .count();
    let missing: Vec<&str> = expected_instruments
        .iter()
        .filter(|inst| !present.contains(*inst))
        .copied()
        .collect();
    (received, missing)
}

fn build(dir: &Path, out: &Path) -> Result<(), String> {
    let meta_raw =
        std::fs::read_to_string(dir.join("meta.json")).map_err(|e| format!("meta.json: {e}"))?;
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

    // --- SQD: completeness is measured in blocks against the
    // REQUESTED range (F-15): the fetch parameters recorded at fetch
    // time in meta.json (`sqd.from_block`/`sqd.to_block`) — an
    // operator-supplied build input, like `ingest_ts`. The received
    // count is the number of distinct blocks actually parsed
    // (deduplicated by block number — the same counting rule the
    // archive's received-units cross-check applies, F-19), and the
    // source is complete only when the parsed blocks cover the whole
    // requested range: count matches and the span endpoints are
    // exactly the requested start/end. Deriving "expected" from the
    // payload's own span (the round-2 form) was tautological: any
    // contiguous sub-range — e.g. a truncated fetch — attested itself
    // complete. If the requested range was not recorded, no
    // attestation is possible and the source is incomplete.
    let sqd_requested: Option<(u64, u64)> = match (
        meta.get("sqd")
            .and_then(|s| s.get("from_block"))
            .and_then(Value::as_u64),
        meta.get("sqd")
            .and_then(|s| s.get("to_block"))
            .and_then(Value::as_u64),
    ) {
        (Some(lo), Some(hi)) if hi >= lo => Some((lo, hi)),
        _ => None,
    };
    // W7 (F-35): the meta range claim is only as good as its
    // binding to the payload — if the recorded stream hash does
    // not match the on-disk stream, the range is unattestable
    // and the source is incomplete, whatever meta claims.
    let sqd_range_attestable = match (
        meta.get("sqd_stream_sha256").and_then(Value::as_str),
        read_opt(&dir.join("sqd_stream.jsonl")),
    ) {
        (Some(recorded), Some(raw)) => sha256_hex(&raw) == recorded,
        _ => false,
    };
    let sqd_requested = if sqd_range_attestable {
        sqd_requested
    } else {
        None
    };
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
                let sqd_expected_blocks = sqd_requested.and_then(|(lo, hi)| {
                    usize::try_from(hi - lo).ok().and_then(|n| n.checked_add(1))
                });
                let complete = match sqd_requested {
                    Some((lo, hi)) => {
                        sqd_expected_blocks == Some(blocks_received)
                            && block_numbers.first() == Some(&lo)
                            && block_numbers.last() == Some(&hi)
                    }
                    None => false,
                };
                completeness.push(SourceCompleteness {
                    source: "sqd_portal".into(),
                    expected: sqd_expected_blocks,
                    received: blocks_received,
                    complete,
                    detail: match sqd_requested {
                        Some((lo, hi)) => format!(
                            "requested range {lo}..{hi}: blocks {blocks_received}/{} received, span {}..{}",
                            sqd_expected_blocks
                                .map(|n| n.to_string())
                                .unwrap_or_else(|| "?".into()),
                            block_numbers.first().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                            block_numbers.last().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        ),
                        None => format!(
                            "requested range not recorded at fetch time: blocks {blocks_received} received, span {}..{} — cannot attest completeness",
                            block_numbers.first().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                            block_numbers.last().map(|n| n.to_string()).unwrap_or_else(|| "?".into()),
                        ),
                    },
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
                // W7 (PR #246 F-26): completeness is by feed
                // IDENTITY, not by count — four entries for one
                // feed (or any duplicated feed masking a missing
                // one) previously attested complete. Each feed in
                // PYTH_FEEDS maps to a distinct instrument, so the
                // payload is complete only when every feed's
                // instrument is present at least once.
                let (received, missing) = pyth_completeness(&evs);
                completeness.push(SourceCompleteness {
                    source: "pyth_hermes".into(),
                    expected: Some(PYTH_FEEDS.len()),
                    received,
                    complete: missing.is_empty(),
                    detail: format!(
                        "payload-derived: distinct feeds {received}/{}; missing: {}",
                        PYTH_FEEDS.len(),
                        if missing.is_empty() {
                            "none".to_string()
                        } else {
                            missing.join(",")
                        }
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
            c.expected
                .map(|n| n.to_string())
                .unwrap_or_else(|| "?".into()),
            c.detail
        );
    }
    for note in &notes {
        println!("note: {note}");
    }
    println!(
        "dq: stale {}, block_gap {}, price_disagreement {}, chain_link_break {}, duplicate_block {}",
        manifest.dq.stale,
        manifest.dq.block_gap,
        manifest.dq.price_disagreement,
        manifest.dq.chain_link_break,
        manifest.dq.duplicate_block
    );
    println!(
        "archive: {} events, sha256 {}, verified {}",
        manifest.event_count, manifest.sha256, manifest.verified
    );
    Ok(())
}

fn verify(out: &Path) -> Result<(), String> {
    let bytes =
        std::fs::read_to_string(out.join("archive.jsonl")).map_err(|e| format!("archive: {e}"))?;
    let manifest_raw =
        std::fs::read_to_string(out.join("manifest.json")).map_err(|e| format!("manifest: {e}"))?;
    let manifest: Manifest =
        serde_json::from_str(&manifest_raw).map_err(|e| format!("manifest: {e}"))?;
    verify_archive(&bytes, &manifest)?;
    println!(
        "verify OK: {} events, sha256 {}, verified {}",
        manifest.event_count, manifest.sha256, manifest.verified
    );
    println!(
        "dq: stale {}, block_gap {}, price_disagreement {}, chain_link_break {}, duplicate_block {}",
        manifest.dq.stale,
        manifest.dq.block_gap,
        manifest.dq.price_disagreement,
        manifest.dq.chain_link_break,
        manifest.dq.duplicate_block
    );
    for c in &manifest.completeness {
        println!(
            "completeness {}: complete={} received={} expected={} ({})",
            c.source,
            c.complete,
            c.received,
            c.expected
                .map(|n| n.to_string())
                .unwrap_or_else(|| "?".into()),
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
        let base = std::env::temp_dir().join(format!("trading-f13-{}", std::process::id()));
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

    fn sqd_line(number: u64, parent: Option<&str>) -> String {
        let parent_field = match parent {
            Some(p) => format!(r#","parentHash":"{p}""#),
            None => String::new(),
        };
        format!(
            r#"{{"header":{{"number":{number},"hash":"0xh{number}","timestamp":1798111000{parent_field}}},"transactions":[]}}"#
        )
    }

    fn sqd_entry(manifest: &Manifest) -> &SourceCompleteness {
        manifest
            .completeness
            .iter()
            .find(|c| c.source == "sqd_portal")
            .unwrap()
    }

    /// Regression (F-15): SQD expected comes from the REQUESTED range
    /// recorded at fetch time, not from the payload's own span. Before
    /// the fix a payload covering a contiguous sub-range of the
    /// request attested itself complete (expected was derived as
    /// max - min + 1 of what arrived).
    #[test]
    fn f15_sqd_completeness_measured_against_requested_range() {
        let base = std::env::temp_dir().join(format!("trading-f15-{}", std::process::id()));
        let dir = base.join("envelope");
        std::fs::create_dir_all(&dir).unwrap();
        // Payload: blocks 10..12, internally contiguous.
        let payload = format!(
            "{}\n{}\n{}\n",
            sqd_line(10, None),
            sqd_line(11, Some("0xh10")),
            sqd_line(12, Some("0xh11"))
        );
        std::fs::write(dir.join("sqd_stream.jsonl"), &payload).unwrap();

        // Requested 10..15 (6 blocks): the truncated fetch must NOT
        // attest complete, and expected is the requested size.
        std::fs::write(
            dir.join("meta.json"),
            format!(
                r#"{{"ingest_ts":1798111800,"sqd":{{"from_block":10,"to_block":15}},"sqd_stream_sha256":"{}"}}"#,
                sha256_hex(&payload)
            ),
        )
        .unwrap();
        let out_short = base.join("out-short");
        build(&dir, &out_short).unwrap();
        let m: Manifest = serde_json::from_str(
            &std::fs::read_to_string(out_short.join("manifest.json")).unwrap(),
        )
        .unwrap();
        let sqd = sqd_entry(&m);
        assert_eq!(sqd.expected, Some(6));
        assert_eq!(sqd.received, 3);
        assert!(!sqd.complete, "truncated fetch attested complete: {sqd:?}");

        // Requested exactly 10..12: the same payload is complete.
        std::fs::write(
            dir.join("meta.json"),
            format!(
                r#"{{"ingest_ts":1798111800,"sqd":{{"from_block":10,"to_block":12}},"sqd_stream_sha256":"{}"}}"#,
                sha256_hex(&payload)
            ),
        )
        .unwrap();
        let out_full = base.join("out-full");
        build(&dir, &out_full).unwrap();
        let m: Manifest =
            serde_json::from_str(&std::fs::read_to_string(out_full.join("manifest.json")).unwrap())
                .unwrap();
        let sqd = sqd_entry(&m);
        assert_eq!(sqd.expected, Some(3));
        assert_eq!(sqd.received, 3);
        assert!(sqd.complete, "full requested range must attest: {sqd:?}");

        // No requested range recorded: no attestation is possible.
        std::fs::write(dir.join("meta.json"), r#"{"ingest_ts":1798111800}"#).unwrap();
        let out_none = base.join("out-none");
        build(&dir, &out_none).unwrap();
        let m: Manifest =
            serde_json::from_str(&std::fs::read_to_string(out_none.join("manifest.json")).unwrap())
                .unwrap();
        let sqd = sqd_entry(&m);
        assert_eq!(sqd.expected, None);
        assert!(!sqd.complete);
        std::fs::remove_dir_all(&base).ok();
    }

    /// Regression (F-19, build side): a repeated block line in the SQD
    /// payload counts once toward received (the same deduplicated rule
    /// the archive applies), and the duplication surfaces in the
    /// manifest's DQ summary as `duplicate_block`.
    #[test]
    fn f19_build_counts_distinct_blocks_and_flags_duplicates() {
        let base = std::env::temp_dir().join(format!("trading-f19-{}", std::process::id()));
        let dir = base.join("envelope");
        let out = base.join("out");
        std::fs::create_dir_all(&dir).unwrap();
        let payload = format!(
            "{}\n{}\n{}\n",
            sqd_line(10, None),
            sqd_line(11, Some("0xh10")),
            sqd_line(11, Some("0xh10"))
        );
        std::fs::write(dir.join("sqd_stream.jsonl"), &payload).unwrap();
        std::fs::write(
            dir.join("meta.json"),
            r#"{"ingest_ts":1798111800,"sqd":{"from_block":10,"to_block":11}}"#,
        )
        .unwrap();
        build(&dir, &out).unwrap();
        let m: Manifest =
            serde_json::from_str(&std::fs::read_to_string(out.join("manifest.json")).unwrap())
                .unwrap();
        let sqd = sqd_entry(&m);
        assert_eq!(sqd.received, 2, "duplicates must not inflate received");
        assert_eq!(m.dq.duplicate_block, 1);
        std::fs::remove_dir_all(&base).ok();
    }

    #[test]
    fn w7_pyth_completeness_counts_distinct_feeds_not_events() {
        use trading_core::event::{MarketEvent, PriceData};
        let tick = |inst: &str, ts: i64| {
            MarketEvent::price_tick(
                "pyth_hermes",
                "ethereum",
                inst,
                ts,
                10_000,
                PriceData {
                    price: "1".into(),
                    quote: "USD".into(),
                    expo: None,
                    volume_24h: None,
                },
                ts,
            )
        };
        // Masking case: four events, all one feed — the old count
        // attested 4/4 complete; identity attests 1/4.
        let dupes = vec![
            tick("BTC", 100),
            tick("BTC", 101),
            tick("BTC", 102),
            tick("BTC", 103),
        ];
        let (received, missing) = pyth_completeness(&dupes);
        assert_eq!(received, 1);
        assert_eq!(missing.len(), PYTH_FEEDS.len() - 1);
        // Invariant the identity check rests on: PYTH_FEEDS
        // maps each feed id to a DISTINCT instrument (PR #275
        // F-16) — if a second feed ever maps to an existing
        // instrument, this fails and the counting must change.
        let mut instruments: Vec<&str> = PYTH_FEEDS.iter().map(|(_, i)| *i).collect();
        instruments.sort_unstable();
        instruments.dedup();
        assert_eq!(instruments.len(), PYTH_FEEDS.len());
        // Full set: every feed's instrument present -> complete.
        let full: Vec<MarketEvent> = PYTH_FEEDS
            .iter()
            .enumerate()
            .map(|(i, (_, inst))| tick(inst, 200 + i as i64))
            .collect();
        let (received, missing) = pyth_completeness(&full);
        assert_eq!(received, PYTH_FEEDS.len());
        assert!(missing.is_empty());
    }
}
