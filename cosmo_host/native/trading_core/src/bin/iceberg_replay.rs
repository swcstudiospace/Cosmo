//! Replay the trading-events archive from the Iceberg archive tier.
//!
//! Loads `archive.trading_events` at a pinned Iceberg snapshot through
//! the REST catalog of record, reconstructs the events, and emits the
//! canonical archive bytes through the existing replay API — the
//! byte-identical replay proof for the Iceberg Archive Tier W2
//! adoption: for the seeded snapshot the printed SHA-256 must equal
//! the W1 sample manifest's hash.
//!
//! Usage:
//!   iceberg_replay --snapshot-id <ID> [--expect-sha256 <HEX>]
//!
//! Connection settings come from the environment
//! (`ICEBERG_REST_URI`, `ICEBERG_S3_ENDPOINT`, `ICEBERG_S3_ACCESS_KEY_ID`,
//! `ICEBERG_S3_SECRET_ACCESS_KEY`, … — see
//! `trading_core::iceberg_archive::IcebergReplayConfig`). Credentials
//! are never printed. Exit code is 0 only when the replay succeeds and,
//! when `--expect-sha256` is given, the hash matches.
//!
//! Requires the `iceberg-replay` Cargo feature. Paper only: read path
//! over recorded market data; no keys, no writes.

use trading_core::archive::sha256_hex;
use trading_core::iceberg_archive::{
    replay_bytes_at_snapshot, replay_bytes_at_snapshot_verified, IcebergReplayConfig,
};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut snapshot_id: Option<i64> = None;
    let mut expect_sha256: Option<String> = None;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--snapshot-id" => {
                i += 1;
                snapshot_id = args.get(i).and_then(|v| v.parse().ok());
                if snapshot_id.is_none() {
                    eprintln!("--snapshot-id needs an integer value");
                    std::process::exit(2);
                }
            }
            "--expect-sha256" => {
                i += 1;
                expect_sha256 = args.get(i).cloned();
                if expect_sha256.is_none() {
                    eprintln!("--expect-sha256 needs a hex value");
                    std::process::exit(2);
                }
            }
            other => {
                eprintln!("unknown argument {other:?}");
                std::process::exit(2);
            }
        }
        i += 1;
    }
    let snapshot_id = match snapshot_id {
        Some(id) => id,
        None => {
            eprintln!("usage: iceberg_replay --snapshot-id <ID> [--expect-sha256 <HEX>]");
            std::process::exit(2);
        }
    };

    // Normalise (trim + lowercase) and validate the hex shape of the
    // expected digest before use; never echo the raw caller-supplied
    // value (log injection via wrapped scripts).
    let expected_normalized = expect_sha256.map(|expected| {
        let normalized = expected.trim().to_ascii_lowercase();
        if normalized.len() != 64 || !normalized.bytes().all(|b| b.is_ascii_hexdigit()) {
            eprintln!("--expect-sha256 must be a 64-character hex digest");
            std::process::exit(2);
        }
        normalized
    });

    let config = match IcebergReplayConfig::from_env() {
        Ok(c) => c,
        Err(e) => {
            eprintln!("config: {e}");
            std::process::exit(2);
        }
    };
    // With an expected hash, go through the library's verified path
    // (PR #248 finding F-2): a mismatch is a hard failure inside
    // `replay_bytes_at_snapshot_verified`, not a printed afterthought.
    let result = match &expected_normalized {
        Some(expected) => replay_bytes_at_snapshot_verified(&config, snapshot_id, expected),
        None => replay_bytes_at_snapshot(&config, snapshot_id),
    };
    match result {
        Ok(bytes) => {
            let sha = sha256_hex(&bytes);
            let count = bytes.lines().filter(|l| !l.trim().is_empty()).count();
            println!("snapshot_id: {snapshot_id}");
            println!("events: {count}");
            println!("sha256: {sha}");
            if expected_normalized.is_some() {
                println!("manifest match: true");
            } else {
                println!("manifest match: not checked (no --expect-sha256 given)");
            }
        }
        Err(e) => {
            eprintln!("replay failed: {e}");
            std::process::exit(1);
        }
    }
}
