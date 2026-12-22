//! Omega Prime's Rust core: engine mechanics behind the PR #149
//! contract types.
//!
//! Pure Rust library with zero binding dependencies (Evot's
//! `evotengine` precedent): it compiles and passes its tests with
//! `cargo test` alone — no Python, no maturin. The only crate that
//! knows Python exists is `omega-core-py`, a thin PyO3 shim with no
//! business logic (pyo3-contract.md, architecture.md §4).

pub mod errors;
pub mod events;
pub mod loop_engine;
pub mod schema;
pub mod scripted;
pub mod types;

pub use errors::CoreError;
pub use events::EventLog;
pub use loop_engine::{Completion, Failure, FinishOutcome, ItemRunner, LoopEngine, ResumePlan};
pub use scripted::{ScriptStep, ScriptedModel};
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
            "dispatch": false,
            "events": true,
            "compact": false,
            "primitives": false,
        },
        "scripted_model": true,
    })
}
