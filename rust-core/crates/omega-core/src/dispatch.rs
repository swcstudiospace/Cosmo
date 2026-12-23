//! O-4 (oh-my-pi `wire-tools.ts`, `tool-arguments.ts`, `tool-context.ts`)
//! — R2 tool-dispatch mechanics: argument validation against schema,
//! parallel fan-out bookkeeping, per-call timeout/abort, and result
//! assembly in call order.
//!
//! Execution itself is **not** here: the core is mechanics only
//! (pyo3-contract.md §4). The host validates a round, takes batches of
//! call ids up to the parallelism bound, executes them through the
//! HostBridge (Python decides policy and runs the tool), and settles
//! each call with its result and elapsed time. The split-phase shape
//! matches `loop_engine.rs`: no locks are held across host work, and
//! every rule below is identical in the pure-Python fallback.
//!
//! Validation semantics port oh-my-pi's `validateAgentToolArguments`:
//!
//! - A **strict** tool gets its validated arguments or the error.
//! - A **lenient** tool keeps unknown root keys its closed schema
//!   would reject, and on a schema mismatch receives its raw arguments
//!   — minus the internal `__parseError`/`__rawJson` sentinels, which
//!   are stripped on every path.
//! - Malformed JSON from a provider stream is never lenient: arguments
//!   carrying `__parseError` from a `parsed` source are refused
//!   outright. From a `payload` source those keys are forged, so they
//!   are only stripped.

use serde::Serialize;
use serde_json::{Map, Value};

use crate::errors::CoreError;
use crate::schema_validate;

const PARSE_ERROR_KEY: &str = "__parseError";
const RAW_JSON_KEY: &str = "__rawJson";

/// Where a call's arguments came from (oh-my-pi's `ToolArgumentSource`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ArgSource {
    /// A provider stream parsed the arguments; `__parseError` is a
    /// genuine parse-failure sentinel.
    Parsed,
    /// The arguments are a payload the model wrote; sentinel keys are
    /// forged and only stripped.
    Payload,
}

impl ArgSource {
    pub fn as_str(&self) -> &'static str {
        match self {
            ArgSource::Parsed => "parsed",
            ArgSource::Payload => "payload",
        }
    }

    pub fn parse(raw: &str) -> Option<ArgSource> {
        match raw {
            "parsed" => Some(ArgSource::Parsed),
            "payload" => Some(ArgSource::Payload),
            _ => None,
        }
    }
}

/// One tool call in a dispatch round.
#[derive(Debug, Clone, PartialEq)]
pub struct ToolCall {
    pub call_id: String,
    pub name: String,
    pub arguments: Value,
    /// The tool's parameter schema (JSON Schema subset).
    pub schema: Value,
    pub lenient: bool,
    pub source: ArgSource,
}

/// How a call ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Outcome {
    Ok,
    Error,
    Timeout,
    Aborted,
    Invalid,
}

impl Outcome {
    pub fn as_str(&self) -> &'static str {
        match self {
            Outcome::Ok => "ok",
            Outcome::Error => "error",
            Outcome::Timeout => "timeout",
            Outcome::Aborted => "aborted",
            Outcome::Invalid => "invalid",
        }
    }
}

/// One settled call, in the shape `assemble` returns.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct SettledResult {
    pub call_id: String,
    pub name: String,
    pub outcome: Outcome,
    pub result: Option<Value>,
    pub error: Option<String>,
    pub elapsed_ms: u64,
}

fn strip_sentinels(args: &Value) -> Value {
    let Some(map) = args.as_object() else {
        return args.clone();
    };
    if !map.contains_key(PARSE_ERROR_KEY) && !map.contains_key(RAW_JSON_KEY) {
        return args.clone();
    }
    let mut cleaned: Map<String, Value> = map.clone();
    cleaned.remove(PARSE_ERROR_KEY);
    cleaned.remove(RAW_JSON_KEY);
    Value::Object(cleaned)
}

/// Validate one call's arguments (oh-my-pi's
/// `validateAgentToolArguments`). Returns the arguments the tool may
/// receive, or the refusal.
pub fn validate_arguments(
    schema: &Value,
    args: &Value,
    lenient: bool,
    source: ArgSource,
) -> Result<Value, String> {
    if source == ArgSource::Parsed {
        if let Some(map) = args.as_object() {
            if let Some(parse_error) = map.get(PARSE_ERROR_KEY) {
                let detail = parse_error.as_str().unwrap_or("unknown parse error");
                return Err(format!("malformed tool arguments: {detail}"));
            }
        }
    }
    match schema_validate::validate(schema, args, lenient) {
        Ok(()) => Ok(strip_sentinels(args)),
        Err(error) => {
            if !lenient {
                return Err(error);
            }
            // Lenient failure path: raw arguments, minus the sentinels.
            Ok(strip_sentinels(args))
        }
    }
}

/// Canonical JSON: object keys sorted, compact separators. Two values
/// with equal canonical bytes are the same value on the wire.
pub fn canonical_json(value: &Value) -> String {
    let mut out = String::new();
    write_canonical(value, &mut out);
    out
}

fn write_canonical(value: &Value, out: &mut String) {
    match value {
        Value::Object(map) => {
            let mut keys: Vec<&String> = map.keys().collect();
            keys.sort();
            out.push('{');
            for (index, key) in keys.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                out.push_str(&serde_json::to_string(key).unwrap_or_default());
                out.push(':');
                write_canonical(&map[*key], out);
            }
            out.push('}');
        }
        Value::Array(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_canonical(item, out);
            }
            out.push(']');
        }
        other => out.push_str(&serde_json::to_string(other).unwrap_or_default()),
    }
}

/// Content identity of a committed tool head (oh-my-pi's
/// `wireToolsHash`): equal hashes, equal canonical bytes. FNV-1a over
/// the canonical JSON, rendered base-36 like the source's
/// `Bun.hash(...).toString(36)` shape (the hash function is Omega
/// Prime's own; the *contract* — identity by content — is the port).
pub fn content_hash(value: &Value) -> String {
    let bytes = canonical_json(value).into_bytes();
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    to_base36(hash)
}

fn to_base36(mut n: u64) -> String {
    if n == 0 {
        return "0".to_string();
    }
    let mut digits = Vec::new();
    while n > 0 {
        let digit = (n % 36) as u8;
        digits.push(if digit < 10 {
            b'0' + digit
        } else {
            b'a' + (digit - 10)
        });
        n /= 36;
    }
    digits.reverse();
    String::from_utf8(digits).unwrap_or_default()
}

/// Whether two tool lists match in everything but descriptions —
/// names, schemas, strictness, loading, and wire format (oh-my-pi's
/// `sameToolSchemas`).
pub fn same_tool_schemas(left: &Value, right: &Value) -> bool {
    let (Some(left), Some(right)) = (left.as_array(), right.as_array()) else {
        return false;
    };
    if left.len() != right.len() {
        return false;
    }
    const KEYS: [&str; 7] = [
        "name",
        "strict",
        "deferLoading",
        "native",
        "customFormat",
        "customWireName",
        "parameters",
    ];
    left.iter().zip(right.iter()).all(|(a, b)| {
        KEYS.iter()
            .all(|key| a.get(*key).cloned().unwrap_or(Value::Null) == b.get(*key).cloned().unwrap_or(Value::Null))
    })
}

/// True for a passive-context value worth delivering (oh-my-pi's
/// `isNonBlankContext`): a string with non-whitespace content.
pub fn is_non_blank_context(value: &Value) -> bool {
    value.as_str().is_some_and(|s| !s.trim().is_empty())
}

/// Join passive context values in order, dropping blanks and repeats
/// of an earlier value (compared trimmed; the first original is kept).
/// `None` when nothing remains (oh-my-pi's `joinAdditionalContext`).
pub fn join_additional_context(values: &[Value]) -> Option<String> {
    let mut seen: Vec<String> = Vec::new();
    let mut kept: Vec<&str> = Vec::new();
    for value in values {
        let Some(text) = value.as_str() else {
            continue;
        };
        if text.trim().is_empty() {
            continue;
        }
        let key = text.trim().to_string();
        if seen.contains(&key) {
            continue;
        }
        seen.push(key);
        kept.push(text);
    }
    if kept.is_empty() {
        None
    } else {
        Some(kept.join("\n\n"))
    }
}

struct CallState {
    call: ToolCall,
    verdict: Option<Result<Value, String>>,
    dispatched: bool,
    settled: Option<SettledResult>,
}

/// One round of tool calls: validate, fan out under a parallelism
/// bound, settle, assemble in call order.
pub struct DispatchRound {
    calls: Vec<CallState>,
    max_parallel: usize,
    timeout_ms: Option<u64>,
}

impl DispatchRound {
    pub fn new(
        calls: Vec<ToolCall>,
        max_parallel: usize,
        timeout_ms: Option<u64>,
    ) -> Result<DispatchRound, CoreError> {
        if max_parallel < 1 {
            return Err(CoreError::Value(
                "max_parallel must be a positive int".to_string(),
            ));
        }
        for (index, call) in calls.iter().enumerate() {
            if calls[..index].iter().any(|c| c.call_id == call.call_id) {
                return Err(CoreError::Value(format!(
                    "duplicate call_id: '{}'",
                    call.call_id
                )));
            }
        }
        Ok(DispatchRound {
            calls: calls
                .into_iter()
                .map(|call| CallState {
                    call,
                    verdict: None,
                    dispatched: false,
                    settled: None,
                })
                .collect(),
            max_parallel,
            timeout_ms,
        })
    }

    fn position(&self, call_id: &str) -> Option<usize> {
        self.calls.iter().position(|c| c.call.call_id == call_id)
    }

    /// Validate every call. Invalid calls settle immediately with the
    /// `invalid` outcome; valid calls keep the arguments the tool may
    /// receive. Idempotent: later calls return the recorded verdicts.
    pub fn validate_all(&mut self) -> Vec<(String, Result<Value, String>)> {
        let mut out = Vec::new();
        for index in 0..self.calls.len() {
            if self.calls[index].verdict.is_none() {
                let state = &self.calls[index];
                let verdict = validate_arguments(
                    &state.call.schema,
                    &state.call.arguments,
                    state.call.lenient,
                    state.call.source,
                );
                self.calls[index].verdict = Some(verdict);
                if let Some(Err(error)) = &self.calls[index].verdict {
                    let error = error.clone();
                    let state = &mut self.calls[index];
                    state.settled = Some(SettledResult {
                        call_id: state.call.call_id.clone(),
                        name: state.call.name.clone(),
                        outcome: Outcome::Invalid,
                        result: None,
                        error: Some(error),
                        elapsed_ms: 0,
                    });
                }
            }
            let state = &self.calls[index];
            out.push((
                state.call.call_id.clone(),
                state.verdict.clone().expect("verdict recorded"),
            ));
        }
        out
    }

    /// The validated arguments for one call, once validated.
    pub fn validated_args(&self, call_id: &str) -> Option<Value> {
        let state = &self.calls[self.position(call_id)?];
        match &state.verdict {
            Some(Ok(args)) => Some(args.clone()),
            _ => None,
        }
    }

    /// Calls currently dispatched but not settled.
    pub fn in_flight(&self) -> usize {
        self.calls
            .iter()
            .filter(|c| c.dispatched && c.settled.is_none())
            .count()
    }

    /// Validated calls not yet dispatched or settled.
    pub fn pending_count(&self) -> usize {
        self.calls
            .iter()
            .filter(|c| {
                matches!(c.verdict, Some(Ok(_))) && !c.dispatched && c.settled.is_none()
            })
            .count()
    }

    /// Take the next batch of call ids to execute, in call order,
    /// filling the parallelism bound around what is already in flight.
    pub fn next_batch(&mut self) -> Vec<String> {
        let mut slots = self.max_parallel.saturating_sub(self.in_flight());
        let mut out = Vec::new();
        for state in &mut self.calls {
            if slots == 0 {
                break;
            }
            if matches!(state.verdict, Some(Ok(_)))
                && !state.dispatched
                && state.settled.is_none()
            {
                state.dispatched = true;
                out.push(state.call.call_id.clone());
                slots -= 1;
            }
        }
        out
    }

    /// Settle a dispatched call with a successful result.
    pub fn settle(
        &mut self,
        call_id: &str,
        result: Value,
        elapsed_ms: u64,
    ) -> Result<SettledResult, CoreError> {
        self.settle_inner(call_id, Outcome::Ok, Some(result), None, elapsed_ms)
    }

    /// Settle a dispatched call with an execution error.
    pub fn fail(
        &mut self,
        call_id: &str,
        error: String,
        elapsed_ms: u64,
    ) -> Result<SettledResult, CoreError> {
        self.settle_inner(call_id, Outcome::Error, None, Some(error), elapsed_ms)
    }

    fn settle_inner(
        &mut self,
        call_id: &str,
        outcome: Outcome,
        result: Option<Value>,
        error: Option<String>,
        elapsed_ms: u64,
    ) -> Result<SettledResult, CoreError> {
        let Some(index) = self.position(call_id) else {
            return Err(CoreError::Value(format!("unknown call_id: '{call_id}'")));
        };
        let state = &mut self.calls[index];
        match &state.verdict {
            None => {
                return Err(CoreError::Runtime(format!(
                    "call '{call_id}' has not been validated"
                )))
            }
            Some(Err(_)) => {
                return Err(CoreError::Runtime(format!(
                    "call '{call_id}' is invalid and cannot settle"
                )))
            }
            Some(Ok(_)) => {}
        }
        if state.settled.is_some() {
            return Err(CoreError::Runtime(format!(
                "call '{call_id}' is already settled"
            )));
        }
        if !state.dispatched {
            return Err(CoreError::Runtime(format!(
                "call '{call_id}' has not been dispatched"
            )));
        }
        // The per-call timeout wins over the reported outcome: a call
        // that overran its bound is recorded as a timeout and its late
        // result is discarded.
        let (outcome, result, error) = match self.timeout_ms {
            Some(limit) if elapsed_ms > limit => (
                Outcome::Timeout,
                None,
                Some(format!(
                    "tool call timed out after {limit} ms (took {elapsed_ms} ms)"
                )),
            ),
            _ => (outcome, result, error),
        };
        let settled = SettledResult {
            call_id: state.call.call_id.clone(),
            name: state.call.name.clone(),
            outcome,
            result,
            error,
            elapsed_ms,
        };
        state.settled = Some(settled.clone());
        Ok(settled)
    }

    /// Abort one validated, unsettled call (dispatched or not): it will
    /// never execute (or its late outcome is discarded). Returns
    /// `false` when the call cannot be aborted.
    pub fn abort(&mut self, call_id: &str, reason: &str) -> bool {
        let Some(index) = self.position(call_id) else {
            return false;
        };
        let state = &mut self.calls[index];
        if !matches!(state.verdict, Some(Ok(_))) || state.settled.is_some() {
            return false;
        }
        state.settled = Some(SettledResult {
            call_id: state.call.call_id.clone(),
            name: state.call.name.clone(),
            outcome: Outcome::Aborted,
            result: None,
            error: Some(reason.to_string()),
            elapsed_ms: 0,
        });
        true
    }

    /// Abort every abortable call. Returns how many were aborted.
    pub fn abort_all(&mut self, reason: &str) -> usize {
        let ids: Vec<String> = self
            .calls
            .iter()
            .filter(|c| matches!(c.verdict, Some(Ok(_))) && c.settled.is_none())
            .map(|c| c.call.call_id.clone())
            .collect();
        let mut count = 0;
        for id in ids {
            if self.abort(&id, reason) {
                count += 1;
            }
        }
        count
    }

    /// True when every call has settled (validation settles invalid
    /// calls, so `validate_all` must have run).
    pub fn is_complete(&self) -> bool {
        self.calls.iter().all(|c| c.settled.is_some())
    }

    /// All results in the round's original call order. Refused until
    /// the round is complete.
    pub fn assemble(&self) -> Result<Vec<SettledResult>, CoreError> {
        if !self.is_complete() {
            return Err(CoreError::Runtime(
                "dispatch round is not complete".to_string(),
            ));
        }
        Ok(self
            .calls
            .iter()
            .map(|c| c.settled.clone().expect("complete checked"))
            .collect())
    }

    /// Round bookkeeping: counts by outcome plus elapsed total.
    pub fn summary(&self) -> Value {
        let mut counts = (0u64, 0u64, 0u64, 0u64, 0u64);
        let mut settled = 0u64;
        let mut total_elapsed = 0u64;
        for state in &self.calls {
            if let Some(result) = &state.settled {
                settled += 1;
                total_elapsed += result.elapsed_ms;
                match result.outcome {
                    Outcome::Ok => counts.0 += 1,
                    Outcome::Error => counts.1 += 1,
                    Outcome::Timeout => counts.2 += 1,
                    Outcome::Aborted => counts.3 += 1,
                    Outcome::Invalid => counts.4 += 1,
                }
            }
        }
        serde_json::json!({
            "total": self.calls.len(),
            "settled": settled,
            "ok": counts.0,
            "error": counts.1,
            "timeout": counts.2,
            "aborted": counts.3,
            "invalid": counts.4,
            "total_elapsed_ms": total_elapsed,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn call(id: &str, args: Value, lenient: bool) -> ToolCall {
        ToolCall {
            call_id: id.to_string(),
            name: "read_file".to_string(),
            arguments: args,
            schema: json!({"type": "object", "required": ["path"],
                           "additionalProperties": false,
                           "properties": {"path": {"type": "string"}}}),
            lenient,
            source: ArgSource::Parsed,
        }
    }

    #[test]
    fn strict_validation_refuses_and_settles_invalid() {
        let mut round = DispatchRound::new(
            vec![call("c1", json!({}), false), call("c2", json!({"path": "x"}), false)],
            2,
            None,
        )
        .unwrap();
        let verdicts = round.validate_all();
        assert!(verdicts[0].1.is_err());
        assert!(verdicts[1].1.is_ok());
        assert_eq!(round.pending_count(), 1);
        assert_eq!(round.next_batch(), vec!["c2".to_string()]);
        round.settle("c2", json!("contents"), 5).unwrap();
        let results = round.assemble().unwrap();
        assert_eq!(results[0].outcome, Outcome::Invalid);
        assert_eq!(results[1].outcome, Outcome::Ok);
    }

    #[test]
    fn lenient_keeps_unknown_keys_and_strips_sentinels() {
        let args = json!({"path": "x", "extra": 1, "__rawJson": "{...}"});
        let out = validate_arguments(
            &call("c", args.clone(), true).schema,
            &args,
            true,
            ArgSource::Payload,
        )
        .unwrap();
        assert_eq!(out, json!({"path": "x", "extra": 1}));
    }

    #[test]
    fn parsed_parse_error_is_never_lenient() {
        let args = json!({"__parseError": "unexpected token"});
        let err = validate_arguments(
            &call("c", args.clone(), true).schema,
            &args,
            true,
            ArgSource::Parsed,
        )
        .unwrap_err();
        assert_eq!(err, "malformed tool arguments: unexpected token");
    }

    #[test]
    fn fan_out_respects_the_parallel_bound() {
        let calls: Vec<ToolCall> = (0..5)
            .map(|i| call(&format!("c{i}"), json!({"path": "x"}), false))
            .collect();
        let mut round = DispatchRound::new(calls, 2, None).unwrap();
        round.validate_all();
        assert_eq!(round.next_batch().len(), 2);
        assert_eq!(round.next_batch().len(), 0, "bound is full");
        round.settle("c0", json!(1), 1).unwrap();
        assert_eq!(round.next_batch(), vec!["c2".to_string()]);
    }

    #[test]
    fn timeout_discards_the_late_result() {
        let mut round =
            DispatchRound::new(vec![call("c1", json!({"path": "x"}), false)], 1, Some(100))
                .unwrap();
        round.validate_all();
        round.next_batch();
        let settled = round.settle("c1", json!("late"), 250).unwrap();
        assert_eq!(settled.outcome, Outcome::Timeout);
        assert_eq!(settled.result, None);
    }

    #[test]
    fn abort_and_summary() {
        let mut round = DispatchRound::new(
            vec![
                call("c1", json!({"path": "x"}), false),
                call("c2", json!({"path": "y"}), false),
            ],
            2,
            None,
        )
        .unwrap();
        round.validate_all();
        assert!(round.abort("c2", "run finished"));
        assert!(!round.abort("c2", "again"));
        round.next_batch();
        round.settle("c1", json!("ok"), 7).unwrap();
        let summary = round.summary();
        assert_eq!(summary["ok"], 1);
        assert_eq!(summary["aborted"], 1);
        assert_eq!(summary["total_elapsed_ms"], 7);
    }

    #[test]
    fn wire_helpers() {
        let a = json!([{"name": "read", "parameters": {"type": "object"}, "description": "one"}]);
        let b = json!([{"name": "read", "parameters": {"type": "object"}, "description": "two"}]);
        assert!(same_tool_schemas(&a, &b), "descriptions are ignored");
        let c = json!([{"name": "read", "parameters": {"type": "array"}}]);
        assert!(!same_tool_schemas(&a, &c));
        assert_eq!(
            content_hash(&json!({"b": 1, "a": 2})),
            content_hash(&json!({"a": 2, "b": 1})),
            "key order does not change identity"
        );
        assert_eq!(
            join_additional_context(&[json!(" note "), json!("note"), json!("  "), json!("other")]),
            Some(" note \n\nother".to_string())
        );
    }
}
