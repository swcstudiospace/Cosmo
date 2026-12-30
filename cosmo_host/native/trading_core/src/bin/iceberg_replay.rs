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
//!   iceberg_replay --snapshot-id <ID> --expect-sha256 <HEX>
//!   iceberg_replay --snapshot-id <ID> --allow-unverified
//!
//! The manifest check is on by default (PR #248 finding F-12): an
//! expected SHA-256 is required, and the replay fails unless the
//! bytes hash to it. `--allow-unverified` is the explicit opt-out
//! for exploratory runs; its output labels the digest UNVERIFIED.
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
    replay_bytes_at_snapshot_unverified, replay_bytes_at_snapshot_verified, IcebergReplayConfig,
};

fn usage_exit(msg: &str) -> ! {
    eprintln!("{msg}");
    eprintln!(
        "usage: iceberg_replay --snapshot-id <ID> --expect-sha256 <HEX> \
         (or --allow-unverified)"
    );
    std::process::exit(2);
}

/// Next CLI value for `flag` (F-11): a missing value and a following
/// flag (e.g. `--snapshot-id --expect-sha256 …`) are distinct errors,
/// never silently consumed as the value.
fn flag_value(args: &[String], i: &mut usize, flag: &str) -> String {
    *i += 1;
    match args.get(*i) {
        Some(v) if !v.starts_with("--") => v.clone(),
        Some(_) => usage_exit(&format!("{flag} needs a value (got another flag)")),
        None => usage_exit(&format!("{flag} needs a value")),
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut snapshot_id: Option<i64> = None;
    let mut expect_sha256: Option<String> = None;
    let mut allow_unverified = false;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--snapshot-id" => {
                let raw = flag_value(&args, &mut i, "--snapshot-id");
                snapshot_id = Some(match raw.parse::<i64>() {
                    Ok(id) if id >= 0 => id,
                    Ok(_) => usage_exit("--snapshot-id must be non-negative"),
                    Err(_) => usage_exit("--snapshot-id needs an integer value"),
                });
            }
            "--expect-sha256" => {
                expect_sha256 = Some(flag_value(&args, &mut i, "--expect-sha256"));
            }
            "--allow-unverified" => {
                allow_unverified = true;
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
        None => usage_exit("missing required --snapshot-id"),
    };

    // Fail closed on integrity (F-12): without an expected hash the
    // replay would emit whatever the warehouse served, checked
    // against nothing. The opt-out must be explicit — and the two
    // modes are alternatives, never both: passing both is a usage
    // error, not a silent win for either.
    if expect_sha256.is_some() && allow_unverified {
        usage_exit("--expect-sha256 and --allow-unverified are alternatives; pass only one");
    }
    if expect_sha256.is_none() && !allow_unverified {
        usage_exit(
            "--expect-sha256 is required (pass --allow-unverified to emit \
             an explicitly unverified replay)",
        );
    }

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
        None => replay_bytes_at_snapshot_unverified(&config, snapshot_id),
    };
    match result {
        Ok(bytes) => {
            let sha = sha256_hex(&bytes);
            let count = bytes.lines().filter(|l| !l.trim().is_empty()).count();
            println!("snapshot_id: {snapshot_id}");
            println!("events: {count}");
            if expected_normalized.is_some() {
                // Verified path: `replay_bytes_at_snapshot_verified`
                // already required this hash to match inside the lib.
                println!("sha256: {sha}");
                println!("manifest match: true");
            } else {
                // F-5: label the digest unverified on its own line so
                // scripts parsing `sha256:` cannot mistake it for a
                // manifest-verified hash.
                println!("sha256 (unverified): {sha}");
                println!(
                    "manifest match: not checked (no --expect-sha256 given; \
                     sha256 above is UNVERIFIED)"
                );
            }
        }
        Err(e) => {
            eprintln!("replay failed: {e}");
            std::process::exit(1);
        }
    }
}
