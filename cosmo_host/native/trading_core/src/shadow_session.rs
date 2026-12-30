//! The shadow series-consumption contract (Trading Revival A3).
//!
//! The live paper runner (`session`) consumes one assembled snapshot
//! per session: P3 session 1 considered exactly one DIA tick, so no
//! strategy could ever be evaluated *across* a series. This module is
//! the consumption contract that fixes that — in shadow only:
//!
//! - **Input:** an archived series directory as delivered by A1 (DIA)
//!   or A2 (SQD): `archive.jsonl` + `manifest.json`, plus `series.json`
//!   for SQD (the continuity/provenance entry point). The archive is
//!   verified against its manifest before anything runs; the series
//!   identity (kind, archive sha256, event count, `verified` state,
//!   and — for SQD — the named continuity gaps) is carried into every
//!   evaluation record, exactly as session reports carry key posture.
//! - **Stepping:** the evaluation point steps across the window one
//!   `event_ts` step at a time (DIA's quotation cadence, ~2 min — not
//!   per-poll; SQD orders by block/event_ts, never ingest time, whose
//!   chain timestamps lag wall-clock). At each step the strategy is
//!   evaluated over the expanding prefix window ending at that step
//!   through the ordinary governed session path
//!   ([`crate::session::run_session`] → the backtest engine →
//!   `Governor::execute`, the only minter of the broker's
//!   `ExecutionPermit`). An evaluation that raises an intent is
//!   therefore governor-permitted or governor-rejected, never
//!   ungoverned; the permit reference for a fill is
//!   `permit:<order_id>@<execution_event_id>` (the permit itself is an
//!   opaque capability — the binding it carries is exactly this pair,
//!   plus the fill's ledger transaction id).
//! - **Ledger:** every evaluation is written to the shadow report's
//!   evaluation trace, and the final (full-window) evaluation's fills
//!   are posted to a [`crate::ledger::Ledger`] under their own
//!   ledger transaction ids, so the shadow run closes with a computed
//!   trial balance of exactly zero (and the session layer's own
//!   trial-balance identity agrees, per evaluation).
//! - **Separation:** shadow is a distinct mode (`mode: "shadow"`),
//!   reached only through the `shadow_session` binary. Nothing here
//!   is called by `session` or the `paper_session` binary, no shadow
//!   output is written anywhere by this module (the binary writes
//!   only under a caller-named output directory, and refuses the P3
//!   artefact tree for both input and output), and a shadow book is a
//!   fresh paper book per evaluation — it never touches the live P3
//!   book, any broker path, or real funds. Paper only, simulated
//!   funds only; evaluation outcomes are contract evidence, not
//!   strategy performance claims.

use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::archive::{read_archive, verify_archive, Manifest};
use crate::backtest::BacktestSpec;
use crate::broker::Side;
use crate::event::{EventKind, MarketEvent};
use crate::learning::LessonKeyring;
use crate::ledger::{Account, Ledger, Posting};
use crate::money::Decimal;
use crate::session::{run_session, FeedInput, FeedState, SessionConfig};
use crate::sqd_series::GapRange;

/// The P3 artefact tree (live paper-run window 2026-12-29 →
/// 2027-01-12). Shadow input and output are refused inside it: the
/// live window's artefacts are not a shadow playground.
pub const P3_ARTEFACT_TREE: &str = "/data/administrator/paper-run-2026-12-29";

/// Which archived series shape a shadow run consumes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SeriesKind {
    /// A1 DIA archive directory (`archive.jsonl` + `manifest.json`).
    DiaArchive,
    /// A2 SQD series directory (the above plus `series.json`).
    SqdSeries,
}

/// The identity of the consumed series, stated in every shadow
/// report (and citable per evaluation): what was read, whether its
/// manifest verifies, and what its verified state is.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SeriesIdentity {
    pub kind: SeriesKind,
    /// The series directory as given by the caller.
    pub location: String,
    pub archive_sha256: String,
    pub event_count: usize,
    /// The manifest's completeness verdict, carried verbatim — a
    /// shadow run over an unverified archive says so.
    pub verified: bool,
    pub first_event_ts: Option<i64>,
    pub last_event_ts: Option<i64>,
    /// SQD continuity gaps, named as ranges (empty for DIA archives,
    /// whose completeness lives in the manifest attestation; empty
    /// here never means "assumed gap-free" for SQD — it is the
    /// series' own recorded `continuity.gaps`).
    pub gaps: Vec<GapRange>,
    /// Price ticks for the configured instrument in this series.
    pub price_ticks: usize,
}

/// One evaluation point over the series window.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EvaluationRecord {
    /// 0-based step across the window.
    pub step: usize,
    /// The step's event timestamp (DIA quotation time / SQD block
    /// time) — evaluations key to this, never to ingest time.
    pub event_ts: i64,
    pub event_id: String,
    pub price: Decimal,
    /// Ticks in the expanding prefix window this evaluation ran over.
    pub ticks_in_window: usize,
    /// What the evaluation decided at this step, in one word:
    /// `hold` (no crossover), `signal` (an intent was raised at this
    /// step), `filled` (an intent executed at this step),
    /// `rejected` (the governor refused an intent at this step), or
    /// `expired` (an intent's execution tick never arrived).
    pub outcome: String,
    /// Governor permit references for fills priced from this step's
    /// tick: `permit:<order_id>@<execution_event_id>`.
    pub permit_refs: Vec<String>,
    /// Ledger transaction ids of fills priced from this step's tick.
    pub ledger_transaction_ids: Vec<String>,
    /// Governor rejection codes for intents refused at this step.
    pub rejection_codes: Vec<String>,
    /// Halt receipts in this evaluation's governed run.
    pub halt_receipts: usize,
    /// The governed run's reproducibility hash for this prefix.
    pub run_hash: String,
    /// The session-layer trial-balance identity for this prefix.
    pub trial_balance_zero: bool,
    /// Marked equity at the close of this evaluation's prefix run.
    pub equity: Decimal,
}

/// The shadow run's close-out record.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ShadowReport {
    pub run_id: String,
    /// Always `shadow` — the live session's `paper` mode is a
    /// different surface and never carries this value.
    pub mode: String,
    pub strategy_id: String,
    pub instrument: String,
    pub series: SeriesIdentity,
    pub evaluations: Vec<EvaluationRecord>,
    /// Fills over the full window (the final evaluation's run).
    pub total_fills: usize,
    /// The shadow ledger over the full window's fills.
    pub ledger_entries: usize,
    /// Computed trial balance of the shadow ledger — zero when the
    /// postings balance, which `Ledger` enforces per transaction.
    pub ledger_trial_balance: Decimal,
    pub final_trial_balance_zero: bool,
    pub final_run_hash: String,
    pub limitations: Vec<String>,
}

/// Hard bound on stepped price ticks per shadow run (F-13).
pub const MAX_SHADOW_TICKS: usize = 10_000;

pub const SHADOW_LIMITATIONS: [&str; 2] = [
    "shadow only: evaluations run on fresh paper books per prefix through the governed session path; no shadow output reaches the live P3 book, its binary, its crons or its artefact tree",
    "evaluation outcomes are contract evidence (the consumption path works end to end), not strategy performance: no return, PnL or APY claim is made from a shadow run",
];

/// Lexically normalise a path (resolving `.`/`..` against the
/// process working directory for relative paths) without touching
/// the filesystem — ported from the A1 driver's guard (PR #424
/// F-3/F-6/F-12), so the shadow guard behaves identically.
fn normalise(path: &Path) -> std::path::PathBuf {
    use std::path::Component;
    let mut out = if path.is_absolute() {
        std::path::PathBuf::new()
    } else {
        std::env::current_dir().unwrap_or_default()
    };
    for component in path.components() {
        match component {
            Component::RootDir => out.push("/"),
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(part) => out.push(part),
            Component::Prefix(_) => {}
        }
    }
    out
}

/// Resolve symlinks in the existing part of a path: canonicalise
/// the nearest existing ancestor and re-append the not-yet-existing
/// remainder lexically; dangling symlinks are followed explicitly;
/// depth-bounded at the kernel's 40-hop limit (PR #424 F-12).
fn resolve_existing(path: &Path) -> std::path::PathBuf {
    resolve_existing_bounded(path, 0)
}

fn resolve_existing_bounded(path: &Path, depth: u32) -> std::path::PathBuf {
    if depth > 40 {
        return path.to_path_buf();
    }
    let mut rest: Vec<std::ffi::OsString> = Vec::new();
    let mut cur = path.to_path_buf();
    loop {
        if let Ok(meta) = std::fs::symlink_metadata(&cur) {
            if meta.file_type().is_symlink() {
                if let Ok(target) = std::fs::read_link(&cur) {
                    let joined = if target.is_absolute() {
                        target
                    } else {
                        cur.parent().map(|p| p.join(&target)).unwrap_or(target)
                    };
                    let mut resolved = resolve_existing_bounded(&normalise(&joined), depth + 1);
                    for part in rest.iter().rev() {
                        resolved.push(part);
                    }
                    return resolved;
                }
            }
        }
        match cur.canonicalize() {
            Ok(mut canon) => {
                for part in rest.iter().rev() {
                    canon.push(part);
                }
                return canon;
            }
            Err(_) => match cur.file_name() {
                Some(name) => {
                    rest.push(name.to_os_string());
                    match cur.parent() {
                        Some(parent) if !parent.as_os_str().is_empty() => {
                            cur = parent.to_path_buf();
                        }
                        _ => return path.to_path_buf(),
                    }
                }
                None => return path.to_path_buf(),
            },
        }
    }
}

/// The fully resolved form of a path for guard comparisons.
pub fn resolved(path: &Path) -> std::path::PathBuf {
    resolve_existing(&normalise(path))
}

/// Refuse a path inside the P3 artefact tree. The check runs on
/// the normalised, symlink-resolved path, so relative paths, `..`
/// routes and symlinked routes into the tree are refused exactly
/// like the literal prefix (PR #426 F-1/F-4, following PR #424).
pub fn refuse_p3_path(path: &Path, what: &str) -> Result<(), String> {
    let resolved_path = resolved(path);
    let p3 = resolved(Path::new(P3_ARTEFACT_TREE));
    if resolved_path.starts_with(&p3) {
        return Err(format!(
            "refusing {what} {}: inside the P3 artefact tree ({P3_ARTEFACT_TREE}); shadow work stays out of the live window's artefacts",
            path.display()
        ));
    }
    Ok(())
}

/// The SQD `series.json` shapes this contract reads: continuity only.
/// Unknown fields are ignored — provenance stays in the series' own
/// receipt; the contract names gaps, it does not re-derive them.
#[derive(Debug, Deserialize)]
struct SqdSeriesReceipt {
    continuity: SqdContinuity,
}

#[derive(Debug, Deserialize)]
struct SqdContinuity {
    #[serde(default)]
    gaps: Vec<GapRange>,
}

/// Load and verify an archived series. Returns the identity plus the
/// events in canonical archive order.
pub fn load_series(
    dir: &Path,
    kind: SeriesKind,
    instrument: &str,
) -> Result<(SeriesIdentity, Vec<MarketEvent>), String> {
    refuse_p3_path(dir, "series dir")?;
    let archive_bytes = std::fs::read_to_string(dir.join("archive.jsonl"))
        .map_err(|e| format!("cannot read {}/archive.jsonl: {e}", dir.display()))?;
    let manifest_text = std::fs::read_to_string(dir.join("manifest.json"))
        .map_err(|e| format!("cannot read {}/manifest.json: {e}", dir.display()))?;
    let manifest: Manifest = serde_json::from_str(&manifest_text)
        .map_err(|e| format!("manifest.json does not parse: {e}"))?;
    verify_archive(&archive_bytes, &manifest)?;
    let events = read_archive(&archive_bytes)?;
    let gaps = match kind {
        SeriesKind::DiaArchive => Vec::new(),
        SeriesKind::SqdSeries => {
            let text = std::fs::read_to_string(dir.join("series.json")).map_err(|e| {
                format!(
                    "cannot read {}/series.json (the SQD series entry point): {e}",
                    dir.display()
                )
            })?;
            let receipt: SqdSeriesReceipt = serde_json::from_str(&text)
                .map_err(|e| format!("series.json does not parse: {e}"))?;
            receipt.continuity.gaps
        }
    };
    let price_ticks = events
        .iter()
        .filter(|e| e.kind == EventKind::PriceTick && e.instrument == instrument)
        .count();
    let identity = SeriesIdentity {
        kind,
        location: dir.to_string_lossy().to_string(),
        archive_sha256: manifest.sha256.clone(),
        event_count: manifest.event_count,
        verified: manifest.verified,
        first_event_ts: manifest.first_event_ts,
        last_event_ts: manifest.last_event_ts,
        gaps,
        price_ticks,
    };
    Ok((identity, events))
}

/// The permit reference for one fill: the permit the governor minted
/// is bound to exactly this order + execution tick (F-1), and the
/// fill's ledger transaction id rides alongside in the record.
pub fn permit_ref(order_id: &str, execution_event_id: &str) -> String {
    format!("permit:{order_id}@{execution_event_id}")
}

/// Post one fill to the shadow ledger, mirroring the broker's own
/// posting shape (cash / inventory at cost / fee expense / realised
/// PnL as the balancing equity account), under the fill's own ledger
/// transaction id. The ledger refuses any unbalanced transaction.
fn neg(value: Decimal) -> Result<Decimal, String> {
    Decimal::ZERO.checked_sub(value)
}

fn post_fill(ledger: &mut Ledger, fill: &crate::broker::Fill) -> Result<(), String> {
    let instrument = Some(fill.instrument.clone());
    let reference = permit_ref(&fill.order_id, &fill.execution_event_id);
    let postings = match fill.side {
        Side::Buy => vec![
            Posting {
                account: Account::Cash,
                amount: neg(fill.notional.checked_add(fill.fee)?)?,
                instrument: instrument.clone(),
            },
            Posting {
                account: Account::Inventory,
                amount: fill.notional,
                instrument: instrument.clone(),
            },
            Posting {
                account: Account::FeeExpense,
                amount: fill.fee,
                instrument,
            },
        ],
        Side::Sell => {
            // Cost basis removed by the fill: notional − realised PnL.
            let cost_removed = fill.notional.checked_sub(fill.realized_pnl)?;
            vec![
                Posting {
                    account: Account::Cash,
                    amount: fill.notional.checked_sub(fill.fee)?,
                    instrument: instrument.clone(),
                },
                Posting {
                    account: Account::Inventory,
                    amount: neg(cost_removed)?,
                    instrument: instrument.clone(),
                },
                Posting {
                    account: Account::RealizedPnl,
                    amount: neg(fill.realized_pnl)?,
                    instrument: instrument.clone(),
                },
                Posting {
                    account: Account::FeeExpense,
                    amount: fill.fee,
                    instrument,
                },
            ]
        }
    };
    ledger.append_transaction(&fill.ledger_transaction_id, &reference, postings)
}

/// Run a shadow session over a loaded series: step the evaluation
/// point across the window, one governed session per prefix.
///
/// Evaluation points start at the first tick where the strategy's
/// long window is defined (`long_window - 1`) and step by one tick
/// to the end of the window. Fewer ticks than that is an error — a
/// shadow run over nothing must not produce a report that looks like
/// one that ran.
pub fn run_shadow_session(
    run_id: &str,
    identity: &SeriesIdentity,
    events: &[MarketEvent],
    spec: &BacktestSpec,
    keyring: &LessonKeyring,
) -> Result<ShadowReport, String> {
    if run_id.trim().is_empty() {
        return Err("shadow run_id must not be empty".to_string());
    }
    spec.validate()?;
    // The ticks this strategy evaluates, in canonical order.
    let mut ordered: Vec<MarketEvent> = events.to_vec();
    crate::archive::canonical_order(&mut ordered);
    let ticks: Vec<&MarketEvent> = ordered
        .iter()
        .filter(|e| e.kind == EventKind::PriceTick && e.instrument == spec.instrument)
        .collect();
    // Resource bound (PR #426 F-13): stepping is quadratic in the
    // window by contract design (each point replays its prefix),
    // so the window is capped — a crafted or simply huge series is
    // refused by name instead of exhausting the host.
    if ticks.len() > MAX_SHADOW_TICKS {
        return Err(format!(
            "series holds {} price ticks for {} but the shadow stepping bound is {MAX_SHADOW_TICKS}: refuse to step an unbounded window",
            ticks.len(),
            spec.instrument
        ));
    }
    if ticks.len() < spec.long_window {
        return Err(format!(
            "series holds {} price ticks for {} but the strategy's long window is {}: no evaluation point exists in this window",
            ticks.len(),
            spec.instrument,
            spec.long_window
        ));
    }
    let source = ticks[0].source.clone();
    let mut evaluations = Vec::new();
    let mut final_report = None;
    let mut previous_outcomes: std::collections::BTreeMap<String, crate::backtest::OrderStatus> =
        std::collections::BTreeMap::new();
    for index in (spec.long_window - 1)..ticks.len() {
        let step_ts = ticks[index].event_ts;
        // The expanding prefix: every series event up to and
        // including this step's tick, by position in canonical
        // order — NOT by `event_ts <= step_ts`, because distinct
        // quotations can share one `event_ts` (DIA re-serves a
        // quotation with a moved volume at the same `Time`), and a
        // timestamp filter would fold a later tick into an earlier
        // step and evaluate it twice.
        // Pointer identity, not event_id: two distinct quotations
        // can share an event_id (same `Time`, same price, moved
        // volume — the event id does not carry the volume).
        let tick_pos = ordered
            .iter()
            .position(|e| std::ptr::eq(e, ticks[index]))
            .expect("tick came from the ordered series");
        let prefix: Vec<MarketEvent> = ordered[..=tick_pos].to_vec();
        let config = SessionConfig {
            run_id: format!("{run_id}-step-{}", evaluations.len()),
            spec: spec.clone(),
        };
        let feeds = vec![FeedInput {
            source: source.clone(),
            state: FeedState::Present,
            detail: format!(
                "shadow series {} (verified={}) prefix to event_ts {step_ts}",
                identity.archive_sha256, identity.verified
            ),
            events: prefix,
        }];
        let report = run_session(&config, &feeds, keyring)?;
        let result = &report.result;
        // Attribution by diff against the previous step's run: an
        // intent is raised at the first step whose run contains its
        // order id, and resolved at the first step whose run shows
        // it filled/rejected. (Timestamps and event ids cannot do
        // this job: distinct quotations can share both.)
        let mut permit_refs = Vec::new();
        let mut ledger_ids = Vec::new();
        let mut rejection_codes = Vec::new();
        let mut filled_here = false;
        let mut rejected_here = false;
        let mut signal_here = false;
        let mut expired_here = false;
        for outcome in &result.outcomes {
            let prev_status = previous_outcomes.get(&outcome.intent.order_id);
            if prev_status.is_none() {
                signal_here = true;
            }
            match outcome.status {
                crate::backtest::OrderStatus::Filled => {
                    if prev_status != Some(&crate::backtest::OrderStatus::Filled) {
                        filled_here = true;
                        let fill = outcome
                            .fill
                            .as_ref()
                            .expect("filled outcome carries a fill");
                        permit_refs.push(permit_ref(&fill.order_id, &fill.execution_event_id));
                        ledger_ids.push(fill.ledger_transaction_id.clone());
                    }
                }
                crate::backtest::OrderStatus::Rejected => {
                    if prev_status != Some(&crate::backtest::OrderStatus::Rejected) {
                        rejected_here = true;
                        if let Some(rejection) = &outcome.rejection {
                            rejection_codes.push(rejection.code.clone());
                            // A rejection whose code is not the
                            // governor's own (`governor_*`) reached
                            // the broker — which means the governor
                            // minted its permit and the broker
                            // refused the fill (e.g. a sell against
                            // a flat book). That permit's reference
                            // belongs in the record too: the intent
                            // was governor-permitted, then refused
                            // on book arithmetic.
                            if !rejection.code.starts_with("governor_") {
                                permit_refs.push(permit_ref(
                                    &outcome.intent.order_id,
                                    &ticks[index].event_id,
                                ));
                            }
                        }
                    }
                }
                crate::backtest::OrderStatus::Expired => {
                    expired_here = true;
                }
            }
        }
        previous_outcomes = result
            .outcomes
            .iter()
            .map(|o| (o.intent.order_id.clone(), o.status))
            .collect();
        // An intent raised at this step reads `expired` in this
        // step's own prefix run whenever the window ends before its
        // execution tick — that is latency pending, not expiry.
        // True expiry is only visible at the final step.
        let is_last_step = index + 1 == ticks.len();
        let outcome = if filled_here {
            "filled"
        } else if rejected_here || !rejection_codes.is_empty() {
            "rejected"
        } else if expired_here && is_last_step {
            "expired"
        } else if signal_here {
            "signal"
        } else {
            "hold"
        };
        let price = Decimal::parse(
            &ticks[index]
                .price
                .as_ref()
                .ok_or_else(|| {
                    format!(
                        "price tick {} carries no price payload",
                        ticks[index].event_id
                    )
                })?
                .price,
        )?;
        evaluations.push(EvaluationRecord {
            step: evaluations.len(),
            event_ts: step_ts,
            event_id: ticks[index].event_id.clone(),
            price,
            ticks_in_window: index + 1,
            outcome: outcome.to_string(),
            permit_refs,
            ledger_transaction_ids: ledger_ids,
            rejection_codes,
            halt_receipts: result.halt_receipts.len(),
            run_hash: result.run_hash.clone(),
            trial_balance_zero: report.trial_balance_zero,
            equity: result.final_report.equity,
        });
        final_report = Some(report);
    }
    let final_report = final_report.expect("at least one evaluation ran");
    // The shadow ledger: the full window's fills, posted under their
    // own transaction ids; the trial balance is computed, not asserted.
    let mut ledger = Ledger::new();
    for fill in &final_report.result.fills {
        post_fill(&mut ledger, fill)?;
    }
    let ledger_trial_balance = ledger.trial_balance()?;
    Ok(ShadowReport {
        run_id: run_id.to_string(),
        mode: "shadow".to_string(),
        strategy_id: spec.strategy_id.clone(),
        instrument: spec.instrument.clone(),
        series: identity.clone(),
        evaluations,
        total_fills: final_report.result.fills.len(),
        ledger_entries: ledger.entries().len(),
        ledger_trial_balance,
        final_trial_balance_zero: final_report.trial_balance_zero,
        final_run_hash: final_report.run_hash.clone(),
        limitations: SHADOW_LIMITATIONS.iter().map(ToString::to_string).collect(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::archive::build_archive;
    use crate::event::PriceData;

    fn tick(price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            "dia",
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

    fn identity(ticks: usize) -> SeriesIdentity {
        SeriesIdentity {
            kind: SeriesKind::DiaArchive,
            location: "test".to_string(),
            archive_sha256: "abc".to_string(),
            event_count: ticks,
            verified: false,
            first_event_ts: Some(1000),
            last_event_ts: Some(1070),
            gaps: Vec::new(),
            price_ticks: ticks,
        }
    }

    fn worked_events() -> Vec<MarketEvent> {
        // The session suite's worked example: crossover up then
        // down — fills on both sides of the book.
        vec![
            tick("10", 1000),
            tick("9", 1010),
            tick("8", 1020),
            tick("12", 1030),
            tick("14", 1040),
            tick("2", 1050),
            tick("3", 1060),
            tick("16", 1070),
        ]
    }

    #[test]
    fn shadow_steps_multiple_points_and_ledgers_every_fill() {
        let events = worked_events();
        let keyring = LessonKeyring::dev_default();
        let report =
            run_shadow_session("shadow-test-1", &identity(8), &events, &spec(), &keyring).unwrap();
        assert_eq!(report.mode, "shadow");
        // Points from the first long-window tick to the end: 8 − 2.
        assert_eq!(report.evaluations.len(), 6);
        assert!(report.evaluations.iter().all(|e| e.trial_balance_zero));
        // The worked example fills twice over the full window; each
        // fill's permit ref and ledger id land on the step whose
        // tick priced it.
        assert_eq!(report.total_fills, 2);
        let permitted: Vec<&EvaluationRecord> = report
            .evaluations
            .iter()
            .filter(|e| !e.permit_refs.is_empty())
            .collect();
        assert_eq!(permitted.len(), 2);
        assert!(permitted
            .iter()
            .all(|e| e.permit_refs[0].starts_with("permit:order-")));
        assert!(permitted
            .iter()
            .all(|e| !e.ledger_transaction_ids.is_empty()));
        assert_eq!(report.ledger_trial_balance, Decimal::ZERO);
        assert!(report.ledger_entries >= 6);
        assert!(report.final_trial_balance_zero);
    }

    #[test]
    fn shadow_is_deterministic() {
        let events = worked_events();
        let keyring = LessonKeyring::dev_default();
        let a = run_shadow_session("s", &identity(8), &events, &spec(), &keyring).unwrap();
        let b = run_shadow_session("s", &identity(8), &events, &spec(), &keyring).unwrap();
        assert_eq!(a.final_run_hash, b.final_run_hash);
        assert_eq!(a.evaluations, b.evaluations);
    }

    #[test]
    fn too_few_ticks_is_an_error_not_a_report() {
        let events = vec![tick("10", 1000), tick("9", 1010)];
        let keyring = LessonKeyring::dev_default();
        let err = run_shadow_session("s", &identity(2), &events, &spec(), &keyring).unwrap_err();
        assert!(err.contains("no evaluation point"), "got: {err}");
    }

    #[test]
    fn sell_against_a_flat_book_is_permitted_then_refused() {
        // Crossover down first: the sell intent is governor-gated,
        // a permit is minted, and the broker refuses it (no
        // shorting in paper mode) — the step records both the
        // permit ref and the refusal code.
        let events = vec![
            tick("8", 1000),
            tick("10", 1010),
            tick("12", 1020),
            tick("9", 1030),
            tick("7", 1040),
            tick("6", 1050),
        ];
        let keyring = LessonKeyring::dev_default();
        let report =
            run_shadow_session("shadow-test-2", &identity(6), &events, &spec(), &keyring).unwrap();
        let rejected: Vec<&EvaluationRecord> = report
            .evaluations
            .iter()
            .filter(|e| e.outcome == "rejected")
            .collect();
        assert_eq!(rejected.len(), 1, "evaluations: {:?}", report.evaluations);
        assert_eq!(rejected[0].rejection_codes, vec!["insufficient_position"]);
        assert_eq!(rejected[0].permit_refs.len(), 1);
        assert!(rejected[0].permit_refs[0].starts_with("permit:order-"));
        assert_eq!(report.total_fills, 0);
        assert_eq!(report.ledger_trial_balance, Decimal::ZERO);
    }

    #[test]
    fn p3_paths_are_refused() {
        assert!(refuse_p3_path(
            Path::new("/data/administrator/paper-run-2026-12-29/x"),
            "out dir"
        )
        .is_err());
        assert!(refuse_p3_path(
            Path::new("/data/administrator/trading-archive/dia-plume"),
            "series dir"
        )
        .is_ok());
    }

    #[test]
    fn p3_guard_resolves_dotdot_and_symlink_routes() {
        // `..` route that lands inside the tree (PR #426 F-1/F-4).
        assert!(refuse_p3_path(
            Path::new("/data/administrator/trading-archive/../paper-run-2026-12-29/x"),
            "out dir"
        )
        .is_err());
        // Symlinked route into the tree.
        let link = std::env::temp_dir().join(format!("shadow-p3-link-{}", std::process::id()));
        let _ = std::fs::remove_file(&link);
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(P3_ARTEFACT_TREE, &link).unwrap();
            assert!(refuse_p3_path(&link.join("x"), "out dir").is_err());
            std::fs::remove_file(&link).unwrap();
        }
    }

    #[test]
    fn load_series_verifies_against_manifest() {
        // Build a real archive in a temp dir and load it back: the
        // identity must carry the manifest's hash and verified state.
        let dir = std::env::temp_dir().join(format!("shadow-load-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (bytes, manifest) = build_archive(worked_events());
        std::fs::write(dir.join("archive.jsonl"), &bytes).unwrap();
        std::fs::write(
            dir.join("manifest.json"),
            serde_json::to_string(&manifest).unwrap(),
        )
        .unwrap();
        let (identity, events) = load_series(&dir, SeriesKind::DiaArchive, "PLUME").unwrap();
        assert_eq!(identity.archive_sha256, manifest.sha256);
        assert_eq!(identity.event_count, 8);
        assert!(!identity.verified); // no completeness attestation
        assert_eq!(identity.price_ticks, 8);
        assert_eq!(events.len(), 8);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
