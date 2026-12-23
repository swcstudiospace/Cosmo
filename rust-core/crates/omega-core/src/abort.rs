//! R3 streaming + abort (port matrix PA-4): prime-agent `pa-agent`'s
//! abort plumbing (`src/abort.rs` + `agent_loop/abort.rs`).
//!
//! The source is built on tokio watch channels; Omega Prime's core is
//! split-phase and synchronous, so the signal is an atomic flag the
//! host polls at the same await points the source races. The
//! semantics ported exactly:
//!
//! - the abort error message is `"Request was aborted"` everywhere;
//! - abort is idempotent and sticky;
//! - a post-turn operation that fails with the abort error while the
//!   signal is aborted settles as *aborted*, not as an error
//!   (`settlePostTurn`);
//! - message polling under an aborted signal yields nothing
//!   (`pollMessagesUnlessAborted`);
//! - an aborted run finalizes as an assistant message carrying the
//!   partial content, `stopReason: "aborted"` and the abort message
//!   (`createAbortedAssistantMessage`).

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use serde_json::{json, Value};

use crate::errors::CoreError;

/// The one abort error message (pa-agent `ABORT_ERROR_MESSAGE`).
pub const ABORT_ERROR_MESSAGE: &str = "Request was aborted";

/// Whether an error message is the abort error. The TS reference also
/// treats any error *named* `AbortError` as an abort; across this
/// binding the typed message is the single marker.
pub fn is_abort_error(message: &str) -> bool {
    message == ABORT_ERROR_MESSAGE
}

/// A cloneable abort signal (pa-agent `AbortSignal`/`AbortController`
/// collapsed into one handle: the core's hosts hold one object that
/// both raises and observes, like the Python fallback's flag).
#[derive(Debug, Clone, Default)]
pub struct AbortFlag {
    aborted: Arc<AtomicBool>,
}

impl AbortFlag {
    pub fn new() -> AbortFlag {
        AbortFlag {
            aborted: Arc::new(AtomicBool::new(false)),
        }
    }

    /// A signal that can never abort (pa-agent `AbortSignal::never` —
    /// a fresh, unraised flag the caller simply never raises).
    pub fn never() -> AbortFlag {
        AbortFlag::new()
    }

    /// Raise the signal. Idempotent.
    pub fn abort(&self) {
        self.aborted.store(true, Ordering::SeqCst);
    }

    pub fn is_aborted(&self) -> bool {
        self.aborted.load(Ordering::SeqCst)
    }

    /// pa-agent `throwIfAborted`: the abort error when raised.
    pub fn throw_if_aborted(&self) -> Result<(), CoreError> {
        if self.is_aborted() {
            Err(CoreError::Value(ABORT_ERROR_MESSAGE.to_string()))
        } else {
            Ok(())
        }
    }
}

/// The settled outcome of a post-turn operation (pa-agent
/// `PostTurnResult` + `settlePostTurn` classification).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PostTurnOutcome {
    Completed,
    Aborted,
    Error,
}

impl PostTurnOutcome {
    pub fn as_str(&self) -> &'static str {
        match self {
            PostTurnOutcome::Completed => "completed",
            PostTurnOutcome::Aborted => "aborted",
            PostTurnOutcome::Error => "error",
        }
    }
}

/// Classify a finished post-turn operation: an abort error raised
/// while the signal is aborted collapses to `Aborted`; any other
/// error propagates as `Error`; success is `Completed`.
pub fn settle_post_turn(error: Option<&str>, signal_aborted: bool) -> PostTurnOutcome {
    match error {
        None => PostTurnOutcome::Completed,
        Some(message) => {
            if signal_aborted && is_abort_error(message) {
                PostTurnOutcome::Aborted
            } else {
                PostTurnOutcome::Error
            }
        }
    }
}

/// pa-agent `pollMessagesUnlessAborted`: under an aborted signal the
/// poll yields nothing, without invoking the source.
pub fn poll_unless_aborted<T>(signal_aborted: bool, polled: Vec<T>) -> Vec<T> {
    if signal_aborted {
        Vec::new()
    } else {
        polled
    }
}

/// Build the finalized aborted assistant message (pa-agent
/// `createAbortedAssistantMessage`): the partial's content when one
/// exists (else one empty text block), identity fields from the
/// partial or the run's model defaults, zero usage when there is no
/// partial, `stopReason: "aborted"`, and the abort error message.
pub fn aborted_assistant_message(
    partial: Option<&Value>,
    api: &str,
    provider: &str,
    model: &str,
) -> Value {
    let pick = |key: &str, fallback: &str| -> Value {
        partial
            .and_then(|p| p.get(key))
            .cloned()
            .unwrap_or_else(|| Value::String(fallback.to_string()))
    };
    let content = partial
        .and_then(|p| p.get("content"))
        .cloned()
        .unwrap_or_else(|| json!([{"type": "text", "text": ""}]));
    let usage = partial
        .and_then(|p| p.get("usage"))
        .cloned()
        .unwrap_or_else(|| {
            json!({"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 0})
        });
    json!({
        "role": "assistant",
        "content": content,
        "api": pick("api", api),
        "provider": pick("provider", provider),
        "model": pick("model", model),
        "responseModel": Value::Null,
        "responseId": Value::Null,
        "diagnostics": Value::Null,
        "usage": usage,
        "stopReason": "aborted",
        "stopReasonRaw": Value::Null,
        "errorMessage": ABORT_ERROR_MESSAGE,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flag_is_sticky_and_idempotent() {
        let flag = AbortFlag::new();
        assert!(!flag.is_aborted());
        assert!(flag.throw_if_aborted().is_ok());
        flag.abort();
        flag.abort();
        assert!(flag.is_aborted());
        let err = flag.throw_if_aborted().unwrap_err();
        assert_eq!(err.message(), ABORT_ERROR_MESSAGE);
        let clone = flag.clone();
        assert!(clone.is_aborted());
    }

    #[test]
    fn settle_classification() {
        assert_eq!(settle_post_turn(None, false), PostTurnOutcome::Completed);
        assert_eq!(
            settle_post_turn(Some(ABORT_ERROR_MESSAGE), true),
            PostTurnOutcome::Aborted
        );
        assert_eq!(
            settle_post_turn(Some(ABORT_ERROR_MESSAGE), false),
            PostTurnOutcome::Error
        );
        assert_eq!(
            settle_post_turn(Some("boom"), true),
            PostTurnOutcome::Error
        );
        assert_eq!(
            poll_unless_aborted(true, vec![1, 2]),
            Vec::<i32>::new()
        );
        assert_eq!(poll_unless_aborted(false, vec![1, 2]), vec![1, 2]);
    }

    #[test]
    fn aborted_message_shape() {
        let message = aborted_assistant_message(None, "anthropic", "anthropic", "m1");
        assert_eq!(message["stopReason"], Value::String("aborted".into()));
        assert_eq!(
            message["errorMessage"],
            Value::String(ABORT_ERROR_MESSAGE.into())
        );
        assert_eq!(message["content"][0]["text"], Value::String(String::new()));
        assert_eq!(message["usage"]["totalTokens"], Value::from(0));
        let partial = json!({
            "content": [{"type": "text", "text": "half"}],
            "api": "openai", "provider": "openai", "model": "m2",
            "usage": {"input": 3, "output": 1, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 4}
        });
        let message = aborted_assistant_message(Some(&partial), "a", "p", "m");
        assert_eq!(message["content"][0]["text"], Value::String("half".into()));
        assert_eq!(message["model"], Value::String("m2".into()));
        assert_eq!(message["usage"]["totalTokens"], Value::from(4));
    }
}
