//! R4 — compaction mechanics under the landed Python planner
//! (port matrix O-6: oh-my-pi `packages/agent/src/compaction/`).
//!
//! The planner (policy: what to summarize, what to protect) stays in
//! Python (`omega_prime/agent/compaction_planner.py`, PR #149). What
//! lives here is the CPU-bound mechanics omp keeps in its compaction
//! package: provider-anchored transcript token accounting
//! (`transcript-tokens.ts`), tool-result pruning (`pruning.ts`), and
//! the message token cache (`message-cache.ts`).
//!
//! Token counting: omp's production counter is a native BPE tokenizer.
//! The core's local counter is the deterministic estimator both Omega
//! engines share — ceil(chars / 4) per text block plus a fixed
//! per-message overhead — so the Rust core and the Python fallback
//! produce byte-identical counts (the conformance contract). Anchored
//! accounting (the provider's own usage report for the settled prefix)
//! is ported exactly; only the tail past the anchor is estimated.

use std::collections::HashMap;

use serde_json::{json, Map, Value};

use crate::dispatch::content_hash;

/// Replacement text for a tool result a later identical read superseded
/// (omp `SUPERSEDED_NOTICE`).
pub const SUPERSEDED_NOTICE: &str = "[Superseded by a newer read of this file]";

/// Replacement text for an uneventful tool result (omp `USELESS_NOTICE`).
pub const USELESS_NOTICE: &str = "[Uneventful result elided]";

/// A tool result smaller than this is never pruned as useless
/// (omp `MIN_PRUNE_TOKENS`).
pub const MIN_PRUNE_TOKENS: u64 = 50;

/// Fixed per-message overhead in the local estimator.
pub const MESSAGE_OVERHEAD_TOKENS: u64 = 4;

/// The deterministic local estimator: ceil(chars / 4).
pub fn estimate_text_tokens(text: &str) -> u64 {
    let chars = text.chars().count() as u64;
    chars.div_ceil(4)
}

fn content_text(content: &Value) -> String {
    match content {
        Value::String(s) => s.clone(),
        Value::Array(blocks) => {
            let mut out = String::new();
            for block in blocks {
                match block.get("type").and_then(Value::as_str) {
                    Some("text") => {
                        if let Some(t) = block.get("text").and_then(Value::as_str) {
                            out.push_str(t);
                        }
                    }
                    Some("toolCall") => {
                        if let Some(n) = block.get("name").and_then(Value::as_str) {
                            out.push_str(n);
                        }
                        if let Some(args) = block.get("arguments") {
                            out.push_str(&serde_json::to_string(args).unwrap_or_default());
                        }
                    }
                    Some("thinking") => {
                        if let Some(t) = block.get("thinking").and_then(Value::as_str) {
                            out.push_str(t);
                        }
                    }
                    _ => {}
                }
            }
            out
        }
        _ => String::new(),
    }
}

/// Local token count for one message: estimated content plus overhead.
pub fn count_message_tokens(message: &Value) -> u64 {
    let content = message.get("content").cloned().unwrap_or(Value::Null);
    estimate_text_tokens(&content_text(&content)) + MESSAGE_OVERHEAD_TOKENS
}

/// Total context tokens from a provider usage report (omp
/// `calculateContextTokens`): an explicit `contextTokens` wins;
/// otherwise totalTokens (or the billable sum) minus orchestration
/// tokens, which never replay into the conversation prefix.
pub fn calculate_context_tokens(usage: &Value) -> i64 {
    let get = |key: &str| usage.get(key).and_then(Value::as_i64).unwrap_or(0);
    if let Some(ctx) = usage.get("contextTokens").and_then(Value::as_i64) {
        return ctx.max(0);
    }
    let orch = usage.get("orchestration");
    let orch_total = match orch {
        Some(o) => {
            let g = |key: &str| o.get(key).and_then(Value::as_i64).unwrap_or(0);
            g("input") + g("output") + g("cacheRead")
        }
        None => 0,
    };
    let total = get("totalTokens");
    let raw = if total != 0 {
        total
    } else {
        get("input") + get("output") + get("cacheRead") + get("cacheWrite")
    };
    (raw - orch_total).max(0)
}

/// Whether a usage report carries usable context numbers (omp
/// `hasContextTokenUsage`).
pub fn has_context_token_usage(usage: &Value) -> bool {
    if let Some(ctx) = usage.get("contextTokens").and_then(Value::as_i64) {
        return ctx > 0;
    }
    let get = |key: &str| usage.get(key).and_then(Value::as_i64).unwrap_or(0);
    get("input") + get("cacheRead") + get("cacheWrite") > 0
        || calculate_context_tokens(usage) > get("output")
}

/// Whether this message's provider usage may anchor transcript
/// accounting (omp `isTranscriptUsageAnchor`): assistant role only,
/// never an aborted/error turn, and the usage must be usable.
pub fn is_usage_anchor(message: &Value) -> bool {
    if message.get("role").and_then(Value::as_str) != Some("assistant") {
        return false;
    }
    match message.get("stopReason").and_then(Value::as_str) {
        Some("aborted") | Some("error") => return false,
        _ => {}
    }
    match message.get("usage") {
        Some(usage) => has_context_token_usage(usage),
        None => false,
    }
}

fn newest_pruned_at(messages: &[Value]) -> f64 {
    let mut rewrite = f64::NEG_INFINITY;
    for message in messages {
        if message.get("role").and_then(Value::as_str) == Some("toolResult") {
            if let Some(at) = message.get("prunedAt").and_then(Value::as_f64) {
                rewrite = rewrite.max(at);
            }
        }
    }
    rewrite
}

/// The newest usage anchor at or after `from_index`: `(index, tokens)`
/// (omp `findTranscriptUsageAnchor`). With `skip_pruned`, usage
/// reported at or before the newest `prunedAt` is stale and skipped.
pub fn find_usage_anchor(
    messages: &[Value],
    from_index: usize,
    skip_pruned: bool,
) -> Option<(usize, i64)> {
    let rewrite_at = if skip_pruned {
        newest_pruned_at(messages)
    } else {
        f64::NEG_INFINITY
    };
    let mut index = messages.len();
    while index > from_index {
        index -= 1;
        let message = &messages[index];
        if !is_usage_anchor(message) {
            continue;
        }
        let ts = message
            .get("timestamp")
            .and_then(Value::as_f64)
            .unwrap_or(0.0);
        if ts <= rewrite_at {
            continue;
        }
        let usage = message.get("usage")?;
        return Some((index, calculate_context_tokens(usage)));
    }
    None
}

/// Conversation tokens for `messages` (omp `estimateTranscriptTokens`):
/// the anchor's provider report for the settled prefix plus a local
/// count of only the tail after it; a plain local sum when no anchor
/// qualifies.
pub fn estimate_transcript_tokens(messages: &[Value]) -> u64 {
    match find_usage_anchor(messages, 0, false) {
        Some((index, tokens)) => {
            let mut total = tokens.max(0) as u64;
            for message in &messages[index + 1..] {
                total += count_message_tokens(message);
            }
            total
        }
        None => messages.iter().map(count_message_tokens).sum(),
    }
}

/// Keep the newest messages whose cumulative local count fits
/// `budget`; at least the last message is always kept.
pub fn slice_to_budget(messages: &[Value], budget: u64) -> Vec<Value> {
    let mut kept: Vec<Value> = Vec::new();
    let mut total: u64 = 0;
    for message in messages.iter().rev() {
        let count = count_message_tokens(message);
        if !kept.is_empty() && total + count > budget {
            break;
        }
        total += count;
        kept.push(message.clone());
    }
    kept.reverse();
    kept
}

fn tool_call_index(messages: &[Value]) -> HashMap<String, (String, Value)> {
    let mut index = HashMap::new();
    for message in messages {
        if message.get("role").and_then(Value::as_str) != Some("assistant") {
            continue;
        }
        if let Some(blocks) = message.get("content").and_then(Value::as_array) {
            for block in blocks {
                if block.get("type").and_then(Value::as_str) == Some("toolCall") {
                    if let Some(id) = block.get("id").and_then(Value::as_str) {
                        let name = block
                            .get("name")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_string();
                        let args = block.get("arguments").cloned().unwrap_or(Value::Null);
                        index.insert(id.to_string(), (name, args));
                    }
                }
            }
        }
    }
    index
}

fn replace_text_content(message: &mut Value, notice: &str) {
    let replacement = json!([{"type": "text", "text": notice}]);
    if let Some(obj) = message.as_object_mut() {
        obj.insert("content".to_string(), replacement);
        obj.insert("pruned".to_string(), Value::Bool(true));
    }
}

/// Prune tool results a newer identical call superseded (omp
/// `pruneSupersededToolResults` + `readToolSupersedeKey`): for tools in
/// `read_tools`, the supersede key is the tool name plus its canonical
/// arguments; every result but the newest for a key is replaced by
/// [`SUPERSEDED_NOTICE`]. Returns the rewritten messages and the count.
pub fn prune_superseded(messages: &[Value], read_tools: &[&str]) -> (Vec<Value>, usize) {
    let calls = tool_call_index(messages);
    let mut newest_for_key: HashMap<String, usize> = HashMap::new();
    for (position, message) in messages.iter().enumerate() {
        if message.get("role").and_then(Value::as_str) != Some("toolResult") {
            continue;
        }
        let call_id = match message.get("toolCallId").and_then(Value::as_str) {
            Some(id) => id,
            None => continue,
        };
        let (name, args) = match calls.get(call_id) {
            Some(entry) => entry,
            None => continue,
        };
        if !read_tools.contains(&name.as_str()) {
            continue;
        }
        let key = format!("{name}:{}", content_hash(args));
        newest_for_key.insert(key, position);
    }
    let mut out = messages.to_vec();
    let mut pruned = 0;
    for (position, message) in out.iter_mut().enumerate() {
        if message.get("role").and_then(Value::as_str) != Some("toolResult") {
            continue;
        }
        let call_id = match message.get("toolCallId").and_then(Value::as_str) {
            Some(id) => id.to_string(),
            None => continue,
        };
        let (name, args) = match calls.get(&call_id) {
            Some(entry) => entry,
            None => continue,
        };
        if !read_tools.contains(&name.as_str()) {
            continue;
        }
        let key = format!("{name}:{}", content_hash(args));
        if newest_for_key.get(&key) != Some(&position) {
            replace_text_content(message, SUPERSEDED_NOTICE);
            pruned += 1;
        }
    }
    (out, pruned)
}

const UNEVENTFUL: [&str; 6] = ["", "ok", "done", "success", "no output", "(no output)"];

/// Prune uneventful tool results (omp `pruneToolOutputs`, bounded
/// form): a result whose local count reaches [`MIN_PRUNE_TOKENS`] and
/// whose text is uneventful is replaced by [`USELESS_NOTICE`].
pub fn prune_useless(messages: &[Value]) -> (Vec<Value>, usize) {
    let mut out = messages.to_vec();
    let mut pruned = 0;
    for message in out.iter_mut() {
        if message.get("role").and_then(Value::as_str) != Some("toolResult") {
            continue;
        }
        if count_message_tokens(message) < MIN_PRUNE_TOKENS {
            continue;
        }
        let content = message.get("content").cloned().unwrap_or(Value::Null);
        let text = content_text(&content);
        if UNEVENTFUL.contains(&text.trim().to_lowercase().as_str()) {
            replace_text_content(message, USELESS_NOTICE);
            pruned += 1;
        }
    }
    (out, pruned)
}

/// Memoized per-message token counts (omp `message-cache.ts`): counts
/// are keyed by the message's content hash, so a settled message is
/// counted once; an owner rewrite invalidates explicitly.
#[derive(Debug, Default)]
pub struct MessageTokenCache {
    counts: HashMap<String, u64>,
}

impl MessageTokenCache {
    pub fn new() -> MessageTokenCache {
        MessageTokenCache {
            counts: HashMap::new(),
        }
    }

    fn key(message: &Value) -> String {
        content_hash(message)
    }

    pub fn count(&mut self, message: &Value) -> u64 {
        let key = Self::key(message);
        if let Some(count) = self.counts.get(&key) {
            return *count;
        }
        let count = count_message_tokens(message);
        self.counts.insert(key, count);
        count
    }

    pub fn invalidate(&mut self, message: &Value) -> bool {
        self.counts.remove(&Self::key(message)).is_some()
    }

    pub fn len(&self) -> usize {
        self.counts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.counts.is_empty()
    }
}

/// Build a message value in the omp shape (test/support helper shared
/// with the schema of the binding payloads).
pub fn message(role: &str, content: Value, extra: Map<String, Value>) -> Value {
    let mut obj = Map::new();
    obj.insert("role".to_string(), Value::String(role.to_string()));
    obj.insert("content".to_string(), content);
    for (k, v) in extra {
        obj.insert(k, v);
    }
    Value::Object(obj)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text_message(role: &str, text: &str) -> Value {
        json!({"role": role, "content": [{"type": "text", "text": text}]})
    }

    #[test]
    fn estimator_is_ceil_chars_over_four_plus_overhead() {
        assert_eq!(estimate_text_tokens(""), 0);
        assert_eq!(estimate_text_tokens("abcd"), 1);
        assert_eq!(estimate_text_tokens("abcde"), 2);
        assert_eq!(count_message_tokens(&text_message("user", "abcd")), 5);
    }

    #[test]
    fn context_tokens_prefers_explicit_occupancy() {
        let usage = json!({"contextTokens": 42, "totalTokens": 100});
        assert_eq!(calculate_context_tokens(&usage), 42);
        let usage = json!({"input": 10, "output": 5, "cacheRead": 3, "cacheWrite": 2});
        assert_eq!(calculate_context_tokens(&usage), 20);
        let usage = json!({"totalTokens": 50, "orchestration": {"input": 4, "output": 3, "cacheRead": 1}});
        assert_eq!(calculate_context_tokens(&usage), 42);
    }

    #[test]
    fn anchor_rules_and_transcript_estimate() {
        let settled = json!({
            "role": "assistant", "stopReason": "stop",
            "content": [{"type": "text", "text": "hi"}],
            "usage": {"input": 100, "output": 10, "cacheRead": 0, "cacheWrite": 0},
            "timestamp": 1000.0
        });
        assert!(is_usage_anchor(&settled));
        let aborted = json!({
            "role": "assistant", "stopReason": "aborted",
            "content": [], "usage": {"input": 5}, "timestamp": 1.0
        });
        assert!(!is_usage_anchor(&aborted));
        let messages = vec![
            text_message("user", "aaaa"),
            settled,
            text_message("user", "bbbb"),
        ];
        // anchor covers 110; tail = one user message (1 + 4 overhead).
        assert_eq!(estimate_transcript_tokens(&messages), 115);
    }

    #[test]
    fn slice_keeps_newest_within_budget() {
        let messages: Vec<Value> = (0..5)
            .map(|_| text_message("user", "aaaaaaaaaaaaaaaa")) // 4 + 4 = 8 each
            .collect();
        let kept = slice_to_budget(&messages, 20);
        assert_eq!(kept.len(), 2);
        let kept = slice_to_budget(&messages, 3);
        assert_eq!(kept.len(), 1); // at least the last message
    }

    #[test]
    fn prune_superseded_and_useless() {
        let call = |id: &str| {
            json!({"type": "toolCall", "id": id, "name": "read",
                   "arguments": {"path": "/x"}})
        };
        let result = |id: &str, text: &str| {
            json!({"role": "toolResult", "toolCallId": id,
                   "content": [{"type": "text", "text": text}]})
        };
        let messages = vec![
            json!({"role": "assistant", "content": [call("c1")]}),
            result("c1", "first version"),
            json!({"role": "assistant", "content": [call("c2")]}),
            result("c2", "second version"),
        ];
        let (out, n) = prune_superseded(&messages, &["read"]);
        assert_eq!(n, 1);
        assert_eq!(
            out[1]["content"][0]["text"],
            Value::String(SUPERSEDED_NOTICE.to_string())
        );
        assert_eq!(out[3]["content"][0]["text"], Value::String("second version".into()));

        let big_ok = json!({"role": "toolResult", "toolCallId": "c9",
            "content": [{"type": "text", "text": "ok"}]});
        let (_out, n) = prune_useless(&[big_ok]);
        assert_eq!(n, 0); // below MIN_PRUNE_TOKENS
        let padded = json!({"role": "toolResult", "toolCallId": "c9",
            "content": [{"type": "text", "text": "ok"}],
            "pad": "x".repeat(400)});
        // padding is outside content; count stays small — still 0.
        let (_, n) = prune_useless(&[padded]);
        assert_eq!(n, 0);
    }

    #[test]
    fn cache_memoizes_and_invalidates() {
        let mut cache = MessageTokenCache::new();
        let m = text_message("user", "hello world");
        assert_eq!(cache.count(&m), count_message_tokens(&m));
        assert_eq!(cache.len(), 1);
        assert!(cache.invalidate(&m));
        assert!(!cache.invalidate(&m));
        assert!(cache.is_empty());
    }
}
