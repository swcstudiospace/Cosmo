//! R1/R2 — streamed-response assembly and tool-call pairing
//! (port matrix PA-2 + PA-3): prime-agent `pa-agent`'s
//! `agent_loop/response.rs` and `agent_loop/tool_call.rs`.
//!
//! PA-2 reconciliation, stated plainly: pa-agent's loop is a second
//! reference implementation of the same turn loop oh-my-pi's O-1
//! ported in Wave 4 (both descend from the same TS loop). They
//! converge on one engine here — Wave 4's `TurnCycle` owns the turn
//! mechanics; this module owns the piece pa-agent's split makes
//! explicit and omp's leaves inside the host: accumulating a streamed
//! assistant response into a settled message (`streamAssistantResponse`
//! with its `AssistantMessageEvent` family), and the tool-call batch
//! discipline of `tool_call.rs` (prepare → execute → finalize, with
//! every result paired to its call).
//!
//! The assembler is split-phase like the rest of the core: the host
//! feeds stream events as contract-shaped dicts and reads back the
//! partial or final message. No I/O happens here.

use serde_json::{json, Map, Value};

#[derive(Debug, Clone, PartialEq)]
enum Block {
    Text {
        text: String,
    },
    Thinking {
        thinking: String,
    },
    ToolCall {
        id: String,
        name: String,
        args_text: String,
    },
}

impl Block {
    fn to_value(&self) -> Value {
        match self {
            Block::Text { text } => json!({"type": "text", "text": text}),
            Block::Thinking { thinking } => {
                json!({"type": "thinking", "thinking": thinking})
            }
            Block::ToolCall {
                id,
                name,
                args_text,
            } => {
                let arguments = serde_json::from_str::<Value>(args_text)
                    .unwrap_or_else(|_| Value::String(args_text.clone()));
                json!({"type": "toolCall", "id": id, "name": name, "arguments": arguments})
            }
        }
    }
}

/// Accumulates one streamed assistant response into a message
/// (pa-agent `streamAssistantResponse`'s bookkeeping, minus the I/O).
#[derive(Debug, Default)]
pub struct ResponseAssembler {
    blocks: Vec<Block>,
    open: Option<usize>,
    stop_reason: Option<String>,
    usage: Option<Value>,
    error_message: Option<String>,
    started: bool,
    finished: bool,
}

impl ResponseAssembler {
    pub fn new() -> ResponseAssembler {
        ResponseAssembler::default()
    }

    fn open_block(&mut self, block: Block) -> usize {
        self.blocks.push(block);
        let index = self.blocks.len() - 1;
        self.open = Some(index);
        index
    }

    fn append_text(&mut self, kind: &str, delta: &str) {
        if let Some(index) = self.open {
            match (&mut self.blocks[index], kind) {
                (Block::Text { text }, "text") => {
                    text.push_str(delta);
                    return;
                }
                (Block::Thinking { thinking }, "thinking") => {
                    thinking.push_str(delta);
                    return;
                }
                _ => {}
            }
        }
        let block = if kind == "thinking" {
            Block::Thinking {
                thinking: delta.to_string(),
            }
        } else {
            Block::Text {
                text: delta.to_string(),
            }
        };
        self.open_block(block);
    }

    /// Feed one stream event (contract dict with a `type` field, the
    /// pa-ai `AssistantMessageEvent` vocabulary in wire form).
    pub fn push(&mut self, event: &Value) {
        let kind = event.get("type").and_then(Value::as_str).unwrap_or("");
        let delta = event.get("delta").and_then(Value::as_str).unwrap_or("");
        match kind {
            "start" => {
                self.started = true;
            }
            "text_start" => {
                self.open_block(Block::Text {
                    text: String::new(),
                });
            }
            "text_delta" => self.append_text("text", delta),
            "text_end" => {
                self.open = None;
            }
            "thinking_start" => {
                self.open_block(Block::Thinking {
                    thinking: String::new(),
                });
            }
            "thinking_delta" => self.append_text("thinking", delta),
            "thinking_end" => {
                self.open = None;
            }
            "toolcall_start" => {
                let id = event
                    .get("id")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let name = event
                    .get("name")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                self.open_block(Block::ToolCall {
                    id,
                    name,
                    args_text: String::new(),
                });
            }
            "toolcall_delta" => {
                if let Some(index) = self.open {
                    if let Block::ToolCall { args_text, .. } = &mut self.blocks[index] {
                        args_text.push_str(delta);
                    }
                }
            }
            "toolcall_end" => {
                self.open = None;
            }
            "done" => {
                self.stop_reason = event
                    .get("stop_reason")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                if let Some(usage) = event.get("usage") {
                    self.usage = Some(usage.clone());
                }
                self.finished = true;
            }
            "error" => {
                self.stop_reason = event
                    .get("stop_reason")
                    .and_then(Value::as_str)
                    .map(str::to_string)
                    .or_else(|| Some("error".to_string()));
                self.error_message = event
                    .get("error_message")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                self.finished = true;
            }
            _ => {}
        }
    }

    fn message(&self, stop_reason: Option<&str>) -> Value {
        let mut obj = Map::new();
        obj.insert("role".to_string(), Value::String("assistant".to_string()));
        obj.insert(
            "content".to_string(),
            Value::Array(self.blocks.iter().map(Block::to_value).collect()),
        );
        if let Some(reason) = stop_reason {
            obj.insert(
                "stopReason".to_string(),
                Value::String(reason.to_string()),
            );
        }
        if let Some(usage) = &self.usage {
            obj.insert("usage".to_string(), usage.clone());
        }
        if let Some(error) = &self.error_message {
            obj.insert(
                "errorMessage".to_string(),
                Value::String(error.clone()),
            );
        }
        Value::Object(obj)
    }

    /// The in-progress message snapshot (pa-agent's `partial`).
    pub fn partial(&self) -> Value {
        self.message(None)
    }

    /// The settled message: stop reason from the terminal event
    /// (`"stop"` when the stream simply ended).
    pub fn finish(&self) -> Value {
        let reason = self.stop_reason.as_deref().unwrap_or("stop");
        self.message(Some(reason))
    }

    pub fn is_started(&self) -> bool {
        self.started
    }

    pub fn is_finished(&self) -> bool {
        self.finished
    }

    /// The tool calls accumulated so far, as `toolCall` blocks.
    pub fn tool_calls(&self) -> Vec<Value> {
        self.blocks
            .iter()
            .filter(|b| matches!(b, Block::ToolCall { .. }))
            .map(Block::to_value)
            .collect()
    }
}

/// Pairing discipline for one tool batch (pa-agent `tool_call.rs`):
/// every result must answer exactly one call, and every call must be
/// answered. Returns the problem list in call order, then result
/// order; empty means the batch is well-formed.
pub fn validate_tool_pairing(calls: &[Value], results: &[Value]) -> Vec<String> {
    let mut problems = Vec::new();
    let mut call_ids: Vec<String> = Vec::new();
    for call in calls {
        let id = call.get("id").and_then(Value::as_str).unwrap_or("");
        if call_ids.iter().any(|seen| seen == id) {
            problems.push(format!("duplicate tool call id: {id}"));
        } else {
            call_ids.push(id.to_string());
        }
    }
    let mut answered: Vec<String> = Vec::new();
    for result in results {
        let id = result
            .get("toolCallId")
            .and_then(Value::as_str)
            .unwrap_or("");
        if !call_ids.iter().any(|seen| seen == id) {
            problems.push(format!("orphan tool result for call: {id}"));
        } else if answered.iter().any(|seen| seen == id) {
            problems.push(format!("duplicate tool result for call: {id}"));
        } else {
            answered.push(id.to_string());
        }
    }
    for id in &call_ids {
        if !answered.iter().any(|seen| seen == id) {
            problems.push(format!("missing tool result for call: {id}"));
        }
    }
    problems
}

/// Build one tool-result message (pa-agent
/// `create_tool_result_message`).
pub fn tool_result_message(
    tool_call_id: &str,
    tool_name: &str,
    text: &str,
    is_error: bool,
    timestamp: f64,
) -> Value {
    json!({
        "role": "toolResult",
        "toolCallId": tool_call_id,
        "toolName": tool_name,
        "content": [{"type": "text", "text": text}],
        "isError": is_error,
        "timestamp": timestamp,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn assembles_text_thinking_and_tool_calls() {
        let mut asm = ResponseAssembler::new();
        asm.push(&json!({"type": "start"}));
        asm.push(&json!({"type": "text_start"}));
        asm.push(&json!({"type": "text_delta", "delta": "Hel"}));
        asm.push(&json!({"type": "text_delta", "delta": "lo"}));
        asm.push(&json!({"type": "text_end"}));
        asm.push(&json!({"type": "toolcall_start", "id": "c1", "name": "read"}));
        asm.push(&json!({"type": "toolcall_delta", "delta": "{\"path\":"}));
        asm.push(&json!({"type": "toolcall_delta", "delta": " \"/x\"}"}));
        asm.push(&json!({"type": "toolcall_end"}));
        asm.push(&json!({"type": "done", "stop_reason": "toolUse",
                         "usage": {"input": 3, "output": 2}}));
        let message = asm.finish();
        assert_eq!(message["content"][0]["text"], Value::String("Hello".into()));
        assert_eq!(message["content"][1]["type"], Value::String("toolCall".into()));
        assert_eq!(message["content"][1]["arguments"]["path"], Value::String("/x".into()));
        assert_eq!(message["stopReason"], Value::String("toolUse".into()));
        assert_eq!(asm.tool_calls().len(), 1);
        assert!(asm.is_finished());
    }

    #[test]
    fn error_terminal_and_partial() {
        let mut asm = ResponseAssembler::new();
        asm.push(&json!({"type": "text_delta", "delta": "partial"}));
        let partial = asm.partial();
        assert_eq!(partial["content"][0]["text"], Value::String("partial".into()));
        assert!(partial.get("stopReason").is_none());
        asm.push(&json!({"type": "error", "error_message": "boom"}));
        let message = asm.finish();
        assert_eq!(message["stopReason"], Value::String("error".into()));
        assert_eq!(message["errorMessage"], Value::String("boom".into()));
    }

    #[test]
    fn pairing_problems_in_order() {
        let calls = vec![
            json!({"type": "toolCall", "id": "c1", "name": "read", "arguments": {}}),
            json!({"type": "toolCall", "id": "c2", "name": "read", "arguments": {}}),
            json!({"type": "toolCall", "id": "c2", "name": "read", "arguments": {}}),
        ];
        let results = vec![
            tool_result_message("c1", "read", "ok", false, 1.0),
            tool_result_message("c9", "read", "ok", false, 1.0),
            tool_result_message("c1", "read", "again", false, 1.0),
        ];
        assert_eq!(
            validate_tool_pairing(&calls, &results),
            vec![
                "duplicate tool call id: c2".to_string(),
                "orphan tool result for call: c9".to_string(),
                "duplicate tool result for call: c1".to_string(),
                "missing tool result for call: c2".to_string(),
            ]
        );
        let ok_results = vec![tool_result_message("c1", "read", "ok", false, 1.0)];
        assert_eq!(
            validate_tool_pairing(&calls[..1], &ok_results),
            Vec::<String>::new()
        );
    }
}
