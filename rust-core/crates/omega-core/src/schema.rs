//! The Rust side of the golden-schema contract.
//!
//! `contract_schema()` describes the mirror types in `types.rs` in the
//! same document shape `omega_prime/native/schema.py` exports from the
//! canonical Python definitions. The committed golden file
//! (`omega_prime/native/contract_schema.golden.json`) is diffed against
//! both exports by `omega_prime/tests/test_native_contract_schema.py`;
//! drift on either side fails the build (pyo3-contract.md C-2).
//!
//! `optional` means the Python field's type admits `None` or its default
//! is `None` — the same rule the Python export applies.

use serde_json::{json, Map, Value};

use crate::types::{PromptStatus, RunState, CONTRACT_VERSION, EVENT_VOCABULARY};

fn field(name: &str, ty: &str) -> Value {
    json!({"name": name, "type": ty})
}

fn optional_field(name: &str, ty: &str) -> Value {
    json!({"name": name, "type": ty, "optional": true})
}

fn enum_type(values: &[&str]) -> Value {
    json!({"kind": "enum", "values": values})
}

fn dataclass(fields: Vec<Value>) -> Value {
    json!({"kind": "dataclass", "fields": fields})
}

pub fn contract_schema() -> Value {
    let mut events = Map::new();
    for (kind, keys) in EVENT_VOCABULARY {
        events.insert(kind.to_string(), json!(keys));
    }
    json!({
        "contract_version": CONTRACT_VERSION,
        "types": {
            "RunState": enum_type(&RunState::values()),
            "PromptStatus": enum_type(&PromptStatus::values()),
            "PromptItem": dataclass(vec![
                field("text", "string"),
                field("kind", "string"),
                field("item_id", "string"),
                field("status", "PromptStatus"),
                optional_field("result", "any"),
                optional_field("error", "string"),
                field("submitted_at", "number"),
                field("origin", "string"),
            ]),
            "AgentEvent": dataclass(vec![
                field("kind", "string"),
                field("run_id", "string"),
                field("detail", "object"),
                field("at", "number"),
            ]),
            "StreamDelta": dataclass(vec![
                field("text", "string"),
                field("index", "integer"),
                field("final", "boolean"),
            ]),
        },
        "events": events,
    })
}
