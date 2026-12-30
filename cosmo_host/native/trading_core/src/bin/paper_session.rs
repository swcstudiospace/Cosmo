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
//!     reference cross-check (website data-api route since the C1
//!     probe; the fetch is still retried with backoff on 429); SQD
//!     is fetched as the warm-up /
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

/// Explicit opt-in that arms the override above. The override is
/// honoured ONLY when this variable is set to `1`: environment
/// alone (a stray or poisoned `COSMO_TRADING_LESSON_KEY_FILE` in a
/// wrapper or cron unit) can never redirect or downgrade
/// production provisioning (review F-2 / AI-security finding,
/// PR #421).
const LESSON_KEY_OVERRIDE_OPT_IN_ENV: &str = "COSMO_TRADING_ALLOW_KEY_FILE_OVERRIDE";

/// The lesson-key secret path this run provisions from: the
/// prepared owner path, unless an opted-in test/shadow override
/// names another file. Pure over its inputs so the branch is
/// unit-tested (review F-3, PR #421).
fn lesson_key_secret_path_from(
    override_value: Option<std::ffi::OsString>,
    opted_in: bool,
) -> PathBuf {
    if opted_in {
        if let Some(value) = override_value {
            if !value.is_empty() {
                let path = PathBuf::from(value);
                // The override exists ONLY for throwaway test/shadow
                // material: some component of the (already
                // canonicalised, see `lesson_key_secret_path`) path
                // must carry a whole `test` / `tests` / `shadow` /
                // `throwaway` token (split on `-`/`_`/`.`). A
                // substring match would pass components like
                // `latest`, and an uncanonicalised path would pass
                // via `..` segments (review F-6/F-8, PR #421). An
                // override pointing anywhere else — including at the
                // prepared owner path — is ignored, so a poisoned
                // environment cannot redirect production
                // provisioning to an arbitrary file.
                let is_test_path = path.components().any(|c| {
                    c.as_os_str()
                        .to_string_lossy()
                        .to_lowercase()
                        .split(['-', '_', '.'])
                        .any(|tok| matches!(tok, "test" | "tests" | "shadow" | "throwaway"))
                });
                if is_test_path {
                    return path;
                }
            }
        }
    }
    PathBuf::from(LESSON_KEY_SECRET_PATH)
}

fn lesson_key_secret_path() -> Result<PathBuf, String> {
    let opted_in = env::var(LESSON_KEY_OVERRIDE_OPT_IN_ENV)
        .map(|v| v == "1")
        .unwrap_or(false);
    let raw_override = env::var_os(LESSON_KEY_SECRET_PATH_ENV);
    // Canonicalise the override before judging it: `..` segments
    // and symlinks are resolved, so the test-path check runs on the
    // path that would actually be opened (review F-8). A dangling
    // override (target does not exist) fails canonicalisation and
    // is dropped entirely — it can never downgrade a run whose
    // prepared secret is present (review F-9).
    let canonical_override = raw_override.as_ref().and_then(|value| {
        if value.is_empty() {
            None
        } else {
            std::fs::canonicalize(PathBuf::from(value))
                .ok()
                .map(|p| p.into_os_string())
        }
    });
    let chosen = lesson_key_secret_path_from(canonical_override.clone(), opted_in);
    // An ARMED override that does not govern is a hard error, never
    // a silent fallthrough: a shadow/test run must never execute
    // under the owner key (or the dev default) while its operator
    // believes the test key is in force (review F-14, PR #421).
    // An UNARMED override variable is simply ignored — production
    // is governed by the prepared path alone.
    if opted_in {
        if let Some(value) = raw_override.as_ref() {
            if !value.is_empty() && chosen.as_path() == Path::new(LESSON_KEY_SECRET_PATH) {
                return Err(format!(
                    "lesson key override is armed ({LESSON_KEY_OVERRIDE_OPT_IN_ENV}=1) but the \
                     override target is dangling or not a test/shadow path; refusing to fall \
                     through to the prepared path"
                ));
            }
        }
    }
    Ok(chosen)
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
    // Presence is decided by `symlink_metadata`, NOT `Path::exists`:
    // `exists` collapses every metadata error (permission denied on
    // a parent directory, a symlink loop) into `false`, which would
    // silently downgrade a present-but-broken secret to the
    // well-known dev default (review F-1, PR #421). Only a genuine
    // NotFound falls back; any other metadata error propagates.
    match std::fs::symlink_metadata(secret_path) {
        Ok(metadata) => {
            // A symlink at the secret path is refused outright:
            // provisioning must read the owner's installed file,
            // never follow a planted link to attacker-chosen
            // content (review F-7, PR #421).
            if metadata.file_type().is_symlink() {
                return Err(format!(
                    "lesson key provisioning: secret file {} is a symlink; refusing to follow it",
                    secret_path.display()
                ));
            }
            // Only a regular file may provision: a directory errors
            // opaquely downstream and a FIFO would block the runner
            // on read (review F-16, PR #421).
            if !metadata.is_file() {
                return Err(format!(
                    "lesson key provisioning: secret path {} is not a regular file",
                    secret_path.display()
                ));
            }
            // The prepared owner path carries the D1 prep's install
            // contract (mode 0600, owner-only): a group/world-
            // readable production secret is refused, not used
            // (review F-17, PR #421). Test/shadow override files
            // are throwaway material and are not held to it.
            #[cfg(unix)]
            if secret_path == Path::new(LESSON_KEY_SECRET_PATH) {
                use std::os::unix::fs::PermissionsExt;
                let mode = metadata.permissions().mode();
                if mode & 0o077 != 0 {
                    return Err(format!(
                        "lesson key provisioning: secret file {} has mode {:o}; the prepared \
                         owner secret must be owner-only (0600)",
                        secret_path.display(),
                        mode & 0o777
                    ));
                }
            }
            let provisioned = provision_keyring(&KeySource::SecretFile(secret_path.to_path_buf()))?;
            Ok(RunnerKeyring::Provisioned(provisioned))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            Ok(RunnerKeyring::DevDefault(LessonKeyring::dev_default()))
        }
        Err(e) => Err(format!(
            "lesson key provisioning: cannot stat secret file {}: {e}",
            secret_path.display()
        )),
    }
}

const DIA_URL: &str = "https://api.diadata.org/v1/quotation/PLUME";
// CoinMarketCap via the website data-api detail route: the C1 probe
// (2026-12-29) measured the keyless pro-api quotes route at 1 success
// in 11 attempts from this host (429, error 1022), while this route
// answered 9/9 HTTP 200. See probes/cmc-probe.md in the
// cosmo-trading-revival-2026-12-29 programme folder.
const CMC_URL: &str = "https://api.coinmarketcap.com/data-api/v3/cryptocurrency/detail?id=35364";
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
    (
        last,
        format!("http {} after {attempts} attempts", last.unwrap_or(0)),
    )
}

fn fetch(dir: &Path) -> Result<Vec<FetchOutcome>, String> {
    std::fs::create_dir_all(dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    let mut outcomes = Vec::new();

    let (http, detail) = fetch_with_backoff(DIA_URL, &dir.join("dia_plume.json"), 1);
    outcomes.push(FetchOutcome {
        source: "dia",
        file: "dia_plume.json",
        http,
        detail,
        fetched_at: now_unix_seconds(),
    });

    let (http, detail) = fetch_with_backoff(CMC_URL, &dir.join("cmc_plume.json"), 4);
    outcomes.push(FetchOutcome {
        source: "coinmarketcap",
        file: "cmc_plume.json",
        http,
        detail,
        fetched_at: now_unix_seconds(),
    });

    // SQD warm-up: the archive head is the liveness + replay
    // verification sample for this phase (full archive replay
    // rides the existing archive path).
    let (http, detail) = fetch_with_backoff(SQD_HEAD_URL, &dir.join("sqd_head.json"), 2);
    outcomes.push(FetchOutcome {
        source: "sqd_portal",
        file: "sqd_head.json",
        http,
        detail,
        fetched_at: now_unix_seconds(),
    });

    // Pyth: attempted, and its standing keyless 401 is recorded as
    // the feed's absence in the report that follows.
    let (http, detail) = fetch_with_backoff(PYTH_URL, &dir.join("pyth_latest.json"), 1);
    outcomes.push(FetchOutcome {
        source: "pyth_hermes",
        file: "pyth_latest.json",
        http,
        detail,
        fetched_at: now_unix_seconds(),
    });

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
                        fetched_at: row.get("fetched_at").and_then(|t| t.as_i64()).unwrap_or(0),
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
        feed_input(
            dir,
            outcome_for("dia"),
            "dia",
            "dia_plume.json",
            &DiaAdapter,
            stamp_for("dia"),
        ),
        feed_input(
            dir,
            outcome_for("coinmarketcap"),
            "coinmarketcap",
            "cmc_plume.json",
            &CmcAdapter,
            stamp_for("coinmarketcap"),
        ),
        feed_input(
            dir,
            outcome_for("pyth_hermes"),
            "pyth_hermes",
            "pyth_latest.json",
            &PythHermesAdapter,
            stamp_for("pyth_hermes"),
        ),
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
    let config = SessionConfig {
        run_id: run_id.to_string(),
        spec,
    };
    // Consume the W5 keyring seam: provision from the prepared
    // secret file when the owner's act has installed it, else the
    // labelled dev default — either way the posture is surfaced
    // in the report, never hidden (see `runner_keyring`).
    let secret_path = lesson_key_secret_path()?;
    let runner_keyring = runner_keyring(&secret_path)?;
    // An override that governed at resolution time but vanished
    // before the stat must not downgrade the run to the dev
    // default behind the operator's back (review F-20, PR #421):
    // a dev-default outcome is only legitimate for the prepared
    // path itself.
    if matches!(runner_keyring, RunnerKeyring::DevDefault(_))
        && secret_path != Path::new(LESSON_KEY_SECRET_PATH)
    {
        return Err(format!(
            "lesson key override target {} vanished before provisioning; refusing to fall back \
             to the dev default under an armed override",
            secret_path.display()
        ));
    }
    // The posture decision is never silent: it is announced on
    // stderr (the operator log) as well as stamped into the report,
    // so a downgrade to the dev default can never pass unnoticed
    // in a scheduled run (AI-security finding, PR #421). The path
    // that governed is named, so a run provisioned from a
    // test/shadow override is unmistakable in the log and can
    // never masquerade as the owner's prepared secret (review
    // F-11, PR #421).
    {
        let keyring = runner_keyring.keyring();
        let source = if keyring.is_dev_default() {
            "dev_default"
        } else {
            "secret_file"
        };
        eprintln!(
            "lesson keyring: source={source} fingerprint={} is_dev_default={} secret_path={}",
            keyring.fingerprint(),
            keyring.is_dev_default(),
            secret_path.display()
        );
    }
    let report = run_session(&config, &feeds, runner_keyring.keyring())?;
    let text = serde_json::to_string_pretty(&report)
        .map_err(|e| format!("report serialisation failed: {e}"))?;
    if let Some(path) = out_file {
        std::fs::write(path, &text).map_err(|e| format!("cannot write {}: {e}", path.display()))?;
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
        path.push(format!(
            "paper_session-d1b-test-{}-{tag}",
            std::process::id()
        ));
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
    fn override_requires_explicit_opt_in() {
        use std::ffi::OsString;
        let test_path = OsString::from("/some/test/lesson-key.test-secret");
        // Not opted in: the override is ignored, prepared path governs.
        assert_eq!(
            lesson_key_secret_path_from(Some(test_path.clone()), false),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
        // Opted in with a value: the override governs.
        assert_eq!(
            lesson_key_secret_path_from(Some(test_path), true),
            PathBuf::from("/some/test/lesson-key.test-secret")
        );
        // Opted in but no value / empty value: prepared path governs.
        assert_eq!(
            lesson_key_secret_path_from(None, true),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
        assert_eq!(
            lesson_key_secret_path_from(Some(OsString::new()), true),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
    }

    #[test]
    fn override_test_token_must_be_a_whole_token() {
        use std::ffi::OsString;
        // `latest` merely CONTAINS `test` as a substring: ignored.
        assert_eq!(
            lesson_key_secret_path_from(Some(OsString::from("/data/latest/key.secret")), true),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
        // A whole `test` token (here a `-`-separated component
        // token) is honoured.
        assert_eq!(
            lesson_key_secret_path_from(
                Some(OsString::from("/data/x-test-throwaway/key.secret")),
                true
            ),
            PathBuf::from("/data/x-test-throwaway/key.secret")
        );
    }

    #[test]
    fn override_to_non_test_path_is_ignored_even_when_opted_in() {
        use std::ffi::OsString;
        // A production-looking target is not a test path: ignored.
        assert_eq!(
            lesson_key_secret_path_from(
                Some(OsString::from("/data/administrator/prod/key.secret")),
                true
            ),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
        // Even the prepared owner path itself cannot be reached
        // through the override.
        assert_eq!(
            lesson_key_secret_path_from(Some(OsString::from(LESSON_KEY_SECRET_PATH)), true),
            PathBuf::from(LESSON_KEY_SECRET_PATH)
        );
    }

    #[cfg(unix)]
    #[test]
    fn symlink_at_secret_path_is_refused() {
        let target = temp_secret_path("symlink-target");
        std::fs::write(&target, b"d1b-test-secret-material-not-a-real-key").unwrap();
        let link = temp_secret_path("symlink-link");
        let _ = std::fs::remove_file(&link);
        std::os::unix::fs::symlink(&target, &link).unwrap();
        let result = runner_keyring(&link);
        assert!(
            result.is_err(),
            "a symlink secret path must be refused, not followed"
        );
        std::fs::remove_file(&link).unwrap();
        std::fs::remove_file(&target).unwrap();
    }

    #[test]
    fn directory_at_secret_path_is_refused() {
        let path = temp_secret_path("a-directory");
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).unwrap();
        assert!(runner_keyring(&path).is_err());
        std::fs::remove_dir_all(&path).unwrap();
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
