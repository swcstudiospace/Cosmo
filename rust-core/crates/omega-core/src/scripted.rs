//! PA-5 — the scripted-model test seam (prime-agent's `scripted.rs`
//! pattern): a deterministic model driver for the conformance suite.
//!
//! A script is data, so the *same* script drives the Rust engine here
//! and the pure-Python fallback in `omega_prime/native/fallback.py`;
//! both produce byte-identical outcomes for the conformance diff
//! (pyo3-contract.md §7). Present in release builds, inert unless
//! constructed.
//!
//! Script step vocabulary (JSON):
//! - `{"do": "upper"}` — answer with the item text uppercased;
//! - `{"do": "identity"}` — answer with the item text unchanged;
//! - `{"do": "return", "value": <any>}` — answer with `value`;
//! - `{"do": "fail", "type": "RuntimeError", "message": "..."}` — fail
//!   with the error string `"<type>: <message>"`, exactly the shape the
//!   Python handle records for a raised exception.

use std::collections::VecDeque;

use serde::Deserialize;
use serde_json::Value;

use crate::types::PromptItem;

#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(tag = "do", rename_all = "lowercase")]
pub enum ScriptStep {
    Upper,
    Identity,
    Return { value: Value },
    Fail {
        #[serde(rename = "type")]
        error_type: String,
        message: String,
    },
}

#[derive(Debug, Clone, Default)]
pub struct ScriptedModel {
    steps: VecDeque<ScriptStep>,
    seen: Vec<String>,
}

impl ScriptedModel {
    pub fn new(steps: Vec<ScriptStep>) -> ScriptedModel {
        ScriptedModel {
            steps: steps.into(),
            seen: Vec::new(),
        }
    }

    pub fn from_json(script: &Value) -> Result<ScriptedModel, String> {
        let steps: Vec<ScriptStep> = serde_json::from_value(script.clone())
            .map_err(|e| format!("invalid script: {e}"))?;
        Ok(ScriptedModel::new(steps))
    }

    /// The item texts this model was called with, in call order.
    pub fn seen(&self) -> &[String] {
        &self.seen
    }

    pub fn remaining(&self) -> usize {
        self.steps.len()
    }

    /// Run one item through the script. The error string for a `fail`
    /// step is the fully formatted `"<type>: <message>"`, matching the
    /// Python handle's `f"{type(exc).__name__}: {exc}"` recording.
    pub fn run(&mut self, item: &PromptItem) -> Result<Value, String> {
        self.seen.push(item.text.clone());
        match self.steps.pop_front() {
            Some(ScriptStep::Upper) => Ok(Value::String(item.text.to_uppercase())),
            Some(ScriptStep::Identity) => Ok(Value::String(item.text.clone())),
            Some(ScriptStep::Return { value }) => Ok(value),
            Some(ScriptStep::Fail {
                error_type,
                message,
            }) => Err(format!("{error_type}: {message}")),
            None => Err("RuntimeError: scripted model exhausted".to_string()),
        }
    }
}
