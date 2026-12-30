//! `shadow_session` binary (Trading Revival A3): the shadow-only
//! driver for the series-consumption contract in
//! `trading_core::shadow_session`.
//!
//!   shadow_session run <series-dir> <dia|sqd> <out-dir> [run-id] [--spec <strategy-spec.json>]
//!
//! Loads an archived series (A1 DIA archive or A2 SQD series),
//! verifies it against its manifest, steps a strategy across the
//! window through the governed session path, and writes two
//! artefacts under <out-dir>: `shadow-report.json` (the close-out
//! record) and `evaluation-ledger.jsonl` (one line per evaluation
//! point, in step order).
//!
//! The strategy defaults to the charter vehicle
//! (`sma-crossover-vehicle` on PLUME). `--spec` (Trading Revival
//! B2 — the forge→trading bridge) names a strategy-spec JSON file:
//! either a bare `BacktestSpec` or the forge strategy envelope
//! (`{"backtest": {...}, "hypothesis": {...}}`) whose `backtest`
//! member is the spec; the envelope's hypothesis is the forge
//! artefact's concern and is not consumed here. The loaded spec is
//! validated with `BacktestSpec::validate` before anything runs.
//!
//! Separation from the live P3 window, by construction:
//! - this is a separate binary; the live `paper_session` binary has
//!   no shadow subcommand and never calls this code path;
//! - both the series dir and the out dir are refused inside the P3
//!   artefact tree (`/data/administrator/paper-run-2026-12-29/`);
//! - the run is read-only over the series and writes only under
//!   <out-dir>.
//!
//! Paper only, simulated funds only. Shadow evaluations never touch
//! the live book, any broker path, or real funds.

use std::env;
use std::path::Path;
use std::process::ExitCode;

use trading_core::backtest::BacktestSpec;
use trading_core::host::{provision_keyring, KeySource};
use trading_core::learning::LessonKeyring;
use trading_core::money::Decimal;
use trading_core::shadow_session::{load_series, refuse_p3_path, run_shadow_session, SeriesKind};

/// The charter strategy vehicle (session.rs): the SMA crossover that
/// ships as the component's vehicle — a vehicle for proving the
/// consumption contract, not a new strategy.
fn vehicle_spec() -> BacktestSpec {
    BacktestSpec {
        strategy_id: "sma-crossover-vehicle".to_string(),
        instrument: "PLUME".to_string(),
        short_window: 2,
        long_window: 3,
        order_quantity: Decimal::parse("100").expect("literal parses"),
        initial_cash: Decimal::parse("100000").expect("literal parses"),
        fee_bps: 10,
        slippage_bps: 5,
        slippage_tolerance_bps: 5,
        legacy_slippage_tolerance_defaulted: false,
        latency_events: 1,
    }
}

/// The prepared production lesson-key secret path — the same
/// owner-installed file the live runner consumes (D1 preparation).
const LESSON_KEY_SECRET_PATH: &str = "/data/administrator/cosmo-trading/lesson-key.secret";

/// The shadow runner's keyring, under the live runner's posture
/// (PR #426 F-9): when the prepared secret file is present the
/// session provisions from it through the W5 seam; when absent it
/// runs under the labelled dev default, exactly as pre-provisioning
/// live sessions do — and the posture is surfaced in every
/// per-step session report the engine produces. The runner never
/// creates the secret.
fn shadow_keyring() -> Result<LessonKeyring, String> {
    match std::fs::symlink_metadata(LESSON_KEY_SECRET_PATH) {
        Ok(_) => Ok(
            *provision_keyring(&KeySource::SecretFile(std::path::PathBuf::from(
                LESSON_KEY_SECRET_PATH,
            )))?
            .keyring(),
        ),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(LessonKeyring::dev_default()),
        Err(e) => Err(format!(
            "lesson key provisioning: cannot stat {LESSON_KEY_SECRET_PATH}: {e}"
        )),
    }
}

/// Load a strategy spec from a JSON file (B2): the forge strategy
/// envelope (`{"backtest": {...}, ...}`) contributes its `backtest`
/// member; a bare `BacktestSpec` file is taken whole. The spec is
/// validated before it is handed back — an invalid spec is a named
/// refusal, never a run.
fn load_strategy_spec(path: &Path) -> Result<BacktestSpec, String> {
    let text = std::fs::read_to_string(path)
        .map_err(|e| format!("cannot read strategy spec {}: {e}", path.display()))?;
    let value: serde_json::Value = serde_json::from_str(&text)
        .map_err(|e| format!("strategy spec {} is not valid JSON: {e}", path.display()))?;
    let spec_value = match value.get("backtest") {
        Some(backtest) => backtest.clone(),
        None => value,
    };
    let spec: BacktestSpec = serde_json::from_value(spec_value).map_err(|e| {
        format!(
            "strategy spec {} does not carry a BacktestSpec: {e}",
            path.display()
        )
    })?;
    spec.validate()
        .map_err(|e| format!("strategy spec {} is invalid: {e}", path.display()))?;
    Ok(spec)
}

fn run(
    series_dir: &Path,
    kind: SeriesKind,
    out_dir: &Path,
    run_id: &str,
    spec: &BacktestSpec,
) -> Result<String, String> {
    refuse_p3_path(series_dir, "series dir")?;
    refuse_p3_path(out_dir, "out dir")?;
    // The output must not land in (or on) the series being read:
    // the run writes its report + ledger into the out dir, and
    // writing into the archive would corrupt the evidence it
    // claims to consume (PR #426 F-3).
    let resolved_series = trading_core::shadow_session::resolved(series_dir);
    let resolved_out = trading_core::shadow_session::resolved(out_dir);
    if resolved_out.starts_with(&resolved_series) {
        return Err(format!(
            "refusing out dir {}: inside or equal to the series dir {} (shadow outputs never write into the archive they consume)",
            out_dir.display(),
            series_dir.display()
        ));
    }
    let (identity, events) = load_series(series_dir, kind, &spec.instrument)?;
    let keyring = shadow_keyring()?;
    let report = run_shadow_session(run_id, &identity, &events, spec, &keyring)?;
    // Serialise BOTH artefacts before writing either (PR #426
    // F-10): a serialisation failure must not leave a fresh report
    // pointing at a missing or stale ledger.
    let report_json = serde_json::to_string_pretty(&report)
        .map_err(|e| format!("shadow report serialisation failed: {e}"))?;
    let mut ledger_text = String::new();
    for evaluation in &report.evaluations {
        ledger_text.push_str(
            &serde_json::to_string(evaluation)
                .map_err(|e| format!("evaluation serialisation failed: {e}"))?,
        );
        ledger_text.push('\n');
    }
    // Re-run every path guard immediately before the write
    // (PR #426 F-5): the checks above ran before a full shadow
    // run; a path swapped in between must not redirect the write.
    refuse_p3_path(series_dir, "series dir")?;
    refuse_p3_path(out_dir, "out dir")?;
    if trading_core::shadow_session::resolved(out_dir)
        .starts_with(trading_core::shadow_session::resolved(series_dir))
    {
        return Err(
            "refusing out dir: inside or equal to the series dir (re-check before write)"
                .to_string(),
        );
    }
    std::fs::create_dir_all(out_dir)
        .map_err(|e| format!("cannot create out dir {}: {e}", out_dir.display()))?;
    // After creation, re-resolve the out dir itself (a swapped
    // parent symlink is visible now) and refuse any leaf that is
    // a symlink: the writes below must land in the checked
    // directory, never through a planted link (PR #426 F-15,
    // following the A1 driver's O_NOFOLLOW posture within std).
    refuse_p3_path(out_dir, "out dir")?;
    if trading_core::shadow_session::resolved(out_dir)
        .starts_with(trading_core::shadow_session::resolved(series_dir))
    {
        return Err(
            "refusing out dir: inside or equal to the series dir (re-check after creation)"
                .to_string(),
        );
    }
    let report_path = out_dir.join("shadow-report.json");
    let ledger_path = out_dir.join("evaluation-ledger.jsonl");
    for leaf in [&report_path, &ledger_path] {
        if let Ok(meta) = std::fs::symlink_metadata(leaf) {
            if meta.file_type().is_symlink() {
                return Err(format!(
                    "refusing to write {}: the leaf is a symlink",
                    leaf.display()
                ));
            }
        }
    }
    std::fs::write(&report_path, format!("{report_json}\n"))
        .map_err(|e| format!("cannot write {}: {e}", report_path.display()))?;
    std::fs::write(&ledger_path, ledger_text)
        .map_err(|e| format!("cannot write {}: {e}", ledger_path.display()))?;
    Ok(format!(
        "shadow run {run_id}: strategy={} series {} verified={} evaluations={} fills={} ledger_entries={} trial_balance={} report={} ledger={}",
        report.strategy_id,
        report.series.archive_sha256,
        report.series.verified,
        report.evaluations.len(),
        report.total_fills,
        report.ledger_entries,
        report.ledger_trial_balance,
        report_path.display(),
        ledger_path.display()
    ))
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    // `--spec <path>` may appear anywhere after `run`; pull it out
    // before the positional parse (B2).
    let mut positional: Vec<String> = Vec::new();
    let mut spec_path: Option<String> = None;
    let mut iter = args.iter();
    let mut parse_error: Option<String> = None;
    while let Some(arg) = iter.next() {
        if arg == "--spec" && !positional.is_empty() {
            match iter.next() {
                Some(path) => spec_path = Some(path.clone()),
                None => parse_error = Some("--spec requires a path argument".to_string()),
            }
        } else {
            positional.push(arg.clone());
        }
    }
    let result = match parse_error {
        Some(e) => Err(e),
        None => match positional.get(1).map(String::as_str) {
            Some("run") if (5..=6).contains(&positional.len()) => {
                let kind = match positional[3].as_str() {
                    "dia" => Ok(SeriesKind::DiaArchive),
                    "sqd" => Ok(SeriesKind::SqdSeries),
                    other => Err(format!("unknown series kind {other}: expected dia|sqd")),
                };
                let spec = match &spec_path {
                    Some(path) => load_strategy_spec(Path::new(path)),
                    None => Ok(vehicle_spec()),
                };
                match (kind, spec) {
                    (Ok(kind), Ok(spec)) => run(
                        Path::new(&positional[2]),
                        kind,
                        Path::new(&positional[4]),
                        positional.get(5).map(String::as_str).unwrap_or("shadow-a3"),
                        &spec,
                    ),
                    (Err(e), _) => Err(e),
                    (_, Err(e)) => Err(e),
                }
            }
            _ => Err(
                "usage: shadow_session run <series-dir> <dia|sqd> <out-dir> [run-id] [--spec <strategy-spec.json>]"
                    .to_string(),
            ),
        },
    };
    match result {
        Ok(line) => {
            println!("{line}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("shadow_session: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vehicle_spec_is_the_charter_vehicle() {
        let spec = vehicle_spec();
        spec.validate().unwrap();
        assert_eq!(spec.strategy_id, "sma-crossover-vehicle");
        assert_eq!(spec.instrument, "PLUME");
    }

    #[test]
    fn run_refuses_the_p3_tree_for_output() {
        let out = std::path::PathBuf::from("/data/administrator/paper-run-2026-12-29/shadow-drill");
        let err = run(
            Path::new("/data/administrator/trading-archive/dia-plume"),
            SeriesKind::DiaArchive,
            &out,
            "drill",
            &vehicle_spec(),
        )
        .unwrap_err();
        assert!(err.contains("P3 artefact tree"), "got: {err}");
    }

    fn write_temp_spec(name: &str, body: &str) -> std::path::PathBuf {
        let path = std::env::temp_dir().join(format!(
            "shadow-session-spec-{}-{name}",
            std::process::id()
        ));
        std::fs::write(&path, body).expect("temp spec writes");
        path
    }

    #[test]
    fn spec_loader_reads_the_forge_envelope() {
        let path = write_temp_spec(
            "envelope.json",
            r#"{"backtest": {"strategy_id": "plume-forge-sma-2-5", "instrument": "PLUME", "short_window": 2, "long_window": 5, "order_quantity": "250", "initial_cash": "100000", "fee_bps": 10, "slippage_bps": 5, "slippage_tolerance_bps": 5, "latency_events": 1}, "hypothesis": {"statement": "fixed in the spec"}}"#,
        );
        let spec = load_strategy_spec(&path).expect("envelope spec loads");
        assert_eq!(spec.strategy_id, "plume-forge-sma-2-5");
        assert_eq!(spec.long_window, 5);
        std::fs::remove_file(&path).ok();
    }

    #[test]
    fn spec_loader_reads_a_bare_backtest_spec() {
        let path = write_temp_spec(
            "bare.json",
            r#"{"strategy_id": "bare-spec", "instrument": "PLUME", "short_window": 2, "long_window": 3, "order_quantity": "100", "initial_cash": "100000", "fee_bps": 10, "slippage_bps": 5, "slippage_tolerance_bps": 5, "latency_events": 1}"#,
        );
        let spec = load_strategy_spec(&path).expect("bare spec loads");
        assert_eq!(spec.strategy_id, "bare-spec");
        std::fs::remove_file(&path).ok();
    }

    #[test]
    fn spec_loader_refuses_unordered_windows() {
        let path = write_temp_spec(
            "bad-windows.json",
            r#"{"backtest": {"strategy_id": "bad", "instrument": "PLUME", "short_window": 5, "long_window": 5, "order_quantity": "250", "initial_cash": "100000", "fee_bps": 10, "slippage_bps": 5, "slippage_tolerance_bps": 5, "latency_events": 1}}"#,
        );
        let err = load_strategy_spec(&path).unwrap_err();
        assert!(err.contains("short_window"), "got: {err}");
        std::fs::remove_file(&path).ok();
    }

    #[test]
    fn spec_loader_refuses_a_missing_file_and_malformed_json() {
        let missing = std::path::PathBuf::from("/nonexistent/shadow-spec.json");
        assert!(load_strategy_spec(&missing)
            .unwrap_err()
            .contains("cannot read strategy spec"));
        let path = write_temp_spec("malformed.json", "{not json");
        assert!(load_strategy_spec(&path)
            .unwrap_err()
            .contains("not valid JSON"));
        std::fs::remove_file(&path).ok();
    }
}
