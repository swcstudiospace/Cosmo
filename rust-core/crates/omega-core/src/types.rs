//! Contract types mirroring the landed Python contract (PR #149).
//!
//! Discipline follows prime-agent's `pa-types` pattern (port matrix PA-1):
//! every type both sides of the binding speak lives in this one module, with
//! the same names, field names, state names and event kinds as the Python
//! definitions in `omega_prime/agent/conversation_loop.py`. Python is
//! canonical (pyo3-contract.md C-2): the golden-schema test diffs these
//! mirrors against the Python export and drift fails the build.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

/// Version of the binding contract. Must match
/// `omega_prime.native.CONTRACT_VERSION`; a mismatch is refused
/// fail-closed to the pure-Python fallback.
pub const CONTRACT_VERSION: &str = "1.0";

/// Lifecycle of one run. Mirrors `RunState` (a Python `StrEnum`);
/// `FINISHED` and `FAILED` are terminal.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RunState {
    Idle,
    Running,
    Paused,
    Finished,
    Failed,
}

impl RunState {
    pub fn as_str(&self) -> &'static str {
        match self {
            RunState::Idle => "idle",
            RunState::Running => "running",
            RunState::Paused => "paused",
            RunState::Finished => "finished",
            RunState::Failed => "failed",
        }
    }

    pub fn is_terminal(&self) -> bool {
        matches!(self, RunState::Finished | RunState::Failed)
    }

    /// All values, in Python declaration order (schema export).
    pub fn values() -> [&'static str; 5] {
        ["idle", "running", "paused", "finished", "failed"]
    }
}

/// Status of one queued/active item. Mirrors `PromptStatus`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PromptStatus {
    Queued,
    Active,
    Done,
    Cancelled,
    Failed,
}

impl PromptStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            PromptStatus::Queued => "queued",
            PromptStatus::Active => "active",
            PromptStatus::Done => "done",
            PromptStatus::Cancelled => "cancelled",
            PromptStatus::Failed => "failed",
        }
    }

    /// All values, in Python declaration order (schema export).
    pub fn values() -> [&'static str; 5] {
        ["queued", "active", "done", "cancelled", "failed"]
    }
}

/// Whether an item is a new turn of work or a mid-run correction.
/// Mirrors the `kind` string field on Python's `PromptItem`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PromptKind {
    Prompt,
    Steer,
}

impl PromptKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            PromptKind::Prompt => "prompt",
            PromptKind::Steer => "steer",
        }
    }

    pub fn parse(raw: &str) -> Option<PromptKind> {
        match raw {
            "prompt" => Some(PromptKind::Prompt),
            "steer" => Some(PromptKind::Steer),
            _ => None,
        }
    }
}

/// One unit of work in the prompt queue. Mirrors the `PromptItem`
/// dataclass field-for-field (serde names are the Python field names).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PromptItem {
    pub text: String,
    pub kind: PromptKind,
    pub item_id: String,
    pub status: PromptStatus,
    #[serde(default)]
    pub result: Option<Value>,
    #[serde(default)]
    pub error: Option<String>,
    pub submitted_at: f64,
    pub origin: String,
}

impl PromptItem {
    pub fn new(text: String, kind: PromptKind, item_id: String, origin: String) -> PromptItem {
        PromptItem {
            text,
            kind,
            item_id,
            status: PromptStatus::Queued,
            result: None,
            error: None,
            submitted_at: now_seconds(),
            origin,
        }
    }
}

/// One entry on a run's event stream. Mirrors the `AgentEvent` dataclass.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AgentEvent {
    pub kind: String,
    pub run_id: String,
    #[serde(default)]
    pub detail: Map<String, Value>,
    pub at: f64,
}

impl AgentEvent {
    pub fn new(kind: &str, run_id: &str, detail: Map<String, Value>) -> AgentEvent {
        AgentEvent {
            kind: kind.to_string(),
            run_id: run_id.to_string(),
            detail,
            at: now_seconds(),
        }
    }
}

/// An incremental piece of streamed model output. Mirrors `StreamDelta`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StreamDelta {
    pub text: String,
    #[serde(default)]
    pub index: u64,
    #[serde(default)]
    pub r#final: bool,
}

/// The event-kind vocabulary both engines emit, with the detail keys each
/// kind carries (in emission order). Mirrors the table declared in
/// `omega_prime/native/schema.py`; the golden-schema test diffs the two.
pub const EVENT_VOCABULARY: [(&str, &[&str]); 8] = [
    ("prompt_queued", &["item_id", "prompt_kind"]),
    ("prompt_started", &["item_id", "prompt_kind"]),
    ("prompt_done", &["item_id"]),
    ("prompt_failed", &["item_id", "error"]),
    ("prompt_cancelled", &["item_id", "error"]),
    ("run_paused", &[]),
    ("run_resumed", &[]),
    ("run_finished", &["reason", "cancelled"]),
];

/// Seconds since the Unix epoch, matching Python's `time.time()`.
pub fn now_seconds() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

use std::sync::atomic::{AtomicU64, Ordering};

static ID_COUNTER: AtomicU64 = AtomicU64::new(0);

/// Generate an item/run id in the Python shape: 12 lowercase hex chars
/// (the Python side truncates a uuid4 hex string to 12). Uniqueness comes
/// from a process-wide counter mixed with the current time; the value is
/// an identifier, not a credential.
pub fn new_hex_id() -> String {
    let n = ID_COUNTER.fetch_add(1, Ordering::Relaxed);
    let t = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0);
    let mixed = t ^ (n.wrapping_mul(0x9E37_79B9_7F4A_7C15));
    format!("{:012x}", mixed & 0xFFFF_FFFF_FFFF)
}
