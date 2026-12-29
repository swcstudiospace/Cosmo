//! `paper_session` binary (paper-run phase, P2): the operational
//! driver for one governed paper session.
//!
//! Two subcommands, mirroring the estate's existing split between
//! fetching (`build_sample`) and replay (`backtest_demo`):
//!
//!   paper_session fetch <payload-dir>
//!     Fetch the live wired feeds once, recording each payload and
//!     its HTTP outcome into <payload-dir> (`fetch_report.json`).
//!     DIA is the price source of record; CoinMarketCap is the
//!     reference cross-check and is retried with backoff on 429
//!     (its known rate limit); SQD is fetched as the warm-up /
//!     replay-verification sample; Pyth Hermes is attempted and
//!     its standing keyless 401 is recorded as the feed's absence —
//!     never fabricated, never fatal.
//!
//!   paper_session run <payload-dir> [run-id] [out-file]
//!     Assemble the recorded payloads through the source adapters
//!     and run one governed paper session over them
//!     (`trading_core::session`), printing the session report as
//!     JSON (and writing it to out-file when given). Feeds whose
//!     fetch failed enter the session as recorded absences.
//!
//! Paper only: the fetch is data-read against the egress
//! allowlist; the run executes the paper broker. Nothing here
//! touches a wallet, an exchange credential, or a real venue.
//! Starting a live session is P3's act, behind the owner's
//! run-start ruling — this binary is the mechanism, not the ruling.
//!
//! Lesson keyring: `run` consumes the W5 provisioning seam
//! (`trading_core::host`). When the prepared secret file (see
//! `LESSON_KEY_SECRET_PATH`) is present, the session provisions
//! from it; when absent, it runs under the labelled dev default,
//! exactly as pre-provisioning sessions did. The runner never
//! creates the secret — installing it is the owner's act.

use std::env;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::Duration;

use trading_core::backtest::BacktestSpec;
use trading_core::host::{provision_keyring, KeySource, ProvisionedKeyring};
use trading_core::learning::LessonKeyring;
use trading_core::money::Decimal;
use trading_core::session::{run_session, FeedInput, FeedState, SessionConfig};
use trading_core::source::{CmcAdapter, DiaAdapter, PythHermesAdapter, SourceAdapter};

/// The prepared production lesson-key secret path (D1
/// preparation, KEY-PROVISIONING-PREP.md §2.1): the single owner
/// act installs the secret here, mode 0600, and this runner is its
/// consumer. The file's absence is the normal pre-provisioning
/// state and changes nothing (see `runner_keyring`).
const LESSON_KEY_SECRET_PATH: &str = "/data/administrator/cosmo-trading/lesson-key.secret";

/// Environment override for the lesson-key secret path. Exists so
/// shadow/test runs can point the runner at throwaway test
/// material under a clearly-test path without ever touching the
/// prepared owner path above; unset in the P3 cadence, so the
/// prepared path governs there.
const LESSON_KEY_SECRET_PATH_ENV: &str = "COSMO_TRADING_LESSON_KEY_FILE";

/// The lesson-key secret path this run provisions from: the
/// prepared owner path, unless the test/shadow override names
/// another file.
fn lesson_key_secret_path() -> PathBuf {
    match env::var_os(LESSON_KEY_SECRET_PATH_ENV) {
        Some(value) if !value.is_empty() => PathBuf::from(value),
        _ => PathBuf::from(LESSON_KEY_SECRET_PATH),
    }
}

/// The keyring a session runs under, consuming the W5 seam
/// (`trading_core::host::provision_keyring`):
///
/// - When the secret file at `secret_path` exists, provision from
///   it via `KeySource::SecretFile`. A present-but-unreadable or
///   malformed file is a hard error, never a silent fallback: a
///   provisioned posture must never be *claimed* by falling back,
///   and a broken owner act must surface loudly.
/// - When it does not exist, fall back to the labelled dev
///   default — exactly the posture every pre-provisioning session
///   ran under, honestly reported in the session report.
///
/// Provisioning the secret itself remains the owner's act; this
/// runner only consumes the seam.
enum RunnerKeyring {
    DevDefault(LessonKeyring),
    Provisioned(ProvisionedKeyring),
}

impl RunnerKeyring {
    fn keyring(&self) -> &LessonKeyring {
        match self {
            RunnerKeyring::DevDefault(keyring) => keyring,
            RunnerKeyring::Provisioned(provisioned) => provisioned.keyring(),
        }
    }
}

fn runner_keyring(secret_path: &Path) -> Result<RunnerKeyring, String> {
    if secret_path.exists() {
        let provisioned = provision_keyring(&KeySource::SecretFile(secret_path.to_path_buf()))?;
        Ok(RunnerKeyring::Provisioned(provisioned))
    } else {
        Ok(RunnerKeyring::DevDefault(LessonKeyring::dev_default()))
    }
}

const DIA_URL: &str = "https://api.diadata.org/v1/quotation/PLUME";
const CMC_URL: &str =
    "https://pro-api.coinmarketcap.com/public-api/v3/cryptocurrency/quotes/latest?id=35364&convert=USD";
const PYTH_URL: &str = "https://hermes.pyth.network/v2/updates/price/latest?ids[]=ded84d57dbf810bf86b97936f12e1f01b8d6d01c251a4d6eac592147988d475c";
const SQD_HEAD_URL: &str = "https://portal.sqd.dev/datasets/plume-mainnet/head";

struct FetchOutcome {
    source: &'static str,
    file: &'static str,
    http: Option<u32>,
    detail: String,
    /// Unix seconds when this payload was fetched; becomes the
    /// events' ingest stamp at run time (0 when a report predates
    /// the field).
    fetched_at: i64,
}

fn now_unix_seconds() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// One curl GET to a file; returns the HTTP status code. The URL
/// goes last, behind `--`, so a URL can never be parsed as curl
/// options (the witness_anchor F-22 discipline).
fn curl_to_file(url: &str, out: &Path) -> Result<u32, String> {
    if !url.starts_with("https://") {
        return Err(format!("refusing non-https fetch URL: {url}"));
    }
    let output = Command::new("curl")
        .args(["-s", "-m", "30", "-o"])
        .arg(out)
        .args(["-w", "%{http_code}", "--", url])
        .output()
        .map_err(|e| format!("curl spawn: {e}"))?;
    let code = String::from_utf8_lossy(&output.stdout).trim().to_string();
    code.parse::<u32>()
        .map_err(|_| format!("curl: unexpected status output {code:?}"))
}

/// Fetch with the CoinMarketCap discipline: a 429 is the feed's
/// known rate limit, so back off and retry a bounded number of
/// times before recording the outcome.
fn fetch_with_backoff(url: &str, out: &Path, attempts: u32) -> (Option<u32>, String) {
    let mut last = None;
    for attempt in 0..attempts {
        match curl_to_file(url, out) {
            Ok(200) => return (Some(200), "http 200".to_string()),
            Ok(code) => {
                last = Some(code);
                if code == 429 && attempt + 1 < attempts {
                    std::thread::sleep(Duration::from_secs(2u64.pow(attempt + 1)));
                    continue;
                }
                return (Some(code), format!("http {code}"));
            }
            Err(e) => return (None, e),
        }
    }
    (last, format!("http {} after {attempts} attempts", last.unwrap_or(0)))
}

fn fetch(dir: &Path) -> Result<Vec<FetchOutcome>, String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    let mut outcomes = Vec::new();

    let (http, detail) = fetch_with_backoff(DIA_URL, &dir.join("dia_plume.json"), 1);
    outcomes.push(FetchOutcome { source: "dia", file: "dia_plume.json", http, detail, fetched_at: now_unix_seconds() });

    let (http, detail) = fetch_with_backoff(CMC_URL, &dir.join("cmc_plume.json"), 4);
    outcomes.push(FetchOutcome { source: "coinmarketcap", file: "cmc_plume.json", http, detail, fetched_at: now_unix_seconds() });

    // SQD warm-up: the archive head is the liveness + replay
    // verification sample for this phase (full archive replay
    // rides the existing archive path).
    let (http, detail) = fetch_with_backoff(SQD_HEAD_URL, &dir.join("sqd_head.json"), 2);
    outcomes.push(FetchOutcome { source: "sqd_portal", file: "sqd_head.json", http, detail, fetched_at: now_unix_seconds() });

    // Pyth: attempted, and its standing keyless 401 is recorded as
    // the feed's absence in the report that follows.
    let (http, detail) = fetch_with_backoff(PYTH_URL, &dir.join("pyth_latest.json"), 1);
    outcomes.push(FetchOutcome { source: "pyth_hermes", file: "pyth_latest.json", http, detail, fetched_at: now_unix_seconds() });

    let report = serde_json::json!({
        "fetched_by": "paper_session fetch",
        "outcomes": outcomes.iter().map(|o| serde_json::json!({
            "source": o.source, "file": o.file, "http": o.http, "detail": o.detail,
            "fetched_at": o.fetched_at,
        })).collect::<Vec<_>>(),
    });
    std::fs::write(
        dir.join("fetch_report.json"),
        serde_json::to_string_pretty(&report).expect("report serialisation is infallible"),
    )
    .map_err(|e| format!("cannot write fetch report: {e}"))?;
    Ok(outcomes)
}

fn load_fetch_report(dir: &Path) -> Vec<FetchOutcome> {
    let Ok(text) = std::fs::read_to_string(dir.join("fetch_report.json")) else {
        return Vec::new();
    };
    let Ok(value) = serde_json::from_str::<serde_json::Value>(&text) else {
        return Vec::new();
    };
    let rows = value
        .get("outcomes")
        .and_then(|o| o.as_array())
        .map(|rows| {
            rows.iter()
                .filter_map(|row| {
                    Some(FetchOutcome {
                        source: match row.get("source")?.as_str()? {
                            "dia" => "dia",
                            "coinmarketcap" => "coinmarketcap",
                            "sqd_portal" => "sqd_portal",
                            "pyth_hermes" => "pyth_hermes",
                            _ => return None,
                        },
                        file: match row.get("file")?.as_str()? {
                            "dia_plume.json" => "dia_plume.json",
                            "cmc_plume.json" => "cmc_plume.json",
                            "sqd_head.json" => "sqd_head.json",
                            "pyth_latest.json" => "pyth_latest.json",
                            _ => return None,
                        },
                        http: row.get("http").and_then(|h| h.as_u64()).map(|h| h as u32),
                        detail: row
                            .get("detail")
                            .and_then(|d| d.as_str())
                            .unwrap_or("")
                            .to_string(),
                        fetched_at: row
                            .get("fetched_at")
                            .and_then(|t| t.as_i64())
                            .unwrap_or(0),
                    })
                })
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    // One outcome per source: a duplicated row must not let a stale
    // first entry shadow the latest fetch — the last row wins.
    let mut deduped: Vec<FetchOutcome> = Vec::new();
    for outcome in rows {
        if let Some(existing) = deduped.iter_mut().find(|o| o.source == outcome.source) {
            *existing = outcome;
        } else {
            deduped.push(outcome);
        }
    }
    deduped
}

fn feed_input(
    dir: &Path,
    outcome: Option<&FetchOutcome>,
    source: &'static str,
    file: &str,
    adapter: &dyn SourceAdapter,
    ingest_ts: i64,
) -> FeedInput {
    let detail = outcome
        .map(|o| o.detail.clone())
        .unwrap_or_else(|| "no fetch outcome recorded".to_string());
    let http_ok = outcome.map(|o| o.http) == Some(Some(200));
    if !http_ok {
        return FeedInput {
            source: source.to_string(),
            state: FeedState::Unavailable,
            detail,
            events: vec![],
        };
    }
    let path = dir.join(file);
    let raw = match std::fs::read_to_string(&path) {
        Ok(raw) => raw,
        Err(e) => {
            return FeedInput {
                source: source.to_string(),
                state: FeedState::Failed,
                detail: format!("payload unreadable: {e}"),
                events: vec![],
            }
        }
    };
    match adapter.parse(&raw, ingest_ts) {
        Ok(events) => FeedInput {
            source: source.to_string(),
            state: FeedState::Present,
            detail,
            events,
        },
        Err(e) => FeedInput {
            source: source.to_string(),
            state: FeedState::Failed,
            detail: format!("parse failed: {e}"),
            events: vec![],
        },
    }
}

fn run(dir: &Path, run_id: &str, out_file: Option<&Path>) -> Result<String, String> {
    let outcomes = load_fetch_report(dir);
    let outcome_for = |source: &str| outcomes.iter().find(|o| o.source == source);
    // Ingest stamps come from the fetch report: each feed's events
    // carry the time that feed's payload was actually fetched, as
    // recorded by `fetch`. Price ticks take their event time from
    // the payloads themselves; the ingest stamp is provenance, and
    // because it is read from the recorded report, a run over a
    // given payload dir stays deterministic (the W2 standard).
    let stamp_for = |source: &str| outcome_for(source).map(|o| o.fetched_at).unwrap_or(0);
    let feeds = vec![
        feed_input(dir, outcome_for("dia"), "dia", "dia_plume.json", &DiaAdapter, stamp_for("dia")),
        feed_input(dir, outcome_for("coinmarketcap"), "coinmarketcap", "cmc_plume.json", &CmcAdapter, stamp_for("coinmarketcap")),
        feed_input(dir, outcome_for("pyth_hermes"), "pyth_hermes", "pyth_latest.json", &PythHermesAdapter, stamp_for("pyth_hermes")),
        // SQD's session role is warm-up / replay verification: its
        // head payload carries no price ticks for the book, so it
        // enters as a recorded status, not as session events.
        FeedInput {
            source: "sqd_portal".to_string(),
            state: if outcome_for("sqd_portal").map(|o| o.http) == Some(Some(200)) {
                FeedState::Present
            } else {
                FeedState::Unavailable
            },
            detail: outcome_for("sqd_portal")
                .map(|o| format!("warm-up head check: {}", o.detail))
                .unwrap_or_else(|| "warm-up head check: no fetch outcome recorded".to_string()),
            events: vec![],
        },
    ];

    let spec = BacktestSpec {
        strategy_id: "sma-crossover-vehicle".to_string(),
        instrument: "PLUME".to_string(),
        short_window: 2,
        long_window: 3,
        order_quantity: Decimal::parse("100").map_err(|e| e.to_string())?,
        initial_cash: Decimal::parse("100000").map_err(|e| e.to_string())?,
        fee_bps: 10,
        slippage_bps: 5,
        slippage_tolerance_bps: 5,
        legacy_slippage_tolerance_defaulted: false,
        latency_events: 1,
    };
    let config = SessionConfig { run_id: run_id.to_string(), spec };
    // Consume the W5 keyring seam: provision from the prepared
    // secret file when the owner's act has installed it, else the
    // labelled dev default — either way the posture is surfaced
    // in the report, never hidden (see `runner_keyring`).
    let runner_keyring = runner_keyring(&lesson_key_secret_path())?;
    let report = run_session(&config, &feeds, runner_keyring.keyring())?;
    let text = serde_json::to_string_pretty(&report)
        .map_err(|e| format!("report serialisation failed: {e}"))?;
    if let Some(path) = out_file {
        std::fs::write(path, &text)
            .map_err(|e| format!("cannot write {}: {e}", path.display()))?;
    }
    Ok(text)
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    let usage = "usage: paper_session fetch <payload-dir> | paper_session run <payload-dir> [run-id] [out-file]";
    let Some(command) = args.get(1) else {
        eprintln!("{usage}");
        return ExitCode::from(2);
    };
    let Some(dir) = args.get(2) else {
        eprintln!("{usage}");
        return ExitCode::from(2);
    };
    let dir = PathBuf::from(dir);
    match command.as_str() {
        "fetch" => match fetch(&dir) {
            Ok(outcomes) => {
                for o in &outcomes {
                    println!("{}: {}", o.source, o.detail);
                }
                ExitCode::SUCCESS
            }
            Err(e) => {
                eprintln!("fetch failed: {e}");
                ExitCode::from(1)
            }
        },
        "run" => {
            let run_id = args.get(3).map(String::as_str).unwrap_or("paper-run-unset");
            let out_file = args.get(4).map(PathBuf::from);
            match run(&dir, run_id, out_file.as_deref()) {
                Ok(text) => {
                    println!("{text}");
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("session failed: {e}");
                    ExitCode::from(1)
                }
            }
        }
        _ => {
            eprintln!("{usage}");
            ExitCode::from(2)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The dev-default fingerprint on record (P3-RUN-RECORD.md,
    /// session 1): the fallback branch must reproduce it exactly.
    const DEV_DEFAULT_FINGERPRINT: &str = "f72806db97c5b05c";

    fn temp_secret_path(tag: &str) -> PathBuf {
        let mut path = env::temp_dir();
        path.push(format!("paper_session-d1b-test-{}-{tag}", std::process::id()));
        path
    }

    #[test]
    fn absent_secret_file_falls_back_to_dev_default() {
        let path = temp_secret_path("absent");
        let _ = std::fs::remove_file(&path);
        assert!(!path.exists());
        let runner = runner_keyring(&path).expect("absent file must fall back, not error");
        let keyring = runner.keyring();
        assert!(keyring.is_dev_default());
        assert_eq!(keyring.fingerprint(), DEV_DEFAULT_FINGERPRINT);
    }

    #[test]
    fn present_secret_file_provisions_from_it() {
        let path = temp_secret_path("present");
        // Throwaway test material only (>= the seam's 16-byte floor).
        std::fs::write(&path, b"d1b-test-secret-material-not-a-real-key").unwrap();
        let runner = runner_keyring(&path).expect("well-formed test secret must provision");
        let keyring = runner.keyring();
        assert!(!keyring.is_dev_default());
        assert_ne!(keyring.fingerprint(), DEV_DEFAULT_FINGERPRINT);
        // Stability: the same file provisions the identical keyring.
        let again = runner_keyring(&path).unwrap();
        assert_eq!(again.keyring().fingerprint(), keyring.fingerprint());
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn malformed_secret_file_errors_instead_of_falling_back() {
        let path = temp_secret_path("malformed");
        // Below the seam's 16-byte floor: present but malformed
        // must surface as an error, never a silent dev fallback.
        std::fs::write(&path, b"short").unwrap();
        assert!(runner_keyring(&path).is_err());
        std::fs::remove_file(&path).unwrap();
    }
}
