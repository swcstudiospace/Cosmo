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
use std::process::ExitCode;
use trading_core::archive::read_archive;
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
    let bytes = match std::fs::read_to_string(path) {
        Ok(bytes) => bytes,
        Err(e) => {
            eprintln!("cannot read archive {path}: {e}");
            return ExitCode::from(2);
        }
    };
    if bytes.len() > MAX_ARCHIVE_BYTES {
        eprintln!(
            "archive {path} is {} bytes, over the {MAX_ARCHIVE_BYTES}-byte ingestion bound",
            bytes.len()
        );
        return ExitCode::from(2);
    }
    let events = match read_archive(&bytes) {
        Ok(events) => events,
        Err(e) => {
            eprintln!("cannot parse archive {path}: {e}");
            return ExitCode::from(2);
        }
    };
    if events.len() > MAX_EVENTS {
        eprintln!(
            "archive {path} holds {} events, over the {MAX_EVENTS}-event ingestion bound",
            events.len()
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
        latency_events: 1,
    };

    let first = match run_backtest(&events, &spec) {
        Ok(result) => result,
        Err(e) => {
            eprintln!("backtest failed: {e}");
            return ExitCode::from(1);
        }
    };
    let second = match run_backtest(&events, &spec) {
        Ok(result) => result,
        Err(e) => {
            eprintln!("backtest re-run failed: {e}");
            return ExitCode::from(1);
        }
    };

    let summary = serde_json::json!({
        "archive": path,
        "events": events.len(),
        "instrument": instrument,
        "input_archive_sha256": first.input_archive_sha256,
        "ticks_considered": first.ticks_considered,
        "outcomes": first.outcomes.len(),
        "fills": first.fills.len(),
        "final_equity": first.final_report.equity.to_string(),
        "realized_pnl": first.final_report.realized_pnl.to_string(),
        "total_fees": first.final_report.total_fees.to_string(),
        "run_hash_first": first.run_hash,
        "run_hash_second": second.run_hash,
        "reproducible": first.run_hash == second.run_hash && first == second,
    });
    println!(
        "{}",
        serde_json::to_string_pretty(&summary).expect("summary serialisation is infallible")
    );
    if first.run_hash == second.run_hash {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}
