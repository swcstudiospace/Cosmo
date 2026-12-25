//! Worked-example runner for the W2 backtest engine.
//!
//! Usage:
//!   backtest_demo <archive.jsonl> [instrument] [quantity]
//!
//! Reads a W1 canonical archive, runs the moving-average crossover
//! backtest **twice** over it, and prints both run hashes plus a compact
//! summary as JSON. Identical hashes are the W2 reproducibility proof,
//! demonstrated on whatever archive is supplied — including the W1 live
//! sample built from SQD/DIA/CMC/Pyth sources.
//!
//! Paper only: no network IO, no keys, nothing leaves the machine.
//!
//! Ingestion is bounded: an archive larger than 64 MiB or holding
//! more than 1,000,000 events is refused before any replay, so a
//! hostile or corrupt file cannot exhaust the host. The double run
//! is deliberate — identical hashes are the reproducibility proof.

use std::env;
use std::io::Read;
use std::process::ExitCode;
use trading_core::archive::{canonical_archive_len_capped, read_archive_bounded};
use trading_core::backtest::{run_backtest, BacktestSpec};
use trading_core::money::Decimal;

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    let Some(path) = args.get(1) else {
        eprintln!("usage: backtest_demo <archive.jsonl> [instrument] [quantity]");
        return ExitCode::from(2);
    };
    let instrument = args.get(2).map(String::as_str).unwrap_or("PLUME");
    let quantity = args.get(3).map(String::as_str).unwrap_or("100");

    const MAX_ARCHIVE_BYTES: usize = 64 * 1024 * 1024;
    const MAX_EVENTS: usize = 1_000_000;
    // Bound enforced while reading: metadata pre-check plus a reader
    // capped at MAX+1 bytes, so an oversized file is refused without
    // ever being loaded whole into memory.
    let file = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(e) => {
            eprintln!("cannot read archive {path}: {e}");
            return ExitCode::from(2);
        }
    };
    if let Ok(meta) = file.metadata() {
        if meta.len() > MAX_ARCHIVE_BYTES as u64 {
            eprintln!(
                "archive {path} is {} bytes, over the {MAX_ARCHIVE_BYTES}-byte ingestion bound",
                meta.len()
            );
            return ExitCode::from(2);
        }
    }
    let mut bytes = String::new();
    if let Err(e) = file
        .take(MAX_ARCHIVE_BYTES as u64 + 1)
        .read_to_string(&mut bytes)
    {
        eprintln!("cannot read archive {path}: {e}");
        return ExitCode::from(2);
    }
    if bytes.len() > MAX_ARCHIVE_BYTES {
        eprintln!("archive {path} is over the {MAX_ARCHIVE_BYTES}-byte ingestion bound");
        return ExitCode::from(2);
    }
    // Event bound enforced during parsing, not after it.
    let events = match read_archive_bounded(&bytes, MAX_EVENTS) {
        Ok(events) => events,
        Err(e) => {
            eprintln!("cannot parse archive {path}: {e}");
            return ExitCode::from(2);
        }
    };
    // Working-set bound: the byte/event caps bound the input, but a
    // crafted archive can still inflate the *decoded* set (long
    // event_id/price strings on many events). Bound the decoded form
    // itself — its canonical serialisation plus a fixed per-event
    // allowance for the in-memory structs — before any replay.
    const MAX_WORKING_SET_BYTES: usize = 256 * 1024 * 1024;
    // Bounded check (F-6): sum per-event lengths with early exit,
    // never materialising the full canonical serialisation.
    let allowance = events.len().saturating_mul(128);
    let cap = MAX_WORKING_SET_BYTES.saturating_sub(allowance);
    if canonical_archive_len_capped(&events, cap).is_none() {
        eprintln!(
            "archive {path} decodes to over the {MAX_WORKING_SET_BYTES}-byte working-set bound"
        );
        return ExitCode::from(2);
    }
    let spec = BacktestSpec {
        strategy_id: "sma-crossover-demo".to_string(),
        instrument: instrument.to_string(),
        short_window: 2,
        long_window: 3,
        order_quantity: match Decimal::parse(quantity) {
            Ok(q) => q,
            Err(e) => {
                eprintln!("invalid quantity {quantity:?}: {e}");
                return ExitCode::from(2);
            }
        },
        initial_cash: Decimal::parse("100000").expect("constant parses"),
        fee_bps: 10,
        slippage_bps: 5,
        slippage_tolerance_bps: 5,
        legacy_slippage_tolerance_defaulted: false,
        latency_events: 1,
    };

    let first = match run_backtest(&events, &spec) {
        Ok(result) => result,
        Err(e) => {
            eprintln!("backtest failed: {e}");
            return ExitCode::from(1);
        }
    };
    // W7 (PR #247 F-5): the demo used to retain the entire first
    // result while the identical second run repeated every
    // allocation, doubling the retained peak on top of each run's
    // own transients. The fingerprint below binds the CONTENT of
    // every result field without retaining the fields: the run
    // hash (a SHA-256 over the canonical serialisation of the
    // whole result), a content hash of each collection field,
    // and the final report compared whole (PR #280 F-2/F-8 —
    // lengths alone would not detect a same-length difference).
    let content_hash = |v: &serde_json::Value| -> String {
        trading_core::archive::sha256_hex(
            &serde_json::to_string(v).expect("serialisation is infallible"),
        )
    };
    let first_fingerprint = (
        first.run_hash.clone(),
        first.input_archive_sha256.clone(),
        first.ticks_considered,
        content_hash(&serde_json::to_value(&first.outcomes).expect("serialisation is infallible")),
        content_hash(&serde_json::to_value(&first.fills).expect("serialisation is infallible")),
        content_hash(
            &serde_json::to_value(&first.equity_curve).expect("serialisation is infallible"),
        ),
        content_hash(
            &serde_json::to_value(&first.halt_receipts).expect("serialisation is infallible"),
        ),
        first.final_report.clone(),
    );
    drop(first);
    let second = match run_backtest(&events, &spec) {
        Ok(result) => result,
        Err(e) => {
            eprintln!("backtest re-run failed: {e}");
            return ExitCode::from(1);
        }
    };

    let reproducible = first_fingerprint.0 == second.run_hash
        && first_fingerprint.1 == second.input_archive_sha256
        && first_fingerprint.2 == second.ticks_considered
        && first_fingerprint.3
            == content_hash(
                &serde_json::to_value(&second.outcomes).expect("serialisation is infallible"),
            )
        && first_fingerprint.4
            == content_hash(
                &serde_json::to_value(&second.fills).expect("serialisation is infallible"),
            )
        && first_fingerprint.5
            == content_hash(
                &serde_json::to_value(&second.equity_curve).expect("serialisation is infallible"),
            )
        && first_fingerprint.6
            == content_hash(
                &serde_json::to_value(&second.halt_receipts).expect("serialisation is infallible"),
            )
        && first_fingerprint.7 == second.final_report;
    let summary = serde_json::json!({
        "archive": path,
        "events": events.len(),
        "instrument": instrument,
        "input_archive_sha256": second.input_archive_sha256,
        "ticks_considered": second.ticks_considered,
        "outcomes": second.outcomes.len(),
        "fills": second.fills.len(),
        "final_equity": second.final_report.equity.to_string(),
        "realized_pnl": second.final_report.realized_pnl.to_string(),
        "total_fees": second.final_report.total_fees.to_string(),
        "run_hash_first": first_fingerprint.0,
        "run_hash_second": second.run_hash,
        "reproducible": reproducible,
    });
    println!(
        "{}",
        serde_json::to_string_pretty(&summary).expect("summary serialisation is infallible")
    );
    if reproducible {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}
