//! R1 — the loop turn-cycle state machine: prompt queueing with steer
//! priority, steering authorization, pause/resume, cancellation and the
//! run lifecycle, behind the PR #149 contract types.
//!
//! Semantics mirror `omega_prime/agent/conversation_loop.py`'s
//! `PromptQueue` + `RunHandle` (the conformance suite in
//! `omega_prime/tests/test_native_loop_conformance.py` runs the same
//! scripted scenarios against both engines and diffs the event streams).
//! Two deliberate seam differences, both from pyo3-contract.md:
//!
//! - Events are *pulled* through the event log's cursor
//!   (`poll_events`), not pushed to subscribers — so the Python
//!   handle's emit-time re-entrancy (a listener pausing mid-emit) has
//!   no counterpart here; control calls made by a runner *between*
//!   `start_next` and `complete_active`/`fail_active` (steer, pause,
//!   finish) carry the same meaning as in the Python handle.
//! - Items are owned values snapshotted at submit, so the Python
//!   queue's caller-mutation defences hold by construction.

use std::collections::{BTreeSet, VecDeque};

use serde_json::{json, Value};

use crate::errors::CoreError;
use crate::events::EventLog;
use crate::types::{new_hex_id, AgentEvent, PromptItem, PromptKind, PromptStatus, RunState};

/// What `complete_active`/`fail_active` report back.
#[derive(Debug, Clone, PartialEq)]
pub enum Completion {
    /// The active item ran to its outcome.
    Completed(PromptItem),
    /// The run was finished while the item was inside the runner; the
    /// item was cancelled there and its late outcome is discarded.
    Discarded(PromptItem),
}

/// The outcome of `fail_active`: the failed item plus any queued items
/// cancelled by the failure.
#[derive(Debug, Clone, PartialEq)]
pub struct Failure {
    pub item: PromptItem,
    pub cancelled: Vec<PromptItem>,
}

/// The outcome of `finish`.
#[derive(Debug, Clone, PartialEq)]
pub struct FinishOutcome {
    /// True when the run was already terminal (Python returns `False`).
    pub already_terminal: bool,
    /// Every item this finish cancelled, in queue order, with the
    /// in-flight item (when one was cancelled) last.
    pub cancelled: Vec<PromptItem>,
}

/// A runner: settles one item per call, returning its result value or
/// the fully formatted error string (`"<type>: <message>"`, the shape
/// the Python handle records for a raised exception).
pub type ItemRunner<'a> = dyn FnMut(&PromptItem) -> Result<Value, String> + 'a;

/// What `begin_resume` decided.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResumePlan {
    /// Nothing to drain (no runner, re-entrant call, or empty outcome).
    ReturnEmpty,
    /// Drain the queue through the runner.
    Drain,
}

pub struct LoopEngine {
    run_id: String,
    state: RunState,
    queue: VecDeque<PromptItem>,
    max_consecutive_steers: usize,
    allowed_steer_origins: BTreeSet<String>,
    steer_token: String,
    consecutive_steers: usize,
    events: EventLog,
    finish_reason: Option<String>,
    active: Option<PromptItem>,
    consumed_active: Option<PromptItem>,
    executing: bool,
}

impl LoopEngine {
    pub fn new(
        run_id: Option<String>,
        max_consecutive_steers: usize,
        allowed_steer_origins: Vec<String>,
        steer_token: Option<String>,
    ) -> Result<LoopEngine, CoreError> {
        if max_consecutive_steers < 1 {
            return Err(CoreError::Value(
                "max_consecutive_steers must be a positive int".to_string(),
            ));
        }
        let mut origins = BTreeSet::new();
        for origin in allowed_steer_origins {
            if origin.is_empty() {
                return Err(CoreError::Value(
                    "allowed_steer_origins entries must be non-empty strings".to_string(),
                ));
            }
            origins.insert(origin);
        }
        let token = match steer_token {
            Some(t) => {
                if t.chars().count() < 16 {
                    return Err(CoreError::Value(
                        "steer_token must be a string of at least 16 characters".to_string(),
                    ));
                }
                t
            }
            // Auto-generated when omitted so protection is never silently
            // off (the Python queue does the same). Never exposed again:
            // the host provisions its trusted channel out of band.
            None => format!("{}{}{}{}", new_hex_id(), new_hex_id(), new_hex_id(), new_hex_id()),
        };
        Ok(LoopEngine {
            run_id: run_id.unwrap_or_else(new_hex_id),
            state: RunState::Idle,
            queue: VecDeque::new(),
            max_consecutive_steers,
            allowed_steer_origins: origins,
            steer_token: token,
            consecutive_steers: 0,
            events: EventLog::new(0),
            finish_reason: None,
            active: None,
            consumed_active: None,
            executing: false,
        })
    }

    // -- accessors ------------------------------------------------------

    pub fn run_id(&self) -> &str {
        &self.run_id
    }

    pub fn state(&self) -> RunState {
        self.state
    }

    pub fn finish_reason(&self) -> Option<&str> {
        self.finish_reason.as_deref()
    }

    /// Queued (not active) items awaiting delivery.
    pub fn pending_len(&self) -> usize {
        self.queue.len()
    }

    pub fn is_executing(&self) -> bool {
        self.executing
    }

    /// Events after `after_seq`, oldest first (see `EventLog::drain`).
    pub fn poll_events(&self, after_seq: u64, max: Option<usize>) -> Vec<(u64, AgentEvent)> {
        self.events.drain(after_seq, max)
    }

    pub fn events_cursor(&self) -> u64 {
        self.events.cursor()
    }

    // -- submission -----------------------------------------------------

    fn steer_authorized(&self, origin: &str, token: Option<&str>) -> bool {
        if !self.allowed_steer_origins.contains(origin) {
            return false;
        }
        match token {
            Some(candidate) => constant_time_eq(candidate.as_bytes(), self.steer_token.as_bytes()),
            None => false,
        }
    }

    /// Validate and enqueue one item; steer priority applies. Mirrors
    /// `PromptQueue.submit` + `RunHandle.submit`, including the ordering
    /// rule that validation errors precede the steer credential check.
    pub fn submit(
        &mut self,
        text: &str,
        kind_raw: &str,
        origin: Option<&str>,
        steer_token: Option<&str>,
        item_id: Option<String>,
    ) -> Result<PromptItem, CoreError> {
        if self.state.is_terminal() {
            return Err(CoreError::Runtime(format!(
                "run {} is {}; cannot submit",
                self.run_id,
                self.state.as_str()
            )));
        }
        if text.trim().is_empty() {
            return Err(CoreError::Value(
                "prompt text must be a non-empty string".to_string(),
            ));
        }
        let kind = PromptKind::parse(kind_raw).ok_or_else(|| {
            CoreError::Value(format!("unknown prompt kind: '{kind_raw}'"))
        })?;
        let origin = match origin {
            Some(o) => {
                if o.is_empty() {
                    return Err(CoreError::Value(
                        "origin must be a non-empty string".to_string(),
                    ));
                }
                o.to_string()
            }
            None => self.default_origin(kind),
        };
        let item_id = item_id.unwrap_or_else(new_hex_id);
        if self.queue.iter().any(|i| i.item_id == item_id)
            || self.active.as_ref().is_some_and(|i| i.item_id == item_id)
        {
            return Err(CoreError::Value(format!(
                "duplicate item_id: '{item_id}'"
            )));
        }
        if kind == PromptKind::Steer && !self.steer_authorized(&origin, steer_token) {
            return Err(CoreError::Permission(format!(
                "steer origin '{origin}' may not steer this run"
            )));
        }
        let item = PromptItem::new(text.to_string(), kind, item_id, origin);
        if kind == PromptKind::Steer {
            // Steer jumps the queue but stays behind earlier steer items.
            let pos = self
                .queue
                .iter()
                .position(|i| i.kind != PromptKind::Steer)
                .unwrap_or(self.queue.len());
            self.queue.insert(pos, item.clone());
        } else {
            self.queue.push_back(item.clone());
        }
        self.emit(
            "prompt_queued",
            json!({"item_id": item.item_id, "prompt_kind": item.kind.as_str()}),
        );
        Ok(item)
    }

    fn default_origin(&self, kind: PromptKind) -> String {
        if kind == PromptKind::Steer {
            if self.allowed_steer_origins.contains("operator") {
                return "operator".to_string();
            }
            if let Some(first) = self.allowed_steer_origins.iter().next() {
                return first.clone();
            }
        }
        "untrusted".to_string()
    }

    // -- lifecycle --------------------------------------------------------

    pub fn pause(&mut self) {
        if matches!(self.state, RunState::Idle | RunState::Running) {
            self.state = RunState::Paused;
            self.emit("run_paused", json!({}));
        }
    }

    /// Apply the resume state transition and decide whether the caller
    /// should drain. Mirrors `RunHandle.resume`'s ordering: the PAUSED
    /// transition (and its event) happens even for re-entrant calls;
    /// only nested draining is suppressed while a runner is executing.
    pub fn begin_resume(&mut self, has_runner: bool) -> Result<ResumePlan, CoreError> {
        if self.state.is_terminal() {
            return Err(CoreError::Runtime(format!(
                "run {} is {}; cannot resume",
                self.run_id,
                self.state.as_str()
            )));
        }
        let was_paused = self.state == RunState::Paused;
        if was_paused {
            self.state = RunState::Idle;
            self.emit("run_resumed", json!({}));
        }
        if self.executing {
            return Ok(ResumePlan::ReturnEmpty);
        }
        if !has_runner {
            return Ok(ResumePlan::ReturnEmpty);
        }
        if !was_paused {
            // A resume that drains is a resume regardless of prior state.
            self.emit("run_resumed", json!({}));
        }
        Ok(ResumePlan::Drain)
    }

    /// Resume and drain through `runner` in one call (Rust-side drivers;
    /// the Python binding drives the split-phase seam instead).
    pub fn resume(
        &mut self,
        runner: Option<&mut ItemRunner<'_>>,
    ) -> Result<Vec<PromptItem>, CoreError> {
        match self.begin_resume(runner.is_some())? {
            ResumePlan::ReturnEmpty => Ok(Vec::new()),
            ResumePlan::Drain => Ok(self.drain_with(runner.expect("runner checked above"))),
        }
    }

    /// Terminate the run. Queued work is cancelled, never silently
    /// dropped; an in-flight item is cancelled and reported through the
    /// next `complete_active`/`fail_active` as `Completion::Discarded`.
    pub fn finish(&mut self, reason: &str) -> FinishOutcome {
        if self.state.is_terminal() {
            return FinishOutcome {
                already_terminal: true,
                cancelled: Vec::new(),
            };
        }
        let mut cancelled = self.cancel_all_internal(&format!("run finished: {reason}"));
        if let Some(mut active) = self.active.take() {
            active.status = PromptStatus::Cancelled;
            active.error = Some(format!("run finished: {reason}"));
            self.emit(
                "prompt_cancelled",
                json!({"item_id": active.item_id, "error": active.error}),
            );
            cancelled.push(active.clone());
            self.consumed_active = Some(active);
        }
        self.state = RunState::Finished;
        self.finish_reason = Some(reason.to_string());
        self.emit(
            "run_finished",
            json!({"reason": reason, "cancelled": cancelled.len()}),
        );
        FinishOutcome {
            already_terminal: false,
            cancelled,
        }
    }

    /// Cancel every queued item (the run itself is untouched), mirroring
    /// `PromptQueue.cancel_all`. Returns the cancelled items.
    pub fn cancel_all(&mut self, reason: &str) -> Vec<PromptItem> {
        self.cancel_all_internal(reason)
    }

    fn cancel_all_internal(&mut self, reason: &str) -> Vec<PromptItem> {
        let mut out = Vec::new();
        while let Some(mut item) = self.queue.pop_front() {
            item.status = PromptStatus::Cancelled;
            item.error = Some(reason.to_string());
            out.push(item);
        }
        self.consecutive_steers = 0;
        out
    }

    // -- execution --------------------------------------------------------

    /// Pop the next item and mark it active, emitting `prompt_started`.
    /// The caller runs the item, then settles it with `complete_active`
    /// or `fail_active`. While an item is active the engine is
    /// "executing": nested `start_next`/`drain_with` calls refuse, but
    /// `submit`/`pause`/`finish` remain available to the runner.
    pub fn start_next(&mut self) -> Option<PromptItem> {
        if self.executing {
            return None;
        }
        if self.state.is_terminal() || self.state == RunState::Paused {
            return None;
        }
        let Some(item) = self.pop_next() else {
            if self.state == RunState::Running {
                self.state = RunState::Idle;
            }
            return None;
        };
        let mut item = item;
        item.status = PromptStatus::Active;
        self.state = RunState::Running;
        self.executing = true;
        self.active = Some(item.clone());
        self.emit(
            "prompt_started",
            json!({"item_id": item.item_id, "prompt_kind": item.kind.as_str()}),
        );
        Some(item)
    }

    fn pop_next(&mut self) -> Option<PromptItem> {
        if self.queue.is_empty() {
            return None;
        }
        // Steer priority is bounded: after `max_consecutive_steers`
        // steers in a row a queued prompt is delivered next, so a steer
        // loop cannot starve prompts.
        let mut idx = 0;
        if self.queue[0].kind == PromptKind::Steer
            && self.consecutive_steers >= self.max_consecutive_steers
        {
            if let Some(pos) = self.queue.iter().position(|i| i.kind != PromptKind::Steer) {
                idx = pos;
            }
        }
        let item = self.queue.remove(idx)?;
        if item.kind == PromptKind::Steer {
            self.consecutive_steers += 1;
        } else {
            self.consecutive_steers = 0;
        }
        Some(item)
    }

    /// Settle the active item with a successful runner result.
    pub fn complete_active(&mut self, result: Value) -> Option<Completion> {
        if self.active.is_none() {
            return self.consumed_active.take().map(Completion::Discarded);
        }
        let mut item = self.active.take().expect("active checked above");
        self.executing = false;
        item.result = Some(result);
        item.status = PromptStatus::Done;
        self.emit("prompt_done", json!({"item_id": item.item_id}));
        if self.state == RunState::Running && self.queue.is_empty() {
            self.state = RunState::Idle;
        }
        Some(Completion::Completed(item))
    }

    /// Settle the active item with a runner failure. Mirrors the Python
    /// handle: the item fails with the error recorded; a still-running
    /// run fails with it and cancels its queued work; a paused run
    /// stays paused for its operator to decide.
    pub fn fail_active(&mut self, error: String) -> Option<Failure> {
        if self.active.is_none() {
            return self
                .consumed_active
                .take()
                .map(|item| Failure { item, cancelled: Vec::new() });
        }
        let mut item = self.active.take().expect("active checked above");
        self.executing = false;
        item.status = PromptStatus::Failed;
        item.error = Some(error.clone());
        let mut cancelled = Vec::new();
        if matches!(self.state, RunState::Running | RunState::Idle) {
            cancelled = self.cancel_all_internal(&format!("run failed: {error}"));
            self.state = RunState::Failed;
        }
        self.emit(
            "prompt_failed",
            json!({"item_id": item.item_id, "error": error}),
        );
        Some(Failure { item, cancelled })
    }

    /// Drain the queue through `runner` (Rust-side drivers; the Python
    /// binding loops over the split-phase seam with identical outcomes).
    pub fn drain_with(&mut self, runner: &mut ItemRunner<'_>) -> Vec<PromptItem> {
        let mut done = Vec::new();
        loop {
            let Some(item) = self.start_next() else {
                return done;
            };
            match runner(&item) {
                Ok(value) => match self.complete_active(value) {
                    Some(Completion::Completed(item)) => done.push(item),
                    // Cancelled by finish() inside the runner: not done
                    // work, and the drain stops.
                    _ => return done,
                },
                Err(error) => match self.fail_active(error) {
                    Some(failure) => {
                        done.push(failure.item);
                        return done;
                    }
                    None => return done,
                },
            }
        }
    }

    fn emit(&mut self, kind: &str, detail: Value) {
        let detail = detail.as_object().cloned().unwrap_or_default();
        let event = AgentEvent::new(kind, &self.run_id, detail);
        self.events.append(event);
    }
}

/// Length-checked byte comparison that does not short-circuit on the
/// first differing byte (the Python side uses `secrets.compare_digest`).
fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}
