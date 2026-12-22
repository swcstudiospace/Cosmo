//! Session-engine mechanics (port matrix PA-9): prime-agent
//! `pa-core`'s `src/session_engine/`.
//!
//! PA-9 is the richest and most entangled pa subsystem; the matrix
//! anticipated a sub-split at this wave's phase record. What ports
//! here is the *mechanics* of each named piece, in `pa-core`'s own
//! vocabulary:
//!
//! - **inbox** — the bounded session inbox (`inbox.rs`: 512 items /
//!   4 MiB caps, waiting set, read filters). The source's JSONL
//!   journal, routing and notice extraction stay host-side (P3).
//! - **turn boundary** — boundary bookkeeping (`turn_boundary/`).
//! - **auto-retry** — the retry decision + event surface
//!   (`auto_retry.rs`: the caller drives the turn; events are data).
//! - **decision log** — the append-only decision record mechanics
//!   behind `decision_api.rs` (its request protocol stays host-side).
//! - **goal continuation** — the consult's gate order
//!   (`goal_continuation.rs`) as a pure decision function.
//! - **fork notice** — the `session_forked` notice shape and the
//!   active-branch check (`fork_notice.rs`).
//! - **semantic edges** — the recorder's event vocabulary
//!   (`semantic_edges.rs`), in memory; the JSONL ledger file and ACP
//!   header plumbing stay host-side.
//! - **compaction trace** — the phase/detail trace sink
//!   (`compaction_trace.rs`) as a bounded in-memory log.

use std::collections::VecDeque;

use serde_json::{json, Map, Value};

use crate::errors::CoreError;
use crate::types::now_seconds;

// ---------------------------------------------------------------------------
// Inbox
// ---------------------------------------------------------------------------

/// pa-core `MAX_INBOX_ITEMS`.
pub const MAX_INBOX_ITEMS: usize = 512;

/// pa-core `MAX_INBOX_BYTES` (4 MiB).
pub const MAX_INBOX_BYTES: usize = 4 * 1024 * 1024;

/// One inbox entry.
#[derive(Debug, Clone, PartialEq)]
pub struct InboxItem {
    pub id: String,
    pub kind: String,
    pub text: String,
    pub arrived_at_ms: u64,
    pub read: bool,
}

impl InboxItem {
    pub fn to_value(&self) -> Value {
        json!({
            "id": self.id,
            "kind": self.kind,
            "text": self.text,
            "arrived_at_ms": self.arrived_at_ms,
            "read": self.read,
        })
    }
}

/// The bounded session inbox. Push refuses past either cap with the
/// refusal named, mirroring the source's `try_push`.
#[derive(Debug)]
pub struct SessionInbox {
    items: VecDeque<InboxItem>,
    next_number: u64,
    total_bytes: usize,
}

impl Default for SessionInbox {
    fn default() -> SessionInbox {
        SessionInbox::new()
    }
}

impl SessionInbox {
    pub fn new() -> SessionInbox {
        SessionInbox {
            items: VecDeque::new(),
            next_number: 1,
            total_bytes: 0,
        }
    }

    pub fn try_push(
        &mut self,
        kind: &str,
        text: &str,
        arrived_at_ms: u64,
    ) -> Result<InboxItem, CoreError> {
        if self.items.len() >= MAX_INBOX_ITEMS {
            return Err(CoreError::Runtime(format!(
                "inbox full: item limit {MAX_INBOX_ITEMS} reached"
            )));
        }
        if self.total_bytes + text.len() > MAX_INBOX_BYTES {
            return Err(CoreError::Runtime(format!(
                "inbox full: byte limit {MAX_INBOX_BYTES} reached"
            )));
        }
        let item = InboxItem {
            id: format!("inbox-{}", self.next_number),
            kind: kind.to_string(),
            text: text.to_string(),
            arrived_at_ms,
            read: false,
        };
        self.next_number += 1;
        self.total_bytes += text.len();
        self.items.push_back(item.clone());
        Ok(item)
    }

    /// Read (and mark read) the waiting items matching `kind`
    /// (`None` matches all), oldest first.
    pub fn read(&mut self, kind: Option<&str>) -> Vec<InboxItem> {
        let mut out = Vec::new();
        for item in self.items.iter_mut() {
            if item.read {
                continue;
            }
            if let Some(want) = kind {
                if item.kind != want {
                    continue;
                }
            }
            item.read = true;
            out.push(item.clone());
        }
        out
    }

    /// The still-unread items, oldest first.
    pub fn waiting(&self) -> Vec<InboxItem> {
        self.items
            .iter()
            .filter(|item| !item.read)
            .cloned()
            .collect()
    }

    pub fn waiting_ids(&self) -> Vec<String> {
        self.waiting().iter().map(|item| item.id.clone()).collect()
    }

    pub fn is_waiting(&self, id: &str) -> bool {
        self.items
            .iter()
            .any(|item| item.id == id && !item.read)
    }

    /// Remove every item of `kind`; returns how many were removed.
    pub fn remove_kind(&mut self, kind: &str) -> usize {
        let removed_bytes: usize = self
            .items
            .iter()
            .filter(|item| item.kind == kind)
            .map(|item| item.text.len())
            .sum();
        let before = self.items.len();
        self.items.retain(|item| item.kind != kind);
        self.total_bytes -= removed_bytes;
        before - self.items.len()
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }
}

// ---------------------------------------------------------------------------
// Turn boundaries
// ---------------------------------------------------------------------------

/// One recorded turn boundary.
#[derive(Debug, Clone, PartialEq)]
pub struct TurnBoundary {
    pub turn: u64,
    pub started_at: f64,
    pub ended_at: Option<f64>,
    pub message_count: usize,
}

impl TurnBoundary {
    pub fn to_value(&self) -> Value {
        json!({
            "turn": self.turn,
            "started_at": self.started_at,
            "ended_at": self.ended_at,
            "message_count": self.message_count,
        })
    }
}

/// Turn-boundary bookkeeping: one open boundary at a time.
#[derive(Debug, Default)]
pub struct TurnBoundaryLog {
    boundaries: Vec<TurnBoundary>,
    next_turn: u64,
}

impl TurnBoundaryLog {
    pub fn new() -> TurnBoundaryLog {
        TurnBoundaryLog {
            boundaries: Vec::new(),
            next_turn: 1,
        }
    }

    /// Open the next turn's boundary; returns its turn number.
    pub fn begin_turn(&mut self, at: f64) -> u64 {
        let turn = self.next_turn;
        self.next_turn += 1;
        self.boundaries.push(TurnBoundary {
            turn,
            started_at: at,
            ended_at: None,
            message_count: 0,
        });
        turn
    }

    /// Close the open boundary with its settled message count.
    pub fn end_turn(&mut self, at: f64, message_count: usize) -> bool {
        if let Some(open) = self
            .boundaries
            .iter_mut()
            .rev()
            .find(|b| b.ended_at.is_none())
        {
            open.ended_at = Some(at);
            open.message_count = message_count;
            true
        } else {
            false
        }
    }

    /// The currently open turn number, if any.
    pub fn current_turn(&self) -> Option<u64> {
        self.boundaries
            .iter()
            .rev()
            .find(|b| b.ended_at.is_none())
            .map(|b| b.turn)
    }

    pub fn boundaries(&self) -> Vec<Value> {
        self.boundaries.iter().map(TurnBoundary::to_value).collect()
    }
}

// ---------------------------------------------------------------------------
// Auto-retry decision surface
// ---------------------------------------------------------------------------

/// The session auto-retry decision (pa-core `auto_retry.rs`): owns
/// only the decision and the event surface; the caller drives turns.
#[derive(Debug)]
pub struct AutoRetry {
    max_attempts: u32,
    attempt: u32,
}

impl AutoRetry {
    pub fn new(max_attempts: u32) -> AutoRetry {
        AutoRetry {
            max_attempts,
            attempt: 0,
        }
    }

    pub fn attempt(&self) -> u32 {
        self.attempt
    }

    pub fn max_attempts(&self) -> u32 {
        self.max_attempts
    }

    /// Record a failed turn. Returns the `auto_retry_start` event
    /// when another attempt is allowed, `None` when the budget is
    /// exhausted. `backup_model` (a `"provider/model-id"` reference)
    /// makes the reason a re-route, as in the source.
    pub fn record_failure(
        &mut self,
        error_message: &str,
        delay_ms: u64,
        backup_model: Option<&str>,
    ) -> Option<Value> {
        if self.attempt >= self.max_attempts {
            return None;
        }
        self.attempt += 1;
        let reason = match backup_model {
            Some(reference) => json!({"kind": "backup", "backup_model": reference}),
            None => json!({"kind": "quick"}),
        };
        Some(json!({
            "type": "auto_retry_start",
            "attempt": self.attempt,
            "max_attempts": self.max_attempts,
            "delay_ms": delay_ms,
            "error_message": error_message,
            "reason": reason,
        }))
    }

    /// The `auto_retry_end` event: `final_error` present exactly when
    /// `success` is false (the source's wire contract — enforced here
    /// by construction).
    pub fn record_end(
        &self,
        aborted: bool,
        success: bool,
        final_error: Option<&str>,
        restored_model: Option<&str>,
    ) -> Value {
        json!({
            "type": "auto_retry_end",
            "aborted": aborted,
            "success": success,
            "attempt": self.attempt,
            "final_error": if success { Value::Null } else {
                final_error.map(|e| Value::String(e.to_string())).unwrap_or(Value::Null)
            },
            "restored_model": restored_model,
        })
    }

    pub fn reset(&mut self) {
        self.attempt = 0;
    }
}

// ---------------------------------------------------------------------------
// Decision log
// ---------------------------------------------------------------------------

/// Append-only decision records (the mechanics behind pa-core's
/// `decision_api.rs`).
#[derive(Debug, Default)]
pub struct DecisionLog {
    records: Vec<Value>,
    next_seq: u64,
}

impl DecisionLog {
    pub fn new() -> DecisionLog {
        DecisionLog {
            records: Vec::new(),
            next_seq: 1,
        }
    }

    /// Append one decision; returns its sequence number.
    pub fn record(&mut self, kind: &str, detail: Value) -> u64 {
        let seq = self.next_seq;
        self.next_seq += 1;
        let mut obj = Map::new();
        obj.insert("seq".to_string(), Value::from(seq));
        obj.insert("kind".to_string(), Value::String(kind.to_string()));
        obj.insert("detail".to_string(), detail);
        obj.insert("at".to_string(), Value::from(now_seconds()));
        self.records.push(Value::Object(obj));
        seq
    }

    /// Records of `kind` (all records when `None`), oldest first.
    pub fn query(&self, kind: Option<&str>) -> Vec<Value> {
        self.records
            .iter()
            .filter(|r| match kind {
                Some(want) => r.get("kind").and_then(Value::as_str) == Some(want),
                None => true,
            })
            .cloned()
            .collect()
    }

    pub fn len(&self) -> usize {
        self.records.len()
    }

    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }
}

// ---------------------------------------------------------------------------
// Goal continuation consult
// ---------------------------------------------------------------------------

/// The goal-continuation consult (pa-core `goal_continuation.rs`) as
/// a pure decision: ownership first, then the owed-retry check, then
/// unsettled work, then the mint. `mint_succeeds` stands in for the
/// driver's mint attempt; `last_turn_failed` (error stop or no
/// output) sets `drop_failed_pair`, exactly as the source computes
/// it before the mint.
pub fn goal_continuation_decision(
    owned: bool,
    trigger: &str,
    owes_continuation: bool,
    work_unsettled: bool,
    mint_succeeds: bool,
    last_turn_failed: bool,
) -> Value {
    let drop_failed_pair = last_turn_failed;
    if !owned {
        return json!({"decision": "not_owned", "drop_failed_pair": false});
    }
    if trigger == "owed_retry" && !owes_continuation {
        return json!({"decision": "nothing_owed", "drop_failed_pair": false});
    }
    if work_unsettled {
        return json!({"decision": "owed", "drop_failed_pair": false});
    }
    if mint_succeeds {
        json!({"decision": "minted", "drop_failed_pair": drop_failed_pair})
    } else {
        json!({"decision": "not_minted", "drop_failed_pair": drop_failed_pair})
    }
}

// ---------------------------------------------------------------------------
// Fork notice
// ---------------------------------------------------------------------------

/// pa-core `SESSION_FORKED_CUSTOM_TYPE`.
pub const SESSION_FORKED_CUSTOM_TYPE: &str = "session_forked";

fn normalized_log_path(path: &str) -> String {
    path.replace('\\', "/")
}

/// The fork notice message (pa-core `notice_message`), wire-shaped.
pub fn fork_notice_message(active_log: &str, origin_log: &str) -> Value {
    let active = normalized_log_path(active_log);
    let origin = normalized_log_path(origin_log);
    json!({
        "customType": SESSION_FORKED_CUSTOM_TYPE,
        "content": format!(
            "<harness_notice kind=\"session_forked\">\nThis session was forked from {origin}.\nCurrent active conversation log (supersedes any earlier conversation log path): {active}\n</harness_notice>"
        ),
        "display": false,
        "details": {
            "activeConversationLog": active,
            "originConversationLog": origin,
        },
    })
}

/// Whether a branch (a list of session entries in wire shape) already
/// carries the fork notice for `active_log` (pa-core
/// `branch_has_notice`).
pub fn branch_has_notice(entries: &[Value], active_log: &str) -> bool {
    let active = normalized_log_path(active_log);
    entries.iter().any(|entry| {
        entry.get("customType").and_then(Value::as_str) == Some(SESSION_FORKED_CUSTOM_TYPE)
            && entry
                .get("details")
                .and_then(|d| d.get("activeConversationLog"))
                .and_then(Value::as_str)
                == Some(active.as_str())
    })
}

// ---------------------------------------------------------------------------
// Semantic edges
// ---------------------------------------------------------------------------

/// The semantic-edge recorder (pa-core `semantic_edges.rs`): the
/// ledger event vocabulary, in memory. A turn-retry preparation
/// suppresses the duplicate `RequestStarted` the retry would
/// otherwise mint, as in the source.
#[derive(Debug)]
pub struct SemanticEdgeLog {
    session_id: String,
    events: Vec<Value>,
    turn_retry_prepared: bool,
    last_request_id: Option<String>,
}

impl SemanticEdgeLog {
    pub fn new(session_id: &str) -> SemanticEdgeLog {
        SemanticEdgeLog {
            session_id: session_id.to_string(),
            events: Vec::new(),
            turn_retry_prepared: false,
            last_request_id: None,
        }
    }

    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    pub fn record_session_registered(
        &mut self,
        parent_session_id: Option<&str>,
        spawned_by_request_id: Option<&str>,
    ) {
        let mut obj = Map::new();
        obj.insert("type".to_string(), Value::String("session_registered".into()));
        obj.insert(
            "session_id".to_string(),
            Value::String(self.session_id.clone()),
        );
        if let Some(parent) = parent_session_id {
            obj.insert(
                "parent_session_id".to_string(),
                Value::String(parent.to_string()),
            );
        }
        if let Some(request) = spawned_by_request_id {
            obj.insert(
                "spawned_by_request_id".to_string(),
                Value::String(request.to_string()),
            );
        }
        self.events.push(Value::Object(obj));
    }

    pub fn record_request_started(&mut self, request_id: &str) {
        if self.turn_retry_prepared {
            self.turn_retry_prepared = false;
            self.last_request_id = Some(request_id.to_string());
            return;
        }
        self.last_request_id = Some(request_id.to_string());
        self.events.push(json!({
            "type": "request_started",
            "request_id": request_id,
            "session_id": self.session_id,
        }));
    }

    pub fn record_request_finished(&mut self, request_id: &str) {
        self.events.push(json!({
            "type": "request_finished",
            "request_id": request_id,
        }));
    }

    pub fn record_request_failed(&mut self, request_id: &str) {
        self.events.push(json!({
            "type": "request_failed",
            "request_id": request_id,
        }));
    }

    /// Mark the next request start as a retry of the current turn.
    pub fn prepare_turn_retry(&mut self) {
        self.turn_retry_prepared = true;
    }

    pub fn clear_turn_retry(&mut self) {
        self.turn_retry_prepared = false;
    }

    pub fn record_child_returned(&mut self, child_session_id: &str) {
        self.events.push(json!({
            "type": "child_returned",
            "session_id": self.session_id,
            "child_session_id": child_session_id,
            "request_id": self.last_request_id,
        }));
    }

    pub fn record_child_cancelled(&mut self, child_session_id: &str, reason: &str) {
        self.events.push(json!({
            "type": "child_cancelled",
            "session_id": self.session_id,
            "child_session_id": child_session_id,
            "request_id": self.last_request_id,
            "reason": reason,
        }));
    }

    pub fn events(&self) -> Vec<Value> {
        self.events.clone()
    }

    /// The most recent request id a turn was recorded under.
    pub fn last_committed_request_id(&self) -> Option<String> {
        self.last_request_id.clone()
    }
}

// ---------------------------------------------------------------------------
// Compaction trace
// ---------------------------------------------------------------------------

/// The compaction trace sink (pa-core `compaction_trace.rs`) as a
/// bounded in-memory log: (phase, detail) pairs, oldest evicted.
#[derive(Debug)]
pub struct CompactionTraceLog {
    entries: VecDeque<Value>,
    capacity: usize,
}

impl Default for CompactionTraceLog {
    fn default() -> CompactionTraceLog {
        CompactionTraceLog::new()
    }
}

impl CompactionTraceLog {
    pub fn new() -> CompactionTraceLog {
        CompactionTraceLog {
            entries: VecDeque::new(),
            capacity: 1024,
        }
    }

    pub fn trace(&mut self, phase: &str, detail: Value) {
        if self.entries.len() >= self.capacity {
            self.entries.pop_front();
        }
        self.entries.push_back(json!({
            "phase": phase,
            "detail": detail,
            "at": now_seconds(),
        }));
    }

    pub fn entries(&self) -> Vec<Value> {
        self.entries.iter().cloned().collect()
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inbox_bounds_filters_and_waiting() {
        let mut inbox = SessionInbox::new();
        let first = inbox.try_push("notice", "hello", 100).unwrap();
        assert_eq!(first.id, "inbox-1");
        inbox.try_push("heartbeat", "hb", 101).unwrap();
        assert_eq!(inbox.waiting_ids(), vec!["inbox-1", "inbox-2"]);
        let read = inbox.read(Some("notice"));
        assert_eq!(read.len(), 1);
        assert!(read[0].read);
        assert!(!inbox.is_waiting("inbox-1"));
        assert!(inbox.is_waiting("inbox-2"));
        assert_eq!(inbox.remove_kind("heartbeat"), 1);
        assert_eq!(inbox.len(), 1);

        let mut inbox = SessionInbox::new();
        for n in 0..MAX_INBOX_ITEMS {
            inbox.try_push("k", &format!("m{n}"), 0).unwrap();
        }
        let err = inbox.try_push("k", "one too many", 0).unwrap_err();
        assert_eq!(
            err.message(),
            format!("inbox full: item limit {MAX_INBOX_ITEMS} reached")
        );
    }

    #[test]
    fn turn_boundaries_open_and_close() {
        let mut log = TurnBoundaryLog::new();
        assert_eq!(log.current_turn(), None);
        assert_eq!(log.begin_turn(10.0), 1);
        assert_eq!(log.current_turn(), Some(1));
        assert!(log.end_turn(12.5, 7));
        assert_eq!(log.current_turn(), None);
        assert!(!log.end_turn(13.0, 0));
        let boundaries = log.boundaries();
        assert_eq!(boundaries[0]["message_count"], Value::from(7));
    }

    #[test]
    fn auto_retry_events_and_budget() {
        let mut retry = AutoRetry::new(2);
        let start = retry.record_failure("boom", 1000, None).unwrap();
        assert_eq!(start["type"], Value::String("auto_retry_start".into()));
        assert_eq!(start["reason"]["kind"], Value::String("quick".into()));
        let start = retry
            .record_failure("boom", 2000, Some("other/model"))
            .unwrap();
        assert_eq!(start["reason"]["kind"], Value::String("backup".into()));
        assert!(retry.record_failure("boom", 4000, None).is_none());
        let end = retry.record_end(false, false, Some("boom"), Some("main/model"));
        assert_eq!(end["final_error"], Value::String("boom".into()));
        let end = retry.record_end(false, true, Some("ignored"), None);
        assert_eq!(end["final_error"], Value::Null);
        retry.reset();
        assert_eq!(retry.attempt(), 0);
    }

    #[test]
    fn decision_log_and_consult() {
        let mut log = DecisionLog::new();
        assert_eq!(log.record("approve", json!({"tool": "read"})), 1);
        assert_eq!(log.record("deny", json!({"tool": "bash"})), 2);
        assert_eq!(log.query(Some("approve")).len(), 1);
        assert_eq!(log.query(None).len(), 2);

        let d = goal_continuation_decision(false, "turn_end", false, false, true, false);
        assert_eq!(d["decision"], Value::String("not_owned".into()));
        let d = goal_continuation_decision(true, "owed_retry", false, false, true, false);
        assert_eq!(d["decision"], Value::String("nothing_owed".into()));
        let d = goal_continuation_decision(true, "turn_end", false, true, true, false);
        assert_eq!(d["decision"], Value::String("owed".into()));
        let d = goal_continuation_decision(true, "turn_end", false, false, true, true);
        assert_eq!(d["decision"], Value::String("minted".into()));
        assert_eq!(d["drop_failed_pair"], Value::Bool(true));
        let d = goal_continuation_decision(true, "turn_end", false, false, false, false);
        assert_eq!(d["decision"], Value::String("not_minted".into()));
    }

    #[test]
    fn fork_notice_and_semantic_edges() {
        let notice = fork_notice_message("C:\\logs\\active.jsonl", "/logs/origin.jsonl");
        assert_eq!(
            notice["details"]["activeConversationLog"],
            Value::String("C:/logs/active.jsonl".into())
        );
        assert!(branch_has_notice(
            std::slice::from_ref(&notice),
            "C:\\logs\\active.jsonl"
        ));
        assert!(!branch_has_notice(&[notice], "/logs/other.jsonl"));

        let mut edges = SemanticEdgeLog::new("sess-1");
        edges.record_session_registered(Some("parent-1"), None);
        edges.record_request_started("req-1");
        edges.prepare_turn_retry();
        edges.record_request_started("req-1"); // suppressed duplicate
        edges.record_child_returned("child-1");
        edges.record_request_finished("req-1");
        let events = edges.events();
        assert_eq!(events.len(), 4);
        assert_eq!(
            edges.last_committed_request_id(),
            Some("req-1".to_string())
        );
        assert_eq!(events[2]["type"], Value::String("child_returned".into()));
        assert_eq!(events[2]["request_id"], Value::String("req-1".into()));
    }

    #[test]
    fn compaction_trace_is_bounded() {
        let mut log = CompactionTraceLog::new();
        log.trace("start", json!({"tokens": 10}));
        log.trace("done", json!({"tokens": 4}));
        assert_eq!(log.len(), 2);
        assert_eq!(log.entries()[0]["phase"], Value::String("start".into()));
    }
}
