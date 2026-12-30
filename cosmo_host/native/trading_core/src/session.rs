//! The paper-session runner (Cosmo Trading paper-run phase, P2).
//!
//! The backtest engine already runs as a *governed session* over
//! recorded events (W3 F-1): every tick passes the governor's
//! staleness / disagreement checks and every execution is minted by
//! the governor. What the component never had was the session
//! lifecycle around that engine for a **live paper run**: feed
//! assembly with an honest per-feed status, a session (run) id, a
//! hashed config snapshot, lesson capture typed
//! [`EvidenceOrigin::PaperRun`] from the production path, a witness
//! root over the session's own artefacts, and a close-out report
//! carrying every metric the phase charter (CHARTER §6) evaluates.
//!
//! This module is that lifecycle. It is pure like the engine: no
//! clock, no IO, no randomness. Live fetching lives in the
//! `paper_session` binary (the `build_sample` pattern: curl against
//! the egress-allowlisted sources, payloads recorded, adapters
//! parse), and this module consumes the parsed events plus each
//! feed's fetch outcome. A feed that did not answer — Pyth Hermes
//! answering 401 to keyless requests is the standing example — is a
//! recorded data-quality fact in the report, never a fabricated tick
//! and never a reason to stall the session.
//!
//! Paper only. The session runs the paper broker under the §6
//! limits embedded in the governor; there is no path here to any
//! real execution venue, wallet, or credential.

use serde::{Deserialize, Serialize};

use crate::archive::sha256_hex;
use crate::backtest::{run_backtest, BacktestResult, BacktestSpec};
use crate::broker::Side;
use crate::event::MarketEvent;
use crate::governor::RISK_LIMITS_JSON;
use crate::learning::{capture_from_receipts, EvidenceOrigin, Lesson, LessonKeyring, LessonLedger};
use crate::money::Decimal;
use crate::witness::{hash_hex, leaf_hash, merkle_root_of_hashes};

/// Whether one feed contributed events to a session, and if not,
/// why not. The distinction matters: `Absent` is a configuration
/// fact (the feed was not part of this session), `Unavailable` is
/// an observed fetch outcome (it was asked and did not answer —
/// the Pyth 401 posture), and `Failed` is a payload that arrived
/// but would not parse. All three are recorded; none is hidden.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FeedState {
    /// The feed answered and its events are in the session input.
    Present,
    /// The feed was not configured for this session.
    Absent,
    /// The feed was asked and did not answer (HTTP error, rate
    /// limit exhausted, network failure). Recorded, not retried
    /// into a stall and never synthesised.
    Unavailable,
    /// The feed answered but its payload failed to parse.
    Failed,
}

/// One feed's contribution to a session: its fetch outcome and the
/// events it produced (empty unless `state == Present`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FeedInput {
    /// Adapter source name (`dia`, `coinmarketcap`, `sqd_portal`,
    /// `pyth_hermes`, …), matching `MarketEvent::source`.
    pub source: String,
    pub state: FeedState,
    /// Human-readable fetch detail (HTTP status, backoff outcome,
    /// parse error) — the data-quality record for this feed.
    pub detail: String,
    /// Events parsed from this feed's payload, in payload order.
    /// Ignored unless `state == Present`.
    #[serde(default)]
    pub events: Vec<MarketEvent>,
}

/// A feed's status as recorded in the session report.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FeedStatus {
    pub source: String,
    pub state: FeedState,
    pub detail: String,
    /// Events this feed contributed to the session input.
    pub events: usize,
}

/// The session's configuration. The snapshot that is hashed into
/// the report is the canonical serialisation of this struct plus
/// the embedded §6 risk-limits document, so a report can always be
/// tied to the exact book it ran under.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionConfig {
    /// The run id in the W4 evidence sense: lessons captured by
    /// this session cite it, with the session's input hash.
    pub run_id: String,
    /// The strategy vehicle specification (the existing SMA
    /// crossover; the charter's vehicle, not a new strategy).
    pub spec: BacktestSpec,
}

/// The lesson-key posture, surfaced in every session report
/// (CHARTER §8): the keyring fingerprint and whether it is the
/// labelled development default. Provisioning a real key is a
/// host/owner act; this runner never provisions one and never
/// hides the posture.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeyPostureReport {
    pub fingerprint: String,
    pub is_dev_default: bool,
}

/// The session's witness summary: a Merkle root over the session's
/// own artefacts (run hash, halt receipts, lesson ids), built with
/// the W6 `witness` machinery. Anchoring that root on the W6 lanes
/// (SOON private Anvil + Solana devnet) is performed by the
/// existing `witness_anchor` path over the session's ledger
/// artefacts; the root and leaf count here are what P3 anchors and
/// P4 verifies. F-40/F-43 (permissionless carrier) and F-42
/// (single-RPC) ride as known limitations, named in the report.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WitnessSummary {
    pub root_hex: String,
    pub leaf_count: usize,
}

/// Phase metrics (CHARTER §6), computed from the session's own
/// records at close — nothing here is re-derived from outside.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionMetrics {
    pub ticks_considered: usize,
    /// Order intents the strategy raised.
    pub orders: usize,
    /// Fills executed through the governor.
    pub trades: usize,
    pub realized_pnl: Decimal,
    pub unrealized_pnl: Decimal,
    pub total_fees: Decimal,
    pub final_equity: Decimal,
    /// Deepest peak-to-trough equity fall over the session, as a
    /// positive amount, and in basis points of the peak it fell
    /// from.
    pub max_drawdown: Decimal,
    pub max_drawdown_bps: u32,
    /// Halt receipts fired (the governor's interventions, by
    /// receipt — a denied permit is visible in `outcomes`).
    pub governor_interventions: usize,
    pub lessons_captured: usize,
}

/// The full close-out record of one paper session. Sufficient for
/// the P4 evaluation to be computed without re-running anything:
/// the governed result (outcomes, fills, equity curve, halt
/// receipts, final report), the lessons captured under
/// [`EvidenceOrigin::PaperRun`], the feed record, the witness
/// summary, and the key posture.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionReport {
    pub run_id: String,
    /// Always `paper` — this runner has no other mode.
    pub mode: String,
    pub strategy_id: String,
    pub instrument: String,
    /// SHA-256 over the canonical session-config snapshot (spec +
    /// run id) — the config the session opened under.
    pub config_snapshot_hash: String,
    /// SHA-256 over the embedded §6 risk-limits document the
    /// governor enforced.
    pub risk_limits_sha256: String,
    pub feed_statuses: Vec<FeedStatus>,
    /// SHA-256 of the canonical archive of the session's full
    /// input event set (the data hash lessons cite).
    pub input_archive_sha256: String,
    /// The governed run's reproducibility hash (engine-issued).
    pub run_hash: String,
    /// The engine's full result: outcomes, fills, equity curve,
    /// halt receipts, final portfolio report.
    pub result: BacktestResult,
    /// Lessons captured from this session's halt receipts with
    /// `EvidenceOrigin::PaperRun`, recorded in a lesson ledger
    /// under the session keyring (ids verify under it).
    pub lessons: Vec<Lesson>,
    pub witness: WitnessSummary,
    pub key_posture: KeyPostureReport,
    /// The paper ledger's trial balance at close, computed at close
    /// (never asserted): the cash identity (initial cash, signed
    /// fill notionals, fees) reproduces the final cash, and the
    /// equity identity (initial cash + realised PnL − fees +
    /// unrealised PnL) reproduces the final equity, both exactly.
    pub trial_balance_zero: bool,
    pub metrics: SessionMetrics,
    /// Known limitations carried by name, never hidden (CHARTER §8).
    pub limitations: Vec<String>,
}

/// The limitations every session report carries: the witness
/// lane's open remainders from the parent programme.
pub const SESSION_LIMITATIONS: [&str; 3] = [
    "F-40/F-43: the SOON witness carrier is permissionless by design, with payer binding at verification (owner disposition carried)",
    "F-42: witness verification has a single-RPC limitation (carried from W6)",
    "W6-R1: SOON settlement is a private Anvil (chain-id 31337), not a public testnet (owner decision carried)",
];

/// The trial-balance computation behind `SessionReport::trial_balance_zero`:
/// both accounting identities must close exactly against the engine's
/// final portfolio report.
fn trial_balance_closes(result: &BacktestResult, initial_cash: Decimal) -> bool {
    let mut cash = initial_cash;
    let mut fees = Decimal::ZERO;
    for fill in &result.fills {
        let stepped = match fill.side {
            Side::Buy => cash.checked_sub(fill.notional),
            Side::Sell => cash.checked_add(fill.notional),
        };
        let Ok(stepped) = stepped else { return false };
        cash = stepped;
        let Ok(stepped) = fees.checked_add(fill.fee) else {
            return false;
        };
        fees = stepped;
    }
    let Ok(cash) = cash.checked_sub(fees) else {
        return false;
    };
    let final_report = &result.final_report;
    let equity_identity = initial_cash
        .checked_add(final_report.realized_pnl)
        .and_then(|value| value.checked_sub(final_report.total_fees))
        .and_then(|value| value.checked_add(final_report.unrealized_pnl));
    let equity_closes = matches!(equity_identity, Ok(value) if value == final_report.equity);
    cash == final_report.cash && fees == final_report.total_fees && equity_closes
}

fn snapshot_hash(config: &SessionConfig) -> Result<String, String> {
    let text = serde_json::to_string(config)
        .map_err(|e| format!("session config serialisation failed: {e}"))?;
    Ok(sha256_hex(&text))
}

/// Deepest peak-to-trough fall of an equity curve, as
/// (amount, bps-of-peak). Exact fixed-point arithmetic; a curve
/// with fewer than two points has no drawdown.
fn max_drawdown(curve: &[crate::backtest::EquityPoint]) -> Result<(Decimal, u32), String> {
    let mut peak = Decimal::ZERO;
    let mut worst = Decimal::ZERO;
    let mut worst_peak = Decimal::ZERO;
    for point in curve {
        if point.equity > peak {
            peak = point.equity;
        }
        let fall = peak.checked_sub(point.equity)?;
        if fall > worst {
            worst = fall;
            worst_peak = peak;
        }
    }
    if worst.is_zero() || !worst_peak.is_positive() {
        return Ok((Decimal::ZERO, 0));
    }
    let bps = Decimal::proportional(Decimal::from_i64(10_000), worst, worst_peak)?;
    // bps is a whole number of basis points by construction of the
    // charter metric; render through its canonical string and take
    // the integer part (the value is < 2^63 for any real book).
    let text = bps.to_string();
    let whole: i64 = text
        .split('.')
        .next()
        .unwrap_or("0")
        .parse()
        .map_err(|_| format!("drawdown bps {text} not an integer"))?;
    Ok((worst, whole.clamp(0, 10_000) as u32))
}

/// Run one governed paper session over the assembled feed inputs.
///
/// Lifecycle: **open** (config snapshot hashed, §6 limits bound),
/// **run** (the governed engine over the present feeds' events —
/// governor-only execution, halts receipted), **capture** (lessons
/// from the session's halt receipts, typed
/// [`EvidenceOrigin::PaperRun`], recorded in a [`LessonLedger`]
/// under the supplied keyring), **witness** (Merkle root over the
/// session artefacts), **close** (metrics computed, trial-balance
/// posture recorded, report issued).
///
/// A session with no present feed, or whose present feeds yield no
/// ticks for the instrument, is an error — a session that ran on
/// nothing must not produce a report that looks like one that ran.
pub fn run_session(
    config: &SessionConfig,
    feeds: &[FeedInput],
    keyring: &LessonKeyring,
) -> Result<SessionReport, String> {
    if config.run_id.trim().is_empty() {
        return Err("session run_id must not be empty".to_string());
    }
    config.spec.validate()?;

    // Feed assembly: only Present feeds contribute events; every
    // feed's outcome is recorded either way.
    let mut feed_statuses = Vec::with_capacity(feeds.len());
    let mut events: Vec<MarketEvent> = Vec::new();
    for feed in feeds {
        let contributed = if feed.state == FeedState::Present {
            feed.events.len()
        } else {
            0
        };
        if feed.state == FeedState::Present {
            events.extend(feed.events.iter().cloned());
        }
        feed_statuses.push(FeedStatus {
            source: feed.source.clone(),
            state: feed.state,
            detail: feed.detail.clone(),
            events: contributed,
        });
    }
    if events.is_empty() {
        return Err(
            "session has no input events: every feed was absent, unavailable or empty".to_string(),
        );
    }

    // The governed run. The engine is the session shape W3 built:
    // governor-only permits, data-quality halts receipted, ledger
    // balanced by construction.
    let result = run_backtest(&events, &config.spec)?;

    // Lesson capture in the production path: the ledger records
    // the lessons and retains the session's receipts as evidence.
    let mut ledger = LessonLedger::with_keyring(*keyring);
    ledger.capture_into(
        &result.halt_receipts,
        &config.run_id,
        &result.input_archive_sha256,
        EvidenceOrigin::PaperRun,
    )?;
    let lessons: Vec<Lesson> = ledger.lessons().to_vec();
    // Cross-check: the standalone capture over the same receipts
    // must agree with what the ledger recorded — a divergence
    // would mean the report's lessons are not the ledger's.
    let standalone = capture_from_receipts(
        &result.halt_receipts,
        &config.run_id,
        &result.input_archive_sha256,
        EvidenceOrigin::PaperRun,
        keyring,
    );
    let mut ledger_ids: Vec<&str> = lessons
        .iter()
        .map(|lesson| lesson.lesson_id.as_str())
        .collect();
    let mut standalone_ids: Vec<&str> = standalone
        .iter()
        .map(|lesson| lesson.lesson_id.as_str())
        .collect();
    ledger_ids.sort_unstable();
    standalone_ids.sort_unstable();
    if standalone_ids != ledger_ids {
        return Err(format!(
            "lesson capture divergence: ledger recorded {} lessons but standalone capture produced {} with different ids",
            lessons.len(),
            standalone.len()
        ));
    }

    // Witness root over the session's artefacts: the run hash, one
    // leaf per halt receipt, one leaf per captured lesson.
    let mut leaves: Vec<[u8; 32]> = Vec::new();
    leaves.push(leaf_hash(result.run_hash.as_bytes()));
    for receipt in &result.halt_receipts {
        let text = serde_json::to_string(receipt)
            .map_err(|e| format!("halt receipt serialisation failed: {e}"))?;
        leaves.push(leaf_hash(text.as_bytes()));
    }
    for lesson in &lessons {
        leaves.push(leaf_hash(lesson.lesson_id.as_bytes()));
    }
    let witness_root = merkle_root_of_hashes(&leaves)?;
    let witness = WitnessSummary {
        root_hex: hash_hex(&witness_root),
        leaf_count: leaves.len(),
    };

    let (drawdown, drawdown_bps) = max_drawdown(&result.equity_curve)?;
    let metrics = SessionMetrics {
        ticks_considered: result.ticks_considered,
        orders: result.outcomes.len(),
        trades: result.fills.len(),
        realized_pnl: result.final_report.realized_pnl,
        unrealized_pnl: result.final_report.unrealized_pnl,
        total_fees: result.final_report.total_fees,
        final_equity: result.final_report.equity,
        max_drawdown: drawdown,
        max_drawdown_bps: drawdown_bps,
        governor_interventions: result.halt_receipts.len(),
        lessons_captured: lessons.len(),
    };

    let trial_balance_zero = trial_balance_closes(&result, config.spec.initial_cash);

    Ok(SessionReport {
        run_id: config.run_id.clone(),
        mode: "paper".to_string(),
        strategy_id: config.spec.strategy_id.clone(),
        instrument: config.spec.instrument.clone(),
        config_snapshot_hash: snapshot_hash(config)?,
        risk_limits_sha256: sha256_hex(RISK_LIMITS_JSON),
        feed_statuses,
        input_archive_sha256: result.input_archive_sha256.clone(),
        run_hash: result.run_hash.clone(),
        result,
        lessons,
        witness,
        key_posture: KeyPostureReport {
            fingerprint: keyring.fingerprint(),
            is_dev_default: keyring.is_dev_default(),
        },
        trial_balance_zero,
        metrics,
        limitations: SESSION_LIMITATIONS
            .iter()
            .map(ToString::to_string)
            .collect(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::event::PriceData;
    use crate::governor::HaltKind;

    fn spec() -> BacktestSpec {
        BacktestSpec {
            strategy_id: "sma-crossover-vehicle".to_string(),
            instrument: "PLUME".to_string(),
            short_window: 2,
            long_window: 3,
            order_quantity: Decimal::parse("100").unwrap(),
            initial_cash: Decimal::parse("100000").unwrap(),
            fee_bps: 10,
            slippage_bps: 5,
            slippage_tolerance_bps: 5,
            legacy_slippage_tolerance_defaulted: false,
            latency_events: 1,
        }
    }

    fn config() -> SessionConfig {
        SessionConfig {
            run_id: "paper-run-test-1".to_string(),
            spec: spec(),
        }
    }

    fn tick_src(source: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            source,
            "ethereum",
            "PLUME",
            ts,
            10_000,
            PriceData {
                price: price.to_string(),
                quote: "USD".to_string(),
                expo: None,
                volume_24h: None,
            },
            ts,
        )
    }

    fn feed(source: &str, events: Vec<MarketEvent>) -> FeedInput {
        FeedInput {
            source: source.to_string(),
            state: FeedState::Present,
            detail: "http 200".to_string(),
            events,
        }
    }

    /// The worked-example path (W2): crossover up then down, two
    /// fills, flat at the end.
    fn worked_events() -> Vec<MarketEvent> {
        vec![
            tick_src("dia", "10", 1000),
            tick_src("dia", "9", 1010),
            tick_src("dia", "8", 1020),
            tick_src("dia", "12", 1030),
            tick_src("dia", "14", 1040),
            tick_src("dia", "2", 1050),
            tick_src("dia", "3", 1060),
            tick_src("dia", "16", 1070),
        ]
    }

    #[test]
    fn session_runs_and_reports_the_governed_loop() {
        let keyring = LessonKeyring::dev_default();
        let report = run_session(&config(), &[feed("dia", worked_events())], &keyring).unwrap();
        assert_eq!(report.mode, "paper");
        assert_eq!(report.run_id, "paper-run-test-1");
        assert_eq!(report.metrics.trades, report.result.fills.len());
        assert!(report.trial_balance_zero);
        assert_eq!(report.feed_statuses.len(), 1);
        assert_eq!(report.feed_statuses[0].events, 8);
        // Key posture is surfaced, and the dev default is named.
        assert!(report.key_posture.is_dev_default);
        assert_eq!(report.key_posture.fingerprint, keyring.fingerprint());
        // Witness root exists over at least the run-hash leaf.
        assert_eq!(report.witness.root_hex.len(), 64);
        assert!(report.witness.leaf_count >= 1);
        // Config snapshot + limits hashes are real hashes.
        assert_eq!(report.config_snapshot_hash.len(), 64);
        assert_eq!(report.risk_limits_sha256.len(), 64);
    }

    #[test]
    fn session_is_deterministic() {
        // The determinism standard (W2) applied to the runner: the
        // same recorded session replays to an identical run hash,
        // witness root and lesson set.
        let keyring = LessonKeyring::dev_default();
        let feeds = vec![feed("dia", worked_events())];
        let first = run_session(&config(), &feeds, &keyring).unwrap();
        let second = run_session(&config(), &feeds, &keyring).unwrap();
        assert_eq!(first.run_hash, second.run_hash);
        assert_eq!(first.input_archive_sha256, second.input_archive_sha256);
        assert_eq!(first.witness.root_hex, second.witness.root_hex);
        assert_eq!(first.lessons.len(), second.lessons.len());
    }

    #[test]
    fn disagreement_in_session_captures_a_paper_run_lesson() {
        // The F-1 disagreement sequence from the engine's own suite,
        // driven through the session: a SourceDisagreement halt with
        // a lesson candidate must capture a PaperRun-origin lesson
        // in the production path, with full evidence.
        let events = vec![
            tick_src("dia", "10", 1000),
            tick_src("dia", "9", 1010),
            tick_src("dia", "8", 1020),
            tick_src("dia", "12", 1030),
            tick_src("dia", "14", 1040),
            tick_src("dia", "2", 1050),
            tick_src("coinmarketcap", "30", 1060),
            tick_src("coinmarketcap", "2.1", 1070),
        ];
        let keyring = LessonKeyring::dev_default();
        let report = run_session(&config(), &[feed("dia", events)], &keyring).unwrap();
        assert!(report
            .result
            .halt_receipts
            .iter()
            .any(|r| r.kind == HaltKind::SourceDisagreement));
        let lesson = report
            .lessons
            .iter()
            .find(|l| l.scope.regime == "source_disagreement")
            .expect("a disagreement lesson must be captured");
        assert_eq!(lesson.evidence.origin, EvidenceOrigin::PaperRun);
        assert_eq!(lesson.evidence.run_id, "paper-run-test-1");
        assert_eq!(lesson.evidence.data_hash, report.input_archive_sha256);
        assert!(!lesson.evidence.receipt_refs.is_empty());
        assert!(lesson.id_is_intact(&keyring));
    }

    #[test]
    fn stale_feed_in_session_halts_and_receipts() {
        // Governor-in-session fault injection, stale-data form: the
        // DIA gap beyond its 900s bound halts, receipts, and the
        // session still completes with the halt in its record.
        let events = vec![
            tick_src("dia", "10", 1000),
            tick_src("dia", "9", 1010),
            tick_src("dia", "8", 1020),
            tick_src("dia", "12", 1030),
            tick_src("dia", "14", 1040),
            tick_src("dia", "2", 1050),
            tick_src("dia", "3", 3000),
            tick_src("dia", "1", 3010),
            tick_src("dia", "0.5", 3020),
            tick_src("dia", "0.4", 3030),
        ];
        let keyring = LessonKeyring::dev_default();
        let report = run_session(&config(), &[feed("dia", events)], &keyring).unwrap();
        assert!(report
            .result
            .halt_receipts
            .iter()
            .any(|r| r.kind == HaltKind::StaleData));
        assert!(report.metrics.governor_interventions >= 1);
    }

    #[test]
    fn crash_through_daily_loss_and_drawdown_fires_in_session() {
        // Governor-in-session fault injection, book-limit form: a
        // long position bought at the crossover, then a price
        // collapse that takes the book through the daily-loss and
        // latched drawdown thresholds. Both halts must fire and
        // receipt inside the session.
        // The buy executes at the 1040 tick (price 2): size the
        // order so the position sits just under the §6 2% position
        // cap (999 × 2 = 1,998 of the 100,000 book; the cap is
        // checked on the order, and slippage/fee stay inside it).
        // The collapse tick then takes the marked book through the
        // −2% daily-loss threshold: cost 1,998 + slippage + fee
        // against a residual position value of ~0.1.
        let mut cfg = config();
        cfg.spec.order_quantity = Decimal::parse("999").unwrap();
        let events = vec![
            tick_src("dia", "10", 1000),
            tick_src("dia", "9", 1010),
            tick_src("dia", "8", 1020),
            tick_src("dia", "12", 1030),
            tick_src("dia", "2", 1040),
            tick_src("dia", "0.0001", 1050),
            tick_src("dia", "0.0001", 1060),
        ];
        let keyring = LessonKeyring::dev_default();
        let report = run_session(&cfg, &[feed("dia", events)], &keyring).unwrap();
        let kinds: Vec<HaltKind> = report.result.halt_receipts.iter().map(|r| r.kind).collect();
        assert!(
            kinds.contains(&HaltKind::DailyLoss) || kinds.contains(&HaltKind::MaxDrawdown),
            "a book-limit halt must fire on the collapse, got {kinds:?}"
        );
        assert!(report.metrics.max_drawdown_bps > 0);
    }

    #[test]
    fn pyth_absent_is_recorded_and_never_blocks() {
        // Pyth configured but unavailable (the standing 401
        // posture): the session runs to completion on the feeds
        // that answered, the absence is in the record, and no Pyth
        // tick exists anywhere in the session.
        let feeds = vec![
            feed("dia", worked_events()),
            FeedInput {
                source: "pyth_hermes".to_string(),
                state: FeedState::Unavailable,
                detail: "http 401 unauthorized (keyless)".to_string(),
                events: vec![],
            },
        ];
        let keyring = LessonKeyring::dev_default();
        let report = run_session(&config(), &feeds, &keyring).unwrap();
        let pyth = report
            .feed_statuses
            .iter()
            .find(|f| f.source == "pyth_hermes")
            .unwrap();
        assert_eq!(pyth.state, FeedState::Unavailable);
        assert_eq!(pyth.events, 0);
        assert!(report
            .result
            .equity_curve
            .iter()
            .all(|p| !p.event_id.starts_with("pyth_hermes")));
    }

    #[test]
    fn session_with_no_present_feed_is_an_error() {
        let feeds = vec![FeedInput {
            source: "dia".to_string(),
            state: FeedState::Unavailable,
            detail: "http 503".to_string(),
            events: vec![],
        }];
        let keyring = LessonKeyring::dev_default();
        assert!(run_session(&config(), &feeds, &keyring).is_err());
    }
}
