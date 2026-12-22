//! Omega Prime's Rust core: engine mechanics behind the PR #149
//! contract types.
//!
//! Pure Rust library with zero binding dependencies (Evot's
//! `evotengine` precedent): it compiles and passes its tests with
//! `cargo test` alone — no Python, no maturin. The only crate that
//! knows Python exists is `omega-core-py`, a thin PyO3 shim with no
//! business logic (pyo3-contract.md, architecture.md §4).

pub mod dispatch;
pub mod errors;
pub mod events;
pub mod live_steer;
pub mod loop_engine;
pub mod pause_gate;
pub mod primitives;
pub mod schema;
pub mod schema_validate;
pub mod scripted;
pub mod turn_cycle;
pub mod types;

pub use dispatch::{
    content_hash, join_additional_context, same_tool_schemas, validate_arguments, ArgSource,
    DispatchRound, Outcome, SettledResult, ToolCall,
};
pub use errors::CoreError;
pub use events::EventLog;
pub use live_steer::LiveSteerChannel;
pub use loop_engine::{Completion, Failure, FinishOutcome, ItemRunner, LoopEngine, ResumePlan};
pub use pause_gate::PauseGate;
pub use scripted::{ScriptStep, ScriptedModel};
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
            "compact": false,
            "primitives": true,
        },
        "scripted_model": true,
    })
}
