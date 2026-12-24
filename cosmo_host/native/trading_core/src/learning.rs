//! `learning` — the Learning Continuum Bridge (W4).
//!
//! The build plan §7 examination, as a crate module:
//!
//! 1. **Lesson schema** — a lesson is structured data, never free-text
//!    only: observation → hypothesis → action → outcome → evidence →
//!    confidence → scope → expiry, as separate typed fields. Every
//!    lesson cites evidence (run id, input data hash, and references
//!    to the halt receipts / event ids that produced it); a lesson
//!    whose evidence does not resolve is not a lesson, and the ledger
//!    refuses to record one.
//! 2. **Capture** — during backtest and paper-broker runs, halt
//!    receipts (the governor's `HaltReceipt` log, W3) are converted
//!    into lessons. The governor's source-disagreement lesson
//!    candidates are the primary feed; every other halt kind also
//!    captures, with its own structured hypothesis/action/outcome.
//! 3. **Recall exam** — cold-query the ledger by instrument/regime
//!    and verify every recalled lesson against its cited evidence
//!    (run id, data hash, receipt existence, lesson-id integrity).
//! 4. **Apply exam** — a held-out scenario run with lesson recall OFF
//!    vs ON, measuring the behavioural delta (here: a governed trade
//!    admitted vs blocked) attributable to specific lesson ids.
//!
//! Persistence is the in-crate, in-memory ledger below — the same
//! honest limit as W2's ledger and W3's receipts log. Databend
//! persistence is W5's integration surface; nothing here claims it.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::backtest::BacktestResult;
use crate::governor::{HaltKind, HaltReceipt};

/// How long a captured lesson stays recallable, in seconds (30 days).
/// Expiry is part of the schema (§7): a lesson past its expiry is
/// retained in the ledger for audit but never recalled or applied.
pub const LESSON_TTL_SECS: i64 = 30 * 86_400;

/// Scope instrument for book-level halts (daily loss, max drawdown,
/// global kill switch). A lesson scoped here applies to every
/// instrument: recall and the apply gate fall back to it for any
/// traded instrument, so a book-level halt can actually block trades.
pub const BOOK_INSTRUMENT: &str = "BOOK";

/// The evidence a lesson cites. All three parts are mandatory:
/// `run_id` and `data_hash` identify the run and its exact input,
/// and `receipt_refs` names the artefacts inside that run —
/// `halt_receipt:<seq>` for a governor halt receipt, `event:<id>`
/// for a market event named by a lesson candidate.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EvidenceRef {
    pub run_id: String,
    pub data_hash: String,
    pub receipt_refs: Vec<String>,
}

/// Where a lesson applies: one instrument, one named regime. Recall
/// and the apply gate match the regime exactly and the instrument
/// exactly, except that a [`BOOK_INSTRUMENT`]-scoped lesson applies
/// to every instrument — a lesson never leaks across regimes, and
/// an instrument lesson never leaks to another instrument.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LessonScope {
    pub instrument: String,
    pub regime: String,
}

/// One lesson, in the §7 schema. The prose fields are separate typed
/// fields of one structured record — the schema is the structure;
/// no field is optional and none may be empty (the ledger enforces
/// this at record time).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Lesson {
    /// Deterministic id: SHA-256 over the lesson's canonical
    /// content. Recomputed on verify — a tampered lesson fails its
    /// own id check.
    pub lesson_id: String,
    pub observation: String,
    pub hypothesis: String,
    pub action: String,
    pub outcome: String,
    pub evidence: EvidenceRef,
    /// Confidence in the hypothesis, basis points (0..=10_000).
    pub confidence_bps: u32,
    pub scope: LessonScope,
    pub recorded_ts: i64,
    pub expires_ts: Option<i64>,
}

/// The fields a lesson id covers, borrowed for hashing. Built by
/// capture (from the values about to be stored) and by
/// `Lesson::id_is_intact` (from the stored lesson) — one definition,
/// so the two can never drift.
pub struct LessonIdParts<'a> {
    pub scope: &'a LessonScope,
    pub observation: &'a str,
    pub hypothesis: &'a str,
    pub action: &'a str,
    pub outcome: &'a str,
    pub evidence: &'a EvidenceRef,
    pub confidence_bps: u32,
    pub recorded_ts: i64,
    pub expires_ts: Option<i64>,
}

impl Lesson {
    /// The content an id is computed over: every `Lesson` field
    /// except the id itself, grouped so the hash input has one
    /// obvious definition shared by capture and verification.
    fn compute_id(parts: &LessonIdParts<'_>) -> String {
        // Hash every content field (all Lesson fields except the id
        // itself), length-prefixed so field boundaries cannot blur.
        // Omitting any field would let it be tampered under a still
        // "intact" id.
        fn put(hasher: &mut Sha256, bytes: &[u8]) {
            hasher.update((bytes.len() as u64).to_be_bytes());
            hasher.update(bytes);
        }
        let mut hasher = Sha256::new();
        // Domain separator + schema version (F-8): a future schema
        // change bumps the version instead of silently
        // reinterpreting existing ids.
        put(&mut hasher, b"cosmo.trading.lesson/v2");
        put(&mut hasher, parts.scope.instrument.as_bytes());
        put(&mut hasher, parts.scope.regime.as_bytes());
        put(&mut hasher, parts.observation.as_bytes());
        put(&mut hasher, parts.hypothesis.as_bytes());
        put(&mut hasher, parts.action.as_bytes());
        put(&mut hasher, parts.outcome.as_bytes());
        put(&mut hasher, parts.evidence.run_id.as_bytes());
        put(&mut hasher, parts.evidence.data_hash.as_bytes());
        put(
            &mut hasher,
            (parts.evidence.receipt_refs.len() as u64)
                .to_be_bytes()
                .as_slice(),
        );
        for r in &parts.evidence.receipt_refs {
            put(&mut hasher, r.as_bytes());
        }
        put(&mut hasher, parts.confidence_bps.to_be_bytes().as_slice());
        put(&mut hasher, parts.recorded_ts.to_be_bytes().as_slice());
        match parts.expires_ts {
            Some(e) => {
                put(&mut hasher, b"some");
                put(&mut hasher, e.to_be_bytes().as_slice());
            }
            None => put(&mut hasher, b"none"),
        }
        format!("{:x}", hasher.finalize())
    }

    /// Recompute the id from the stored content; false means the
    /// lesson was altered after capture.
    pub fn id_is_intact(&self) -> bool {
        self.lesson_id
            == Self::compute_id(&LessonIdParts {
                scope: &self.scope,
                observation: &self.observation,
                hypothesis: &self.hypothesis,
                action: &self.action,
                outcome: &self.outcome,
                evidence: &self.evidence,
                confidence_bps: self.confidence_bps,
                recorded_ts: self.recorded_ts,
                expires_ts: self.expires_ts,
            })
    }
}

/// Whether a receipt clears/resets a halt rather than firing one.
/// Clearing receipts are audit trail, not blocking lessons: capture
/// skips them so a reset cannot be ledgered as a live halt.
fn is_clearing_receipt(kind: HaltKind) -> bool {
    matches!(
        kind,
        HaltKind::DrawdownReset | HaltKind::KillSwitchesReset | HaltKind::InstrumentHaltCleared
    )
}

/// The scope instrument a receipt teaches about: its own
/// instrument, else its lesson candidate's, else — for a
/// strategy-scoped halt — a strategy-qualified scope (a strategy
/// kill must never widen to the whole book), else
/// [`BOOK_INSTRUMENT`] for genuinely book-scoped halts (daily loss,
/// drawdown, global kill switch). Capture and verification share
/// this one definition so they can never drift.
fn effective_instrument(receipt: &HaltReceipt) -> String {
    receipt
        .instrument
        .clone()
        .or_else(|| {
            receipt
                .lesson_candidate
                .as_ref()
                .map(|c| c.instrument.clone())
        })
        .or_else(|| {
            receipt
                .strategy_id
                .as_ref()
                .map(|s| format!("strategy:{s}"))
        })
        .unwrap_or_else(|| BOOK_INSTRUMENT.to_string())
}

/// The regime name a halt kind teaches about. One fixed name per
/// kind, so capture and recall always agree on the vocabulary.
/// Clearing kinds get their own names, never the regime of the halt
/// they clear.
pub fn regime_for(kind: HaltKind) -> &'static str {
    match kind {
        HaltKind::SourceDisagreement => "source_disagreement",
        HaltKind::StaleData | HaltKind::KillSwitchStaleData => "stale_data",
        HaltKind::DailyLoss => "daily_loss",
        HaltKind::MaxDrawdown => "drawdown",
        HaltKind::DrawdownReset => "drawdown_reset",
        HaltKind::KillSwitchGlobal | HaltKind::KillSwitchStrategy => "kill_switch",
        HaltKind::KillSwitchesReset => "kill_switch_reset",
        HaltKind::InstrumentHaltCleared => "instrument_halt_cleared",
        HaltKind::NonMonotonicStream => "non_monotonic_stream",
        HaltKind::MarkingOverflow => "marking_overflow",
    }
}

/// The structured hypothesis / action / outcome a halt kind carries.
/// These are derived from the kind, not written free-hand at capture
/// time, so the same fault always teaches the same lesson shape.
fn lesson_shape(kind: HaltKind) -> (&'static str, &'static str, &'static str) {
    match kind {
        HaltKind::SourceDisagreement => (
            "reference sources disagreeing beyond tolerance signal an unreliable price for this instrument",
            "halt the instrument and do not trade it on a contested price",
            "instrument halted by the governor; disagreement receipted with a lesson candidate",
        ),
        HaltKind::StaleData | HaltKind::KillSwitchStaleData => (
            "a required feed older than its freshness bound signals an unreliable price",
            "halt the affected instruments until fresh data arrives",
            "instruments halted by the governor; staleness receipted",
        ),
        HaltKind::DailyLoss => (
            "a book down by the daily-loss limit signals the strategy set is mis-priced for current conditions",
            "halt all strategies until the next-day reset",
            "all strategies halted by the governor; daily loss receipted",
        ),
        HaltKind::MaxDrawdown => (
            "drawdown beyond the standing limit signals the book must not continue unattended",
            "halt the component; resume only on the explicit owner reset",
            "component halted and latched by the governor; drawdown receipted",
        ),
        HaltKind::DrawdownReset => (
            "an explicit owner reset clears a latched drawdown halt",
            "resume only as the reset directs; the halt itself is not re-fired",
            "latched drawdown halt cleared by owner reset; reset receipted",
        ),
        HaltKind::KillSwitchesReset => (
            "an operator reset clears tripped kill switches",
            "resume only as the reset directs; the trips themselves are not re-fired",
            "kill switches cleared by operator reset; reset receipted",
        ),
        HaltKind::InstrumentHaltCleared => (
            "an operator decision clears an instrument halt",
            "re-admit the instrument as the clearance directs",
            "instrument halt cleared by operator; clearance receipted",
        ),
        _ => (
            "the governor fired a protective halt",
            "respect the halt; do not route around the governor",
            "halt receipted by the governor",
        ),
    }
}

/// Capture lessons from one run's halt receipts. One lesson per
/// halt-firing receipt; clearing receipts (drawdown reset, kill-switch
/// reset, instrument halt cleared) are skipped — they lift a halt, so
/// ledgering them as blocking lessons would block the very trading
/// they re-admit. A receipt carrying a `LessonCandidate` (the W3
/// source-disagreement feed) additionally cites the candidate's
/// event ids as evidence. Lessons from candidate-bearing receipts
/// carry higher confidence: two independent sources were observed
/// disagreeing, which is stronger evidence than a single limit trip.
/// Receipts whose timestamp has no representable expiry
/// (`timestamp + LESSON_TTL_SECS` overflows) are skipped: receipt
/// timestamps derive from event timestamps, i.e. untrusted archive
/// input, and must never panic or wrap into a past expiry.
pub fn capture_from_receipts(
    receipts: &[HaltReceipt],
    run_id: &str,
    data_hash: &str,
) -> Vec<Lesson> {
    // One lesson per halt-firing receipt. Scope instrument: the
    // receipt's own, else its lesson candidate's, else "BOOK" for
    // book-scoped halts (daily loss, drawdown, global kill switch).
    receipts
        .iter()
        .filter(|receipt| !is_clearing_receipt(receipt.kind))
        .filter_map(|receipt| {
            let expires_ts = receipt.timestamp.checked_add(LESSON_TTL_SECS)?;
            let (hypothesis, action, outcome) = lesson_shape(receipt.kind);
            let instrument = effective_instrument(receipt);
            let mut receipt_refs = vec![format!("halt_receipt:{}", receipt.seq)];
            if let Some(candidate) = &receipt.lesson_candidate {
                for event_id in &candidate.event_ids {
                    receipt_refs.push(format!("event:{event_id}"));
                }
            }
            let evidence = EvidenceRef {
                run_id: run_id.to_string(),
                data_hash: data_hash.to_string(),
                receipt_refs,
            };
            let scope = LessonScope {
                instrument,
                regime: regime_for(receipt.kind).to_string(),
            };
            let confidence_bps = if receipt.lesson_candidate.is_some() {
                7_500
            } else {
                5_000
            };
            let lesson_id = Lesson::compute_id(&LessonIdParts {
                scope: &scope,
                observation: &receipt.detail,
                hypothesis,
                action,
                outcome,
                evidence: &evidence,
                confidence_bps,
                recorded_ts: receipt.timestamp,
                expires_ts: Some(expires_ts),
            });
            Some(Lesson {
                lesson_id,
                observation: receipt.detail.clone(),
                hypothesis: hypothesis.to_string(),
                action: action.to_string(),
                outcome: outcome.to_string(),
                evidence,
                confidence_bps,
                scope,
                recorded_ts: receipt.timestamp,
                expires_ts: Some(expires_ts),
            })
        })
        .collect()
}

/// Capture lessons from a completed backtest: the run's own hash is
/// the run id and its input archive hash is the data hash, so every
/// lesson is traceable to the exact replay that taught it.
pub fn capture_from_backtest(result: &BacktestResult) -> Vec<Lesson> {
    capture_from_receipts(
        &result.halt_receipts,
        &result.run_hash,
        &result.input_archive_sha256,
    )
}

/// The in-crate lesson ledger. In-memory, insertion-ordered,
/// deduplicated by lesson id. (Databend persistence is W5's
/// surface — see the module docs.)
#[derive(Debug, Clone, Default)]
pub struct LessonLedger {
    lessons: Vec<Lesson>,
    /// Lesson ids superseded by a clearing receipt (an owner
    /// drawdown reset, a kill-switch reset, an instrument-halt
    /// clear). Superseded lessons stay in the ledger for audit —
    /// with their ids intact — but are never recalled or applied:
    /// a cleared halt must not keep blocking for the lesson's
    /// full TTL after the governor has re-admitted the scope.
    superseded: std::collections::BTreeSet<String>,
}

/// The closed regime vocabulary: exactly the names `regime_for`
/// can produce for some `HaltKind`.
fn is_canonical_regime(regime: &str) -> bool {
    matches!(
        regime,
        "source_disagreement"
            | "stale_data"
            | "daily_loss"
            | "drawdown"
            | "drawdown_reset"
            | "kill_switch"
            | "kill_switch_reset"
            | "instrument_halt_cleared"
            | "non_monotonic_stream"
            | "marking_overflow"
    )
}

fn validate_lesson(lesson: &Lesson) -> Result<(), String> {
    if lesson.observation.is_empty()
        || lesson.hypothesis.is_empty()
        || lesson.action.is_empty()
        || lesson.outcome.is_empty()
    {
        return Err("lesson fields must all be present and non-empty".to_string());
    }
    if lesson.scope.instrument.is_empty() || lesson.scope.regime.is_empty() {
        return Err("lesson scope must name an instrument and a regime".to_string());
    }
    // The regime vocabulary is closed: exactly the names
    // `regime_for` can produce. A free-form regime could never be
    // recalled by the gate's exact matching and would silently
    // widen or strand the lesson.
    if !is_canonical_regime(&lesson.scope.regime) {
        return Err(format!(
            "lesson regime {} is not a canonical regime name",
            lesson.scope.regime
        ));
    }
    // Every evidence ref must be well-formed, and at least one must
    // be a halt-receipt ref: an event-only lesson cites no halt and
    // can never verify (its `cited` set would be empty), yet would
    // still block via the gate — the record/verify asymmetry is
    // closed here, at the record boundary.
    let mut halt_refs = 0usize;
    for r in &lesson.evidence.receipt_refs {
        if let Some(seq) = r.strip_prefix("halt_receipt:") {
            if seq.parse::<u64>().is_err() {
                return Err(format!("malformed halt_receipt ref {r}"));
            }
            halt_refs += 1;
        } else if let Some(event_id) = r.strip_prefix("event:") {
            if event_id.is_empty() {
                return Err("event ref must name an event id".to_string());
            }
        } else {
            return Err(format!("unrecognised evidence ref {r}"));
        }
    }
    if halt_refs == 0 {
        return Err(
            "lesson must cite at least one halt_receipt ref: event refs alone cite no halt"
                .to_string(),
        );
    }
    if lesson.evidence.run_id.is_empty()
        || lesson.evidence.data_hash.is_empty()
        || lesson.evidence.receipt_refs.is_empty()
    {
        return Err(
            "lesson must cite evidence: run id, data hash and at least one receipt ref".to_string(),
        );
    }
    if lesson.confidence_bps > 10_000 {
        return Err("confidence_bps cannot exceed 10000".to_string());
    }
    // TTL is part of the schema: expiry is exactly recorded + TTL.
    // `None` (never expiring) or any other expiry would let a crafted
    // lesson block trading indefinitely or be born expired.
    let expected_expiry = lesson
        .recorded_ts
        .checked_add(LESSON_TTL_SECS)
        .ok_or_else(|| "lesson recorded_ts has no representable expiry".to_string())?;
    if lesson.expires_ts != Some(expected_expiry) {
        return Err(format!(
            "lesson expires_ts must be recorded_ts + {LESSON_TTL_SECS} seconds"
        ));
    }
    if !lesson.id_is_intact() {
        return Err("lesson_id does not match the lesson content".to_string());
    }
    Ok(())
}

impl LessonLedger {
    pub fn new() -> Self {
        Self::default()
    }

    /// Record one lesson. Refuses — with the reason — any lesson
    /// that is not fully structured and evidence-cited: an
    /// evidence-less "lesson" is logging, not learning (§7.4).
    pub fn record(&mut self, lesson: Lesson) -> Result<(), String> {
        validate_lesson(&lesson)?;
        if self.lessons.iter().any(|l| l.lesson_id == lesson.lesson_id) {
            return Ok(()); // already ledgered; capture is idempotent
        }
        self.lessons.push(lesson);
        Ok(())
    }

    /// Record a batch atomically: every lesson is validated before
    /// any is inserted, so a failed batch leaves the ledger unchanged
    /// rather than partially applied.
    pub fn record_all(&mut self, lessons: impl IntoIterator<Item = Lesson>) -> Result<(), String> {
        let lessons: Vec<Lesson> = lessons.into_iter().collect();
        for lesson in &lessons {
            validate_lesson(lesson)?;
        }
        for lesson in lessons {
            if !self.lessons.iter().any(|l| l.lesson_id == lesson.lesson_id) {
                self.lessons.push(lesson);
            }
        }
        Ok(())
    }

    /// Apply one clearing receipt to the ledger: lessons in the
    /// cleared scope are superseded (see the `superseded` field).
    /// Returns how many lessons were newly superseded. Mapping:
    /// a drawdown reset clears BOOK drawdown lessons; a
    /// kill-switch reset clears kill-switch lessons; an
    /// instrument-halt clear clears that instrument's lessons.
    /// Non-clearing receipts change nothing.
    pub fn apply_clearing(&mut self, receipt: &HaltReceipt) -> usize {
        if !is_clearing_receipt(receipt.kind) {
            return 0;
        }
        let mut newly = 0;
        for lesson in &self.lessons {
            let hit = match receipt.kind {
                HaltKind::DrawdownReset => {
                    lesson.scope.instrument == BOOK_INSTRUMENT && lesson.scope.regime == "drawdown"
                }
                HaltKind::KillSwitchesReset => lesson.scope.regime == "kill_switch",
                HaltKind::InstrumentHaltCleared => receipt
                    .instrument
                    .as_ref()
                    .is_some_and(|i| lesson.scope.instrument == *i),
                _ => false,
            };
            if hit && self.superseded.insert(lesson.lesson_id.clone()) {
                newly += 1;
            }
        }
        newly
    }

    /// Capture one run into this ledger, in receipt order. The
    /// batch is atomic: every lesson it would record is validated
    /// before any ledger effect, so an invalid batch changes
    /// nothing — no supersessions, no inserts. Effects then apply
    /// in the order the receipts occurred: a clearing receipt
    /// supersedes lessons recorded before it (in earlier runs or
    /// earlier in this batch); a halt recorded after its clearing
    /// is live, and a halt whose lesson was superseded earlier
    /// REVIVES — the fault recurred after the clear. This is the
    /// composition a session driver should use —
    /// `capture_from_receipts` alone is the pure conversion,
    /// without ledger effects.
    pub fn capture_into(
        &mut self,
        receipts: &[HaltReceipt],
        run_id: &str,
        data_hash: &str,
    ) -> Result<usize, String> {
        let lessons = capture_from_receipts(receipts, run_id, data_hash);
        for lesson in &lessons {
            validate_lesson(lesson)?;
        }
        let count = lessons.len();
        for receipt in receipts {
            if is_clearing_receipt(receipt.kind) {
                self.apply_clearing(receipt);
                continue;
            }
            for lesson in capture_from_receipts(std::slice::from_ref(receipt), run_id, data_hash) {
                if self.superseded.remove(&lesson.lesson_id) {
                    // Revived: this halt recurred after its clear.
                } else if !self.lessons.iter().any(|l| l.lesson_id == lesson.lesson_id) {
                    self.lessons.push(lesson);
                }
            }
        }
        Ok(count)
    }

    pub fn lessons(&self) -> &[Lesson] {
        &self.lessons
    }

    pub fn len(&self) -> usize {
        self.lessons.len()
    }

    pub fn is_empty(&self) -> bool {
        self.lessons.is_empty()
    }

    /// Cold recall: the lessons held for one instrument (and, when
    /// given, one regime) that have not expired at `now_ts`.
    /// Book-scoped lessons ([`BOOK_INSTRUMENT`]) recall for every
    /// instrument; instrument-scoped lessons recall only for their
    /// own. Lessons with no expiry fail closed (never recalled).
    pub fn query(&self, instrument: &str, regime: Option<&str>, now_ts: i64) -> Vec<&Lesson> {
        self.lessons
            .iter()
            .filter(|l| l.scope.instrument == instrument || l.scope.instrument == BOOK_INSTRUMENT)
            .filter(|l| regime.is_none_or(|r| l.scope.regime == r))
            .filter(|l| !self.superseded.contains(&l.lesson_id))
            // Live window is [recorded_ts, expires_ts): a lesson is
            // not live before it was recorded (a future-dated
            // lesson — e.g. captured from a far-future archive
            // timestamp — must not block at ordinary times) and is
            // expired at its expiry instant.
            .filter(|l| l.recorded_ts <= now_ts)
            .filter(|l| matches!(l.expires_ts, Some(e) if now_ts < e))
            .collect()
    }
}

/// The evidence a recall is verified against: the run the lessons
/// claim to come from, identified by id and input hash, with the
/// run's halt receipts available for ref resolution.
pub struct EvidenceSource<'a> {
    pub run_id: &'a str,
    pub data_hash: &'a str,
    pub receipts: &'a [HaltReceipt],
}

/// Verify one recalled lesson against its cited evidence. Every
/// check must pass; the first failure is returned as the reason.
pub fn verify_lesson(lesson: &Lesson, source: &EvidenceSource<'_>) -> Result<(), String> {
    if !lesson.id_is_intact() {
        return Err(format!(
            "lesson {}: id does not match its content",
            lesson.lesson_id
        ));
    }
    // Verify is not weaker than record: a lesson citing no halt
    // receipt has no halt to bind to, whatever else it cites.
    // (With empty refs every loop below would no-op and the
    // lesson would verify against nothing.)
    if !lesson
        .evidence
        .receipt_refs
        .iter()
        .any(|r| r.starts_with("halt_receipt:"))
    {
        return Err(format!(
            "lesson {}: cites no halt_receipt ref — nothing to verify against",
            lesson.lesson_id
        ));
    }
    if lesson.evidence.run_id != source.run_id {
        return Err(format!(
            "lesson {}: cites run {} but the evidence source is run {}",
            lesson.lesson_id, lesson.evidence.run_id, source.run_id
        ));
    }
    if lesson.evidence.data_hash != source.data_hash {
        return Err(format!(
            "lesson {}: cites data hash {} but the evidence source has {}",
            lesson.lesson_id, lesson.evidence.data_hash, source.data_hash
        ));
    }
    // Cited receipts must be the halt this lesson describes: same
    // regime (via the receipt kind) and same effective instrument
    // (receipt instrument, else candidate instrument, else BOOK).
    // Existence alone would let any intact-id lesson cite an
    // unrelated receipt in the same run.
    let mut cited: Vec<&HaltReceipt> = Vec::new();
    for r in &lesson.evidence.receipt_refs {
        if let Some(seq) = r.strip_prefix("halt_receipt:") {
            let seq: u64 = seq
                .parse()
                .map_err(|_| format!("lesson {}: malformed receipt ref {r}", lesson.lesson_id))?;
            // A seq identifies a receipt only within its own run.
            // If the source carries the same seq more than once
            // (receipts from two runs presented together), the ref
            // is ambiguous: fail closed unless EVERY receipt with
            // that seq binds to this lesson. Accepting the first
            // match would let a fabricated lesson cite an unrelated
            // run's receipt that happens to share the seq.
            let matches: Vec<&HaltReceipt> =
                source.receipts.iter().filter(|rc| rc.seq == seq).collect();
            if matches.is_empty() {
                return Err(format!(
                    "lesson {}: cited halt receipt seq {seq} is not in the evidence source",
                    lesson.lesson_id
                ));
            }
            for receipt in matches {
                if is_clearing_receipt(receipt.kind) {
                    return Err(format!(
                        "lesson {}: cited halt receipt seq {seq} is a clearing receipt, not a halt",
                        lesson.lesson_id
                    ));
                }
                if regime_for(receipt.kind) != lesson.scope.regime {
                    return Err(format!(
                        "lesson {}: cited halt receipt seq {seq} is regime {} but the lesson claims {}",
                        lesson.lesson_id,
                        regime_for(receipt.kind),
                        lesson.scope.regime
                    ));
                }
                let effective = effective_instrument(receipt);
                if effective != lesson.scope.instrument {
                    return Err(format!(
                        "lesson {}: cited halt receipt seq {seq} is for instrument {effective} but the lesson claims {}",
                        lesson.lesson_id, lesson.scope.instrument
                    ));
                }
                cited.push(receipt);
            }
        } else if !r.starts_with("event:") {
            return Err(format!(
                "lesson {}: unrecognised evidence ref {r}",
                lesson.lesson_id
            ));
        }
    }
    // Content binding: the lesson must BE the cited halt, not
    // merely share its regime and instrument. Capture sets the
    // observation to the receipt's detail and the recorded
    // timestamp to the receipt's timestamp; a lesson whose
    // observation or timestamp differs from every cited receipt
    // is a fabrication riding on a real receipt's identity.
    for receipt in &cited {
        if receipt.detail != lesson.observation || receipt.timestamp != lesson.recorded_ts {
            return Err(format!(
                "lesson {}: observation/recorded_ts do not match cited halt receipt seq {} (content binding)",
                lesson.lesson_id, receipt.seq
            ));
        }
        // Candidate completeness: if a cited receipt carries a
        // lesson candidate, the lesson must cite that candidate's
        // event ids — a disagreement lesson that drops the
        // candidate's events has dropped its evidence.
        if let Some(candidate) = &receipt.lesson_candidate {
            for event_id in &candidate.event_ids {
                if !lesson
                    .evidence
                    .receipt_refs
                    .contains(&format!("event:{event_id}"))
                {
                    return Err(format!(
                        "lesson {}: cited halt receipt seq {} carries a lesson candidate whose event {event_id} is not cited",
                        lesson.lesson_id, receipt.seq
                    ));
                }
            }
        }
    }
    // Exact-source reproduction: at least one cited receipt must
    // deterministically reproduce this lesson in full — every
    // field, via the same capture path that minted it. The checks
    // above bind regime, instrument, observation and timestamp;
    // this binds the remaining fields (hypothesis, action,
    // outcome, confidence, expiry, evidence) to the receipt's
    // deterministic lesson shape, so no field can be rewritten
    // while riding on a real receipt's identity.
    let reproduced = cited.iter().any(|receipt| {
        capture_from_receipts(
            std::slice::from_ref(*receipt),
            source.run_id,
            source.data_hash,
        )
        .first()
            == Some(lesson)
    });
    if !reproduced {
        return Err(format!(
            "lesson {}: no cited halt receipt reproduces this lesson exactly (full content binding)",
            lesson.lesson_id
        ));
    }
    // Event refs must belong to a cited receipt's own lesson
    // candidate — not merely to some candidate in the run.
    for r in &lesson.evidence.receipt_refs {
        if let Some(event_id) = r.strip_prefix("event:") {
            let found = cited.iter().any(|rc| {
                rc.lesson_candidate
                    .as_ref()
                    .is_some_and(|c| c.event_ids.iter().any(|id| id == event_id))
            });
            if !found {
                return Err(format!(
                    "lesson {}: cited event {event_id} is not in the lesson candidate of any cited halt receipt",
                    lesson.lesson_id
                ));
            }
        }
    }
    Ok(())
}

/// The recall exam (§7.2): cold-query the ledger, then verify every
/// recalled lesson against the evidence source.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecallExamReport {
    pub recalled: usize,
    pub verified: usize,
    pub failures: Vec<String>,
}

impl RecallExamReport {
    pub fn passed(&self) -> bool {
        self.recalled > 0 && self.failures.is_empty() && self.verified == self.recalled
    }
}

pub fn recall_exam(
    ledger: &LessonLedger,
    instrument: &str,
    regime: Option<&str>,
    now_ts: i64,
    source: &EvidenceSource<'_>,
) -> RecallExamReport {
    let recalled = ledger.query(instrument, regime, now_ts);
    let mut failures = Vec::new();
    let mut verified = 0;
    for lesson in &recalled {
        match verify_lesson(lesson, source) {
            Ok(()) => verified += 1,
            Err(reason) => failures.push(reason),
        }
    }
    RecallExamReport {
        recalled: recalled.len(),
        verified,
        failures,
    }
}

/// The apply gate's decision for one prospective trade.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum GateDecision {
    Allow,
    Block { lesson_id: String, regime: String },
}

/// Consult the ledger before trading `instrument` in `regime`:
/// a live (unexpired) lesson for exactly that scope blocks the
/// trade, and the block names the lesson that caused it — that
/// attribution is what makes the apply exam's delta measurable.
pub fn lesson_gate(
    ledger: &LessonLedger,
    instrument: &str,
    regime: &str,
    now_ts: i64,
) -> GateDecision {
    // Highest confidence wins; ties break to the earliest
    // recorded_ts, then to the earliest ledger position.
    // `query` returns candidates in ledger (insertion) order, so
    // iterating in that order and replacing only on a strictly
    // better (confidence, recorded_ts) pair gives exactly that
    // tie-break — no filtered-position indices are involved.
    // Confidence ranks blockers; it is not an allow/block
    // threshold: any live lesson in scope blocks.
    let mut best: Option<&Lesson> = None;
    for candidate in ledger.query(instrument, Some(regime), now_ts) {
        let wins = match best {
            None => true,
            Some(b) => {
                candidate.confidence_bps > b.confidence_bps
                    || (candidate.confidence_bps == b.confidence_bps
                        && candidate.recorded_ts < b.recorded_ts)
            }
        };
        if wins {
            best = Some(candidate);
        }
    }
    match best {
        Some(lesson) => GateDecision::Block {
            lesson_id: lesson.lesson_id.clone(),
            regime: lesson.scope.regime.clone(),
        },
        None => GateDecision::Allow,
    }
}

/// The apply exam's measured result (§7.3): the same held-out
/// scenario run with recall OFF and ON.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyExamReport {
    /// Fills in the held-out run with lesson recall disabled.
    pub off_fills: usize,
    /// Fills in the held-out run with lesson recall enabled.
    pub on_fills: usize,
    /// Trades blocked by the lesson gate in the ON run.
    pub on_blocked: usize,
    /// The specific lessons the ON run's blocks are attributed to.
    pub blocking_lesson_ids: Vec<String>,
}

impl ApplyExamReport {
    /// The exam passes only if behaviour actually changed AND the
    /// change is attributable to specific lessons.
    pub fn delta_attributable(&self) -> bool {
        self.on_fills != self.off_fills
            && self.on_blocked > 0
            && !self.blocking_lesson_ids.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::broker::{BrokerConfig, OrderIntent, PaperBroker, Side};
    use crate::event::{MarketEvent, PriceData};
    use crate::governor::Governor;
    use crate::money::Decimal;

    const NOW: i64 = 1_700_000_000;
    const DAY: i64 = 86_400;

    fn tick(source: &str, instrument: &str, price: &str, ts: i64) -> MarketEvent {
        MarketEvent::price_tick(
            source,
            "ethereum",
            instrument,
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

    fn dec(text: &str) -> Decimal {
        Decimal::parse(text).unwrap()
    }

    /// Training run: two reference sources disagree on PLUME by 10%
    /// (tolerance is 5%), the governor halts and receipts a lesson
    /// candidate. Returns (receipts, run_id, data_hash).
    fn training_run() -> (Vec<HaltReceipt>, String, String) {
        let mut gov = Governor::from_embedded_config(0).unwrap();
        let events = vec![
            tick("coinmarketcap", "PLUME", "10.00", NOW),
            tick("pyth", "PLUME", "11.00", NOW + 10),
        ];
        let receipts = gov.check_disagreement(&events);
        assert_eq!(receipts.len(), 1);
        assert!(receipts[0].lesson_candidate.is_some());
        (
            receipts,
            "run-training-1".to_string(),
            "datahash-training".to_string(),
        )
    }

    fn trained_ledger() -> (LessonLedger, Vec<HaltReceipt>) {
        let (receipts, run_id, data_hash) = training_run();
        let mut ledger = LessonLedger::new();
        ledger
            .record_all(capture_from_receipts(&receipts, &run_id, &data_hash))
            .unwrap();
        (ledger, receipts)
    }

    // ---- Exam part (a): lessons ledgered with evidence ----

    #[test]
    fn exam_a_lessons_ledgered_with_evidence() {
        let (ledger, _receipts) = trained_ledger();
        assert_eq!(ledger.len(), 1);
        let lesson = &ledger.lessons()[0];
        assert_eq!(lesson.scope.instrument, "PLUME");
        assert_eq!(lesson.scope.regime, "source_disagreement");
        assert!(!lesson.observation.is_empty());
        assert!(!lesson.hypothesis.is_empty());
        assert!(!lesson.action.is_empty());
        assert!(!lesson.outcome.is_empty());
        assert_eq!(lesson.evidence.run_id, "run-training-1");
        assert_eq!(lesson.evidence.data_hash, "datahash-training");
        // The halt receipt itself plus both disagreeing event ids.
        assert_eq!(lesson.evidence.receipt_refs.len(), 3);
        assert!(lesson.evidence.receipt_refs[0].starts_with("halt_receipt:"));
        assert_eq!(lesson.confidence_bps, 7_500);
        assert_eq!(
            lesson.expires_ts,
            Some(lesson.recorded_ts + LESSON_TTL_SECS)
        );
        assert!(lesson.id_is_intact());
    }

    #[test]
    fn ledger_refuses_evidence_less_lessons() {
        let (ledger, _) = trained_ledger();
        let mut bad = ledger.lessons()[0].clone();
        bad.evidence.receipt_refs.clear();
        let mut fresh = LessonLedger::new();
        assert!(fresh.record(bad).is_err());
    }

    #[test]
    fn capture_is_idempotent() {
        let (receipts, run_id, data_hash) = training_run();
        let mut ledger = LessonLedger::new();
        let lessons = capture_from_receipts(&receipts, &run_id, &data_hash);
        ledger.record_all(lessons.clone()).unwrap();
        ledger.record_all(lessons).unwrap();
        assert_eq!(ledger.len(), 1);
    }

    // ---- Exam part (b): recall accurate against the ledger ----

    #[test]
    fn exam_b_recall_verifies_against_evidence() {
        let (ledger, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        // Cold query: by instrument + regime, as an examiner would.
        let report = recall_exam(
            &ledger,
            "PLUME",
            Some("source_disagreement"),
            NOW + 60,
            &source,
        );
        assert!(report.passed(), "failures: {:?}", report.failures);
        assert_eq!(report.recalled, 1);
        assert_eq!(report.verified, 1);
        // Wrong instrument recalls nothing; expired lessons neither.
        assert!(ledger.query("BTC", None, NOW + 60).is_empty());
        let expiry = ledger.lessons()[0].expires_ts.unwrap();
        assert!(ledger.query("PLUME", None, expiry + 1).is_empty());
    }

    #[test]
    fn exam_b_tampered_lesson_fails_verification() {
        let (ledger, receipts) = trained_ledger();
        let mut tampered = ledger.lessons()[0].clone();
        tampered.evidence.data_hash = "datahash-other".to_string();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        // Id integrity fails first (content changed under the id)…
        assert!(verify_lesson(&tampered, &source).is_err());
        // …and a wrong-run source fails an intact lesson too.
        let wrong_run = EvidenceSource {
            run_id: "run-other",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        assert!(verify_lesson(&ledger.lessons()[0], &wrong_run).is_err());
    }

    // ---- Exam part (c): apply exam, held-out OFF vs ON ----

    /// One held-out trade attempt. The held-out data (a week later,
    /// different prices) has never been through capture; the only
    /// thing that can change the outcome between the two runs is
    /// the lesson gate.
    fn held_out_attempt(ledger: Option<&LessonLedger>) -> (usize, Vec<String>) {
        let held_out_ts = NOW + 7 * DAY;
        if let Some(ledger) = ledger {
            if let GateDecision::Block { lesson_id, .. } =
                lesson_gate(ledger, "PLUME", "source_disagreement", held_out_ts)
            {
                return (0, vec![lesson_id]);
            }
        }
        let mut gov = Governor::from_embedded_config(0).unwrap();
        let mut broker = PaperBroker::new(
            BrokerConfig {
                fee_bps: 0,
                slippage_bps: 0,
            },
            dec("100000"),
        )
        .unwrap();
        let exec = tick("dia", "PLUME", "20", held_out_ts + 10);
        let order = OrderIntent {
            order_id: "held-out-1".to_string(),
            strategy_id: "exam".to_string(),
            instrument: "PLUME".to_string(),
            side: Side::Buy,
            quantity: dec("10"),
            signal_event_id: "held-out-signal".to_string(),
            signal_ts: held_out_ts,
            reason: "apply exam".to_string(),
        };
        match gov.execute(&mut broker, &order, &exec, 0) {
            Ok(_) => (1, Vec::new()),
            Err(_) => (0, Vec::new()),
        }
    }

    #[test]
    fn exam_c_apply_delta_attributable_to_specific_lesson() {
        let (ledger, _receipts) = trained_ledger();
        let (off_fills, off_blocked) = held_out_attempt(None);
        let (on_fills, on_blocked_ids) = held_out_attempt(Some(&ledger));
        let report = ApplyExamReport {
            off_fills,
            on_fills,
            on_blocked: on_blocked_ids.len(),
            blocking_lesson_ids: on_blocked_ids.clone(),
        };
        // OFF: no lessons consulted, the held-out trade fills.
        assert_eq!(off_fills, 1);
        assert!(off_blocked.is_empty());
        // ON: the training lesson blocks the trade, by id.
        assert_eq!(on_fills, 0);
        assert_eq!(report.on_blocked, 1);
        assert_eq!(
            report.blocking_lesson_ids,
            vec![ledger.lessons()[0].lesson_id.clone()]
        );
        assert!(report.delta_attributable());
    }

    #[test]
    fn exam_c_no_lesson_no_delta() {
        // Control: an empty ledger changes nothing — the ON run
        // behaves exactly like OFF, so a delta cannot be faked by
        // the harness itself.
        let empty = LessonLedger::new();
        let (off_fills, _) = held_out_attempt(None);
        let (on_fills, blocked) = held_out_attempt(Some(&empty));
        assert_eq!(off_fills, on_fills);
        assert!(blocked.is_empty());
    }

    fn reid(l: &mut Lesson) {
        l.lesson_id = Lesson::compute_id(&LessonIdParts {
            scope: &l.scope,
            observation: &l.observation,
            hypothesis: &l.hypothesis,
            action: &l.action,
            outcome: &l.outcome,
            evidence: &l.evidence,
            confidence_bps: l.confidence_bps,
            recorded_ts: l.recorded_ts,
            expires_ts: l.expires_ts,
        });
    }

    #[test]
    fn tampering_any_content_field_breaks_id_and_record_and_verify() {
        let (ledger, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        let base = ledger.lessons()[0].clone();
        let mut tampered = Vec::new();
        let mut m = base.clone();
        m.hypothesis = "tampered".into();
        tampered.push(m);
        let mut m = base.clone();
        m.action = "tampered".into();
        tampered.push(m);
        let mut m = base.clone();
        m.outcome = "tampered".into();
        tampered.push(m);
        let mut m = base.clone();
        m.confidence_bps = 10_000;
        tampered.push(m);
        let mut m = base.clone();
        m.expires_ts = None;
        tampered.push(m);
        let mut m = base.clone();
        m.expires_ts = Some(base.recorded_ts + 10 * LESSON_TTL_SECS);
        tampered.push(m);
        for m in tampered {
            assert!(!m.id_is_intact());
            assert!(LessonLedger::new().record(m.clone()).is_err());
            assert!(verify_lesson(&m, &source).is_err());
        }
    }

    #[test]
    fn gate_tie_breaks_to_earliest_recorded_then_earliest_inserted() {
        let (ledger, _) = trained_ledger();
        let base = ledger.lessons()[0].clone();
        let mut later = base.clone();
        later.observation = "later".into();
        later.recorded_ts = NOW + 20;
        later.expires_ts = Some(later.recorded_ts + LESSON_TTL_SECS);
        later.confidence_bps = 5_000;
        reid(&mut later);
        let mut earlier = base.clone();
        earlier.observation = "earlier".into();
        earlier.recorded_ts = NOW + 10;
        earlier.expires_ts = Some(earlier.recorded_ts + LESSON_TTL_SECS);
        earlier.confidence_bps = 5_000;
        reid(&mut earlier);
        let mut l = LessonLedger::new();
        l.record(later).unwrap();
        l.record(earlier.clone()).unwrap();
        assert_eq!(
            lesson_gate(&l, "PLUME", "source_disagreement", NOW + 30),
            GateDecision::Block {
                lesson_id: earlier.lesson_id.clone(),
                regime: "source_disagreement".into(),
            }
        );
    }

    #[test]
    fn capture_skips_clearing_receipts_and_regimes_are_distinct() {
        use std::collections::BTreeMap;
        fn receipt(seq: u64, kind: HaltKind) -> HaltReceipt {
            HaltReceipt {
                seq,
                kind,
                instrument: None,
                strategy_id: None,
                detail: format!("detail-{seq}"),
                triggering_values: BTreeMap::new(),
                timestamp: NOW + seq as i64,
                lesson_candidate: None,
            }
        }
        let receipts = vec![
            receipt(1, HaltKind::MaxDrawdown),
            receipt(2, HaltKind::DrawdownReset),
            receipt(3, HaltKind::KillSwitchGlobal),
            receipt(4, HaltKind::KillSwitchesReset),
            receipt(5, HaltKind::InstrumentHaltCleared),
        ];
        let lessons = capture_from_receipts(&receipts, "run-x", "hash-x");
        assert_eq!(lessons.len(), 2);
        assert_eq!(lessons[0].scope.regime, "drawdown");
        assert_eq!(lessons[1].scope.regime, "kill_switch");
        assert_ne!(
            regime_for(HaltKind::DrawdownReset),
            regime_for(HaltKind::MaxDrawdown)
        );
        assert_ne!(
            regime_for(HaltKind::KillSwitchesReset),
            regime_for(HaltKind::KillSwitchGlobal)
        );
        assert!(!lesson_shape(HaltKind::DrawdownReset)
            .2
            .contains("halted and latched"));
        assert!(!lesson_shape(HaltKind::InstrumentHaltCleared)
            .2
            .contains("halted"));
    }

    #[test]
    fn round2_book_binding_atomic_ttl_and_overflow() {
        use std::collections::BTreeMap;
        fn receipt(seq: u64, kind: HaltKind, ts: i64) -> HaltReceipt {
            HaltReceipt {
                seq,
                kind,
                instrument: None,
                strategy_id: None,
                detail: format!("detail-{seq}"),
                triggering_values: BTreeMap::new(),
                timestamp: ts,
                lesson_candidate: None,
            }
        }
        // F-5: overflow timestamp is skipped, never panics/wraps.
        let overflow = vec![receipt(9, HaltKind::DailyLoss, i64::MAX)];
        assert!(capture_from_receipts(&overflow, "r", "h").is_empty());
        // F-1: BOOK lesson blocks any instrument in its regime only.
        let book = vec![receipt(1, HaltKind::DailyLoss, NOW)];
        let mut ledger = LessonLedger::new();
        ledger
            .record_all(capture_from_receipts(&book, "run-x", "hash-x"))
            .unwrap();
        assert_eq!(ledger.lessons()[0].scope.instrument, BOOK_INSTRUMENT);
        assert!(matches!(
            lesson_gate(&ledger, "PLUME", "daily_loss", NOW + 60),
            GateDecision::Block { .. }
        ));
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "source_disagreement", NOW + 60),
            GateDecision::Allow
        );
        // F-3: a failing batch inserts nothing.
        let mut valid = ledger.lessons()[0].clone();
        valid.observation = "valid-2".into();
        reid(&mut valid);
        let mut bad = valid.clone();
        bad.observation = String::new();
        reid(&mut bad);
        assert!(ledger.record_all(vec![valid, bad]).is_err());
        assert_eq!(ledger.len(), 1);
        // F-4: None / non-TTL expiry rejected even with an intact id.
        let mut never = ledger.lessons()[0].clone();
        never.observation = "never".into();
        never.expires_ts = None;
        reid(&mut never);
        assert!(LessonLedger::new().record(never).is_err());
        let mut far = ledger.lessons()[0].clone();
        far.observation = "far".into();
        far.expires_ts = Some(far.recorded_ts + 10 * LESSON_TTL_SECS);
        reid(&mut far);
        assert!(LessonLedger::new().record(far).is_err());
        // F-2: fabricated evidence binding fails verification.
        let (trained, train_receipts) = trained_ledger();
        let mut fab = trained.lessons()[0].clone();
        fab.evidence.receipt_refs = vec![format!("halt_receipt:{}", book[0].seq)];
        reid(&mut fab);
        let mut source_receipts = train_receipts.clone();
        source_receipts.push(book[0].clone());
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &source_receipts,
        };
        assert!(verify_lesson(&fab, &source).is_err());
        let mut fab2 = trained.lessons()[0].clone();
        fab2.scope = LessonScope {
            instrument: BOOK_INSTRUMENT.to_string(),
            regime: "daily_loss".to_string(),
        };
        fab2.evidence.receipt_refs = vec![
            format!("halt_receipt:{}", book[0].seq),
            trained.lessons()[0].evidence.receipt_refs[1].clone(),
        ];
        reid(&mut fab2);
        assert!(verify_lesson(&fab2, &source).is_err());
    }

    /// Shared builder for the fix-round tests (existing tests define
    /// their own local `receipt` fns; this one is module-level and
    /// distinctly named to avoid collisions).
    fn w4_receipt(seq: u64, kind: HaltKind, instrument: Option<&str>, ts: i64) -> HaltReceipt {
        use std::collections::BTreeMap;
        HaltReceipt {
            seq,
            kind,
            instrument: instrument.map(str::to_string),
            strategy_id: None,
            detail: format!("detail-{seq}"),
            triggering_values: BTreeMap::new(),
            timestamp: ts,
            lesson_candidate: None,
        }
    }

    #[test]
    fn fix_f3_validate_rejects_noncanonical_regime_and_malformed_refs() {
        let book = vec![w4_receipt(1, HaltKind::DailyLoss, None, NOW)];
        let base = capture_from_receipts(&book, "run-x", "hash-x")
            .into_iter()
            .next()
            .unwrap();
        // Control: the unmodified captured lesson records fine.
        assert!(LessonLedger::new().record(base.clone()).is_ok());
        // Non-canonical regime: free-form regimes can never be
        // recalled by the gate's exact matching.
        let mut bad = base.clone();
        bad.scope.regime = "not_a_regime".to_string();
        reid(&mut bad);
        assert!(LessonLedger::new().record(bad).is_err());
        // Event-only refs: cites no halt, could never verify.
        let mut bad = base.clone();
        bad.evidence.receipt_refs = vec!["event:evt-1".to_string()];
        reid(&mut bad);
        assert!(LessonLedger::new().record(bad).is_err());
        // Malformed halt ref (non-numeric seq).
        let mut bad = base.clone();
        bad.evidence.receipt_refs = vec!["halt_receipt:NaN".to_string()];
        reid(&mut bad);
        assert!(LessonLedger::new().record(bad).is_err());
        // Empty event id alongside a valid halt ref.
        let mut bad = base.clone();
        bad.evidence.receipt_refs = vec!["halt_receipt:1".to_string(), "event:".to_string()];
        reid(&mut bad);
        assert!(LessonLedger::new().record(bad).is_err());
        // Unrecognised ref scheme.
        let mut bad = base.clone();
        bad.evidence.receipt_refs = vec!["mystery:1".to_string()];
        reid(&mut bad);
        assert!(LessonLedger::new().record(bad).is_err());
    }

    #[test]
    fn fix_f2_verify_binds_lesson_content_to_cited_receipt() {
        let (trained, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        let genuine = trained.lessons()[0].clone();
        // Control: the genuinely captured lesson verifies.
        assert!(verify_lesson(&genuine, &source).is_ok());
        // Fabricated observation riding on the real receipt's refs:
        // regime/instrument/run/hash all match, content does not.
        let mut fab = genuine.clone();
        fab.observation = "fabricated observation".to_string();
        reid(&mut fab);
        assert!(verify_lesson(&fab, &source).is_err());
        // Shifted recorded timestamp (TTL kept consistent so only
        // the content binding can catch it).
        let mut fab = genuine.clone();
        fab.recorded_ts += 1;
        fab.expires_ts = Some(fab.recorded_ts + LESSON_TTL_SECS);
        reid(&mut fab);
        assert!(verify_lesson(&fab, &source).is_err());
    }

    #[test]
    fn fix_f6_verify_requires_candidate_events_cited() {
        let (trained, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        let mut dropped = trained.lessons()[0].clone();
        // The disagreement candidate carries event ids; the captured
        // lesson cites the halt ref plus every candidate event.
        assert!(
            dropped.evidence.receipt_refs.len() > 2,
            "training lesson should cite halt ref + >=2 candidate events, got {:?}",
            dropped.evidence.receipt_refs
        );
        dropped.evidence.receipt_refs.pop();
        reid(&mut dropped);
        assert!(verify_lesson(&dropped, &source).is_err());
    }

    #[test]
    fn fix_f5_strategy_kill_scopes_to_strategy_not_book() {
        let mut kill = w4_receipt(7, HaltKind::KillSwitchStrategy, None, NOW);
        kill.strategy_id = Some("strat-7".to_string());
        let lessons = capture_from_receipts(&[kill], "run-x", "hash-x");
        assert_eq!(lessons.len(), 1);
        assert_eq!(lessons[0].scope.instrument, "strategy:strat-7");
        assert_eq!(lessons[0].scope.regime, "kill_switch");
        let mut ledger = LessonLedger::new();
        ledger.record_all(lessons).unwrap();
        // A strategy kill must not block unrelated instruments
        // book-wide (the pre-fix code widened it to BOOK).
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "kill_switch", NOW + 60),
            GateDecision::Allow
        );
    }

    #[test]
    fn fix_f11_future_dated_lesson_not_live_before_its_recorded_ts() {
        let book = vec![w4_receipt(1, HaltKind::DailyLoss, None, NOW)];
        let mut ledger = LessonLedger::new();
        ledger
            .record_all(capture_from_receipts(&book, "run-x", "hash-x"))
            .unwrap();
        // Before the lesson's own recorded_ts it is not live, even
        // though now_ts < expires_ts (the pre-fix query had no
        // lower bound).
        assert!(ledger
            .query("PLUME", Some("daily_loss"), NOW - 1)
            .is_empty());
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "daily_loss", NOW - 1),
            GateDecision::Allow
        );
        // A far-future-dated lesson (crafted archive timestamp,
        // TTL-consistent so validation accepts it) must not block
        // at ordinary times — only from its recorded_ts on.
        let mut future = ledger.lessons()[0].clone();
        future.recorded_ts = NOW + 30 * DAY;
        future.expires_ts = Some(future.recorded_ts + LESSON_TTL_SECS);
        reid(&mut future);
        let mut ledger2 = LessonLedger::new();
        ledger2.record(future.clone()).unwrap();
        assert!(ledger2.query("PLUME", Some("daily_loss"), NOW).is_empty());
        assert!(matches!(
            lesson_gate(&ledger2, "PLUME", "daily_loss", future.recorded_ts + 60),
            GateDecision::Block { .. }
        ));
    }

    #[test]
    fn fix_f4_f12_clearing_receipts_supersede_lessons() {
        // Drawdown: BOOK drawdown lesson, then a drawdown reset.
        let mut ledger = LessonLedger::new();
        let n = ledger
            .capture_into(
                &[w4_receipt(1, HaltKind::MaxDrawdown, None, NOW)],
                "run-1",
                "hash-1",
            )
            .unwrap();
        assert_eq!(n, 1);
        assert!(matches!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 60),
            GateDecision::Block { .. }
        ));
        let reset = w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 120);
        assert_eq!(ledger.apply_clearing(&reset), 1);
        // Superseded lessons stay in the ledger for audit…
        assert_eq!(ledger.len(), 1);
        // …but are never recalled or applied again.
        assert!(ledger
            .query("PLUME", Some("drawdown"), NOW + 180)
            .is_empty());
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 180),
            GateDecision::Allow
        );
        // A second clearing supersedes nothing new; a non-clearing
        // receipt changes nothing.
        assert_eq!(ledger.apply_clearing(&reset), 0);
        let halt = w4_receipt(3, HaltKind::DailyLoss, None, NOW + 200);
        assert_eq!(ledger.apply_clearing(&halt), 0);

        // Kill switch: global kill lesson cleared by the reset.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[w4_receipt(1, HaltKind::KillSwitchGlobal, None, NOW)],
                "run-1",
                "hash-1",
            )
            .unwrap();
        let reset = w4_receipt(2, HaltKind::KillSwitchesReset, None, NOW + 60);
        assert_eq!(ledger.apply_clearing(&reset), 1);
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "kill_switch", NOW + 120),
            GateDecision::Allow
        );

        // Instrument halt cleared: only that instrument's lessons.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[w4_receipt(
                    1,
                    HaltKind::SourceDisagreement,
                    Some("PLUME"),
                    NOW,
                )],
                "run-1",
                "hash-1",
            )
            .unwrap();
        let cleared = w4_receipt(2, HaltKind::InstrumentHaltCleared, Some("PLUME"), NOW + 60);
        assert_eq!(ledger.apply_clearing(&cleared), 1);
        assert!(ledger
            .query("PLUME", Some("source_disagreement"), NOW + 120)
            .is_empty());

        // capture_into composition: a run whose receipts clear an
        // earlier halt supersedes the old lesson before recording
        // the run's own new lessons.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[w4_receipt(1, HaltKind::MaxDrawdown, None, NOW)],
                "run-1",
                "hash-1",
            )
            .unwrap();
        let old_id = ledger.lessons()[0].lesson_id.clone();
        ledger
            .capture_into(
                &[
                    w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 100),
                    w4_receipt(3, HaltKind::MaxDrawdown, None, NOW + 110),
                ],
                "run-2",
                "hash-2",
            )
            .unwrap();
        let live = ledger.query("PLUME", Some("drawdown"), NOW + 200);
        assert_eq!(live.len(), 1);
        assert_ne!(live[0].lesson_id, old_id);
    }

    #[test]
    fn fix_f1_gate_tiebreak_prefers_earliest_recorded_any_order() {
        let l1 = capture_from_receipts(
            &[w4_receipt(1, HaltKind::DailyLoss, None, NOW)],
            "run-x",
            "hash-x",
        )
        .into_iter()
        .next()
        .unwrap();
        let l2 = capture_from_receipts(
            &[w4_receipt(2, HaltKind::DailyLoss, None, NOW + 100)],
            "run-x",
            "hash-x",
        )
        .into_iter()
        .next()
        .unwrap();
        // Same kind and shape => same confidence; the tie must
        // break to the earliest recorded_ts in both insertion
        // orders (the pre-fix code mixed filtered query indices
        // into the comparison).
        for order in [vec![l1.clone(), l2.clone()], vec![l2, l1.clone()]] {
            let mut ledger = LessonLedger::new();
            ledger.record_all(order).unwrap();
            match lesson_gate(&ledger, "PLUME", "daily_loss", NOW + 200) {
                GateDecision::Block { lesson_id, .. } => {
                    assert_eq!(lesson_id, l1.lesson_id);
                }
                GateDecision::Allow => panic!("expected a block"),
            }
        }
    }

    #[test]
    fn fix_f8_lesson_ids_deterministic_under_domain_separator() {
        // Ids are content addresses under the v2 domain separator:
        // identical captures produce identical ids, and any content
        // change produces a different id (the pre-fix scheme had no
        // domain/version separation).
        let receipts = vec![w4_receipt(1, HaltKind::DailyLoss, None, NOW)];
        let a = capture_from_receipts(&receipts, "run-x", "hash-x");
        let b = capture_from_receipts(&receipts, "run-x", "hash-x");
        assert_eq!(a[0].lesson_id, b[0].lesson_id);
        assert!(a[0].id_is_intact());
        let mut other = receipts.clone();
        other[0].detail = "different detail".to_string();
        let c = capture_from_receipts(&other, "run-x", "hash-x");
        assert_ne!(a[0].lesson_id, c[0].lesson_id);
    }

    #[test]
    fn fix2_f2_verify_rejects_lesson_citing_no_halt_receipt() {
        let (trained, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        // No refs at all: every binding loop would no-op, so verify
        // must refuse outright (record refuses this too).
        let mut no_refs = trained.lessons()[0].clone();
        no_refs.evidence.receipt_refs = vec![];
        reid(&mut no_refs);
        assert!(verify_lesson(&no_refs, &source).is_err());
        // Event refs only — even genuine candidate event ids: with
        // no cited halt receipt there is no candidate to belong to.
        let mut event_only = trained.lessons()[0].clone();
        let real_event = event_only
            .evidence
            .receipt_refs
            .iter()
            .find(|r| r.starts_with("event:"))
            .expect("training lesson cites candidate events")
            .clone();
        event_only.evidence.receipt_refs = vec![real_event];
        reid(&mut event_only);
        assert!(verify_lesson(&event_only, &source).is_err());
    }

    #[test]
    fn fix2_f14_verify_requires_exact_source_reproduction() {
        let (trained, receipts) = trained_ledger();
        let source = EvidenceSource {
            run_id: "run-training-1",
            data_hash: "datahash-training",
            receipts: &receipts,
        };
        let genuine = trained.lessons()[0].clone();
        assert!(verify_lesson(&genuine, &source).is_ok());
        // Observation and recorded_ts (the fields the first binding
        // round checked) stay genuine; the DETERMINISTIC fields are
        // rewritten. Only exact-source reproduction can catch these.
        let mut fab = genuine.clone();
        fab.hypothesis = "rewritten hypothesis".to_string();
        reid(&mut fab);
        assert!(verify_lesson(&fab, &source).is_err());
        let mut fab = genuine.clone();
        fab.confidence_bps = 9_999;
        reid(&mut fab);
        assert!(verify_lesson(&fab, &source).is_err());
        let mut fab = genuine.clone();
        fab.action = "rewritten action".to_string();
        reid(&mut fab);
        assert!(verify_lesson(&fab, &source).is_err());
    }

    #[test]
    fn fix2_f15_capture_into_respects_receipt_order() {
        // Halt followed by its clearing in the same run: the lesson
        // is captured, then superseded — the gate must allow.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[
                    w4_receipt(1, HaltKind::MaxDrawdown, None, NOW),
                    w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 50),
                ],
                "run-1",
                "hash-1",
            )
            .unwrap();
        assert_eq!(ledger.len(), 1);
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 60),
            GateDecision::Allow
        );
        // Clearing followed by the same halt again (identical
        // receipt content, later in the run's order): the fault
        // recurred after the clear, so the lesson revives and the
        // gate blocks again.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[w4_receipt(1, HaltKind::MaxDrawdown, None, NOW)],
                "run-1",
                "hash-1",
            )
            .unwrap();
        ledger
            .capture_into(
                &[
                    w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 50),
                    w4_receipt(1, HaltKind::MaxDrawdown, None, NOW),
                ],
                "run-2",
                "hash-2",
            )
            .unwrap();
        assert!(matches!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 60),
            GateDecision::Block { .. }
        ));
        // Same-run revival: halt, clear, then the identical halt
        // again within ONE batch — the third receipt's lesson is
        // the first's exact id (same run, same evidence), and it
        // must come back live, not stay superseded.
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[
                    w4_receipt(1, HaltKind::MaxDrawdown, None, NOW),
                    w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 50),
                    w4_receipt(1, HaltKind::MaxDrawdown, None, NOW),
                ],
                "run-1",
                "hash-1",
            )
            .unwrap();
        assert!(matches!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 60),
            GateDecision::Block { .. }
        ));
    }

    #[test]
    fn fix2_f17_capture_into_is_atomic_on_an_invalid_batch() {
        let mut ledger = LessonLedger::new();
        ledger
            .capture_into(
                &[w4_receipt(1, HaltKind::MaxDrawdown, None, NOW)],
                "run-1",
                "hash-1",
            )
            .unwrap();
        // The batch carries a clearing receipt AND a halt whose
        // lesson is invalid (empty detail -> empty observation).
        // The whole batch must fail with NO ledger effect: the
        // existing drawdown lesson must still block.
        let bad = w4_receipt(9, HaltKind::DailyLoss, None, NOW + 110);
        let mut bad = bad;
        bad.detail = String::new();
        let result = ledger.capture_into(
            &[w4_receipt(2, HaltKind::DrawdownReset, None, NOW + 100), bad],
            "run-2",
            "hash-2",
        );
        assert!(result.is_err());
        assert_eq!(ledger.len(), 1);
        assert!(matches!(
            lesson_gate(&ledger, "PLUME", "drawdown", NOW + 200),
            GateDecision::Block { .. }
        ));
    }

    #[test]
    fn fix2_f4_live_window_boundaries_are_pinned() {
        let book = vec![w4_receipt(1, HaltKind::DailyLoss, None, NOW)];
        let mut ledger = LessonLedger::new();
        ledger
            .record_all(capture_from_receipts(&book, "run-x", "hash-x"))
            .unwrap();
        let lesson = ledger.lessons()[0].clone();
        // Live at its own recorded instant…
        assert_eq!(
            ledger
                .query("PLUME", Some("daily_loss"), lesson.recorded_ts)
                .len(),
            1
        );
        // …and expired AT its expiry instant: the window is
        // [recorded_ts, expires_ts), pinned here so the boundary
        // convention cannot drift silently.
        let expires = lesson.expires_ts.expect("captured lessons carry an expiry");
        assert!(ledger
            .query("PLUME", Some("daily_loss"), expires)
            .is_empty());
        assert_eq!(
            lesson_gate(&ledger, "PLUME", "daily_loss", expires),
            GateDecision::Allow
        );
    }

    #[test]
    fn fix2_f7_record_all_deduplicates_within_the_batch() {
        let book = vec![w4_receipt(1, HaltKind::DailyLoss, None, NOW)];
        let lesson = capture_from_receipts(&book, "run-x", "hash-x")
            .into_iter()
            .next()
            .unwrap();
        let mut ledger = LessonLedger::new();
        ledger.record_all(vec![lesson.clone(), lesson]).unwrap();
        assert_eq!(ledger.len(), 1);
    }
}
