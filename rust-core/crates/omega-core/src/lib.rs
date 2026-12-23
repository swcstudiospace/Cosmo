//! Omega Prime's Rust core: engine mechanics behind the PR #149
//! contract types.
//!
//! Pure Rust library with zero binding dependencies (Evot's
//! `evotengine` precedent): it compiles and passes its tests with
//! `cargo test` alone — no Python, no maturin. The only crate that
//! knows Python exists is `omega-core-py`, a thin PyO3 shim with no
//! business logic (pyo3-contract.md, architecture.md §4).

pub mod abort;
pub mod compact;
pub mod dispatch;
pub mod errors;
pub mod events;
pub mod live_steer;
pub mod loop_engine;
pub mod pause_gate;
pub mod primitives;
pub mod response;
pub mod retry;
pub mod schema;
pub mod schema_validate;
pub mod scripted;
pub mod session_engine;
pub mod speculation;
pub mod spill;
pub mod sse;
pub mod tool_registry;
pub mod turn_cycle;
pub mod types;

pub use abort::{
    aborted_assistant_message, is_abort_error, poll_unless_aborted, settle_post_turn, AbortFlag,
    PostTurnOutcome, ABORT_ERROR_MESSAGE,
};
pub use compact::{
    calculate_context_tokens, count_message_tokens, estimate_text_tokens,
    estimate_transcript_tokens, find_usage_anchor, has_context_token_usage, is_usage_anchor,
    prune_superseded, prune_useless, slice_to_budget, MessageTokenCache,
};
pub use dispatch::{
    content_hash, join_additional_context, same_tool_schemas, validate_arguments, ArgSource,
    DispatchRound, Outcome, SettledResult, ToolCall,
};
pub use errors::CoreError;
pub use events::EventLog;
pub use live_steer::LiveSteerChannel;
pub use loop_engine::{Completion, Failure, FinishOutcome, ItemRunner, LoopEngine, ResumePlan};
pub use pause_gate::PauseGate;
pub use response::{tool_result_message, validate_tool_pairing, ResponseAssembler};
pub use retry::{
    classify_provider_error, is_context_overflow, is_context_overflow_message,
    is_retryable_api_message, parse_retry_after_ms, should_retry, RetryPolicy,
};
pub use scripted::{ScriptStep, ScriptedModel};
pub use session_engine::{
    branch_has_notice, fork_notice_message, goal_continuation_decision, AutoRetry,
    CompactionTraceLog, DecisionLog, SemanticEdgeLog, SessionInbox, TurnBoundaryLog,
};
pub use speculation::{OutputBudget, SpeculativeEntry, SpeculativeLedger};
pub use spill::{Spill, SpillRef, MAX_TOOL_RESULT_BYTES};
pub use sse::{ServerSentEvent, SseDecoder};
pub use tool_registry::{
    cap_tool_result_content, normalize_aliases, resolve_tool_refs, truncate_error,
    truncate_tool_text, ToolDefinition, ToolRegistry,
};
pub use turn_cycle::{Action, BoundaryDecision, Phase, TurnCycle};
pub use types::{
    AgentEvent, PromptItem, PromptKind, PromptStatus, RunState, StreamDelta, CONTRACT_VERSION,
};

/// Core crate version (the shim reports this as `core_version()`).
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// The capability document the binding serves as `capabilities()`.
/// Subsystems flip independently as later waves land them; a `false`
/// subsystem is served by the pure-Python fallback, never half-bound.
pub fn capabilities() -> serde_json::Value {
    serde_json::json!({
        "contract_version": CONTRACT_VERSION,
        "subsystems": {
            "loop_engine": true,
            "dispatch": true,
            "events": true,
            "compact": true,
            "primitives": true,
            "speculation": true,
        },
        "scripted_model": true,
    })
}
