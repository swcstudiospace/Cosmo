//! R2 tool-registry mechanics (port matrix E-3): Evot's engine tools
//! layer (`src/engine/src/tools/`), direct port under the owner's
//! 2026-12-23 ruling.
//!
//! The concrete tools themselves (bash, file, web fetch) are host
//! tools — they execute through the HostBridge, never in this pure
//! core (architecture P2). What ports is the mechanics every engine
//! tool shares:
//!
//! - the registry: canonical names, definitions, and the per-model
//!   presented name (`AgentTool::resolve_name` — on Claude the
//!   explore tools present as `Grep`/`Glob`/`Read`, elsewhere they
//!   keep their canonical snake_case names);
//! - `resolve_tool_refs` (`naming.rs`): `{{canonical_name}}`
//!   placeholders in tool-facing text rewritten to the name the
//!   target model actually sees; unknown names degrade to their
//!   literal canonical form;
//! - argument alias normalization (`validation.rs::normalize_aliases`);
//! - result capping (`validation.rs`: `truncate_error`,
//!   `truncate_tool_text`, `cap_tool_result_content`) — the inline
//!   counterpart to spill's on-disk path.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

/// One registered tool definition.
#[derive(Debug, Clone, PartialEq)]
pub struct ToolDefinition {
    pub name: String,
    pub description: String,
    /// The name presented to Claude models, when it differs.
    pub claude_name: Option<String>,
    /// Alternate argument names mapped to canonical ones, in
    /// priority order per canonical key.
    pub aliases: Vec<(String, Vec<String>)>,
}

impl ToolDefinition {
    /// The name this tool is presented under to `model`
    /// (Evot `AgentTool::resolve_name`).
    pub fn resolve_name(&self, model: &str) -> String {
        if model.to_lowercase().contains("claude") {
            if let Some(name) = &self.claude_name {
                return name.clone();
            }
        }
        self.name.clone()
    }

    pub fn to_value(&self) -> Value {
        let mut obj = Map::new();
        obj.insert("name".to_string(), Value::String(self.name.clone()));
        obj.insert(
            "description".to_string(),
            Value::String(self.description.clone()),
        );
        if let Some(name) = &self.claude_name {
            obj.insert("claude_name".to_string(), Value::String(name.clone()));
        }
        Value::Object(obj)
    }
}

/// The tool registry: canonical name → definition, registration
/// order preserved.
#[derive(Debug, Default)]
pub struct ToolRegistry {
    tools: Vec<ToolDefinition>,
}

impl ToolRegistry {
    pub fn new() -> ToolRegistry {
        ToolRegistry { tools: Vec::new() }
    }

    pub fn from_definitions(definitions: Vec<ToolDefinition>) -> ToolRegistry {
        ToolRegistry { tools: definitions }
    }

    /// Register a tool; a duplicate canonical name replaces the
    /// earlier definition in place.
    pub fn register(&mut self, definition: ToolDefinition) {
        if let Some(existing) = self
            .tools
            .iter_mut()
            .find(|t| t.name == definition.name)
        {
            *existing = definition;
        } else {
            self.tools.push(definition);
        }
    }

    pub fn get(&self, name: &str) -> Option<&ToolDefinition> {
        self.tools.iter().find(|t| t.name == name)
    }

    /// Look a tool up by the name a model used — canonical or any
    /// presented name.
    pub fn find_presented(&self, presented: &str, model: &str) -> Option<&ToolDefinition> {
        self.tools
            .iter()
            .find(|t| t.name == presented || t.resolve_name(model) == presented)
    }

    pub fn names(&self) -> Vec<String> {
        self.tools.iter().map(|t| t.name.clone()).collect()
    }

    pub fn definitions(&self) -> Vec<Value> {
        self.tools.iter().map(ToolDefinition::to_value).collect()
    }

    pub fn len(&self) -> usize {
        self.tools.len()
    }

    pub fn is_empty(&self) -> bool {
        self.tools.is_empty()
    }

    /// Rewrite `{{canonical_name}}` placeholders in `text` to the
    /// name each tool presents to `model` (Evot `resolve_tool_refs`).
    pub fn resolve_tool_refs(&self, text: &str, model: &str) -> String {
        resolve_tool_refs(text, &self.tools, model)
    }

    /// Normalize one call's arguments against a tool's alias map
    /// (Evot `normalize_aliases`): a canonical key already present
    /// wins; otherwise the first present alias is renamed to it.
    pub fn normalize_arguments(&self, tool_name: &str, args: &Value) -> Value {
        match self.get(tool_name) {
            Some(definition) => {
                let aliases: Vec<(&str, &[String])> = definition
                    .aliases
                    .iter()
                    .map(|(k, v)| (k.as_str(), v.as_slice()))
                    .collect();
                normalize_aliases(args, &aliases)
            }
            None => args.clone(),
        }
    }
}

/// Evot `resolve_tool_refs`, over an explicit definition list.
pub fn resolve_tool_refs(text: &str, tools: &[ToolDefinition], model: &str) -> String {
    if !text.contains("{{") {
        return text.to_string();
    }
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find("{{") {
        out.push_str(&rest[..start]);
        let after = &rest[start + 2..];
        match after.find("}}") {
            Some(end) => {
                let key = after[..end].trim();
                let resolved = tools
                    .iter()
                    .find(|t| t.name == key)
                    .map(|t| t.resolve_name(model))
                    .unwrap_or_else(|| key.to_string());
                out.push_str(&resolved);
                rest = &after[end + 2..];
            }
            None => {
                out.push_str("{{");
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

/// Evot `normalize_aliases`.
pub fn normalize_aliases(input: &Value, aliases: &[(&str, &[String])]) -> Value {
    let obj = match input.as_object() {
        Some(o) => o,
        None => return input.clone(),
    };
    let mut normalized = obj.clone();
    for (canonical, alt_names) in aliases {
        if normalized.contains_key(*canonical) {
            continue;
        }
        for alt in *alt_names {
            if let Some(val) = normalized.remove(alt) {
                normalized.insert((*canonical).to_string(), val);
                break;
            }
        }
    }
    Value::Object(normalized)
}

fn floor_char_boundary(text: &str, index: usize) -> usize {
    let mut boundary = index.min(text.len());
    while boundary > 0 && !text.is_char_boundary(boundary) {
        boundary -= 1;
    }
    boundary
}

fn ceil_char_boundary(text: &str, index: usize) -> usize {
    let mut boundary = index.min(text.len());
    while boundary < text.len() && !text.is_char_boundary(boundary) {
        boundary += 1;
    }
    boundary
}

/// Evot `truncate_error`: head+tail halves of 5,000 bytes around an
/// elision marker, past 10,000 bytes.
pub fn truncate_error(text: &str) -> String {
    const MAX: usize = 10_000;
    const HALF: usize = 5_000;
    if text.len() <= MAX {
        return text.to_string();
    }
    let start_end = floor_char_boundary(text, HALF);
    let tail_start = ceil_char_boundary(text, text.len() - HALF);
    let truncated = tail_start - start_end;
    format!(
        "{}\n\n... [{truncated} characters truncated] ...\n\n{}",
        &text[..start_end],
        &text[tail_start..]
    )
}

/// Evot `truncate_tool_text`: head+tail halves of `max_bytes`
/// around an elision marker.
pub fn truncate_tool_text(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_string();
    }
    let half = max_bytes / 2;
    let head_end = floor_char_boundary(text, half);
    let tail_start = ceil_char_boundary(text, text.len() - half);
    let omitted = tail_start - head_end;
    format!(
        "{}\n\n... [{omitted} bytes truncated] ...\n\n{}",
        &text[..head_end],
        &text[tail_start..]
    )
}

/// Evot `cap_tool_result_content`, over JSON content blocks: text
/// blocks (`{"type": "text", "text": ...}`) are merged, truncated to
/// `max_bytes`, and spliced back at the first text position;
/// non-text blocks stay in place. A zero cap drops all text.
pub fn cap_tool_result_content(content: &[Value], max_bytes: usize) -> Vec<Value> {
    let is_text = |block: &Value| block.get("type").and_then(Value::as_str) == Some("text");
    let text_of = |block: &Value| {
        block
            .get("text")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string()
    };
    let total_bytes: usize = content
        .iter()
        .filter(|c| is_text(c))
        .map(|c| text_of(c).len())
        .sum();
    if total_bytes <= max_bytes {
        return content.to_vec();
    }
    if max_bytes == 0 {
        return content
            .iter()
            .filter(|c| !is_text(c))
            .cloned()
            .collect();
    }
    let mut merged = String::with_capacity(total_bytes);
    let mut first_text_idx: Option<usize> = None;
    for (i, block) in content.iter().enumerate() {
        if is_text(block) {
            if first_text_idx.is_none() {
                first_text_idx = Some(i);
            }
            if !merged.is_empty() {
                merged.push('\n');
            }
            merged.push_str(&text_of(block));
        }
    }
    let truncated = truncate_tool_text(&merged, max_bytes);
    let mut result = Vec::with_capacity(content.len());
    let mut text_emitted = false;
    for (i, block) in content.iter().enumerate() {
        if is_text(block) {
            if Some(i) == first_text_idx && !text_emitted {
                let mut obj = Map::new();
                obj.insert("type".to_string(), Value::String("text".to_string()));
                obj.insert("text".to_string(), Value::String(truncated.clone()));
                result.push(Value::Object(obj));
                text_emitted = true;
            }
        } else {
            result.push(block.clone());
        }
    }
    result
}

/// The registry's alias view as a plain map (support for hosts that
/// normalize outside the registry).
pub fn alias_map(definition: &ToolDefinition) -> BTreeMap<String, Vec<String>> {
    definition
        .aliases
        .iter()
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn registry() -> ToolRegistry {
        let mut registry = ToolRegistry::new();
        registry.register(ToolDefinition {
            name: "grep_search".to_string(),
            description: "Search text".to_string(),
            claude_name: Some("Grep".to_string()),
            aliases: vec![("pattern".to_string(), vec!["query".to_string()])],
        });
        registry.register(ToolDefinition {
            name: "read_file".to_string(),
            description: "Read a file".to_string(),
            claude_name: Some("Read".to_string()),
            aliases: vec![],
        });
        registry
    }

    #[test]
    fn presented_names_and_refs() {
        let registry = registry();
        assert_eq!(
            registry.get("grep_search").unwrap().resolve_name("claude-sonnet"),
            "Grep"
        );
        assert_eq!(
            registry.get("grep_search").unwrap().resolve_name("gpt-5"),
            "grep_search"
        );
        assert_eq!(
            registry.resolve_tool_refs("Use {{grep_search}} then {{read_file}}; {{typo}} stays", "claude"),
            "Use Grep then Read; typo stays"
        );
        assert_eq!(
            registry.resolve_tool_refs("Use {{grep_search}}", "gpt-5"),
            "Use grep_search"
        );
        assert_eq!(registry.resolve_tool_refs("no placeholders", "claude"), "no placeholders");
        assert_eq!(registry.resolve_tool_refs("open {{grep_search", "claude"), "open {{grep_search");
        assert!(registry.find_presented("Grep", "claude").is_some());
    }

    #[test]
    fn aliases_normalize() {
        let registry = registry();
        let args = json!({"query": "needle", "other": 1});
        let normalized = registry.normalize_arguments("grep_search", &args);
        assert_eq!(normalized["pattern"], Value::String("needle".into()));
        assert!(normalized.get("query").is_none());
        let args = json!({"pattern": "p", "query": "q"});
        let normalized = registry.normalize_arguments("grep_search", &args);
        assert_eq!(normalized["pattern"], Value::String("p".into()));
    }

    #[test]
    fn truncation_and_capping() {
        let big = "a".repeat(20_000);
        let truncated = truncate_error(&big);
        assert!(truncated.contains("[10000 characters truncated]"));
        assert!(truncated.len() < big.len());
        assert_eq!(truncate_tool_text("short", 100), "short");
        let content = vec![
            json!({"type": "text", "text": "hello world"}),
            json!({"type": "image", "data": "…"}),
            json!({"type": "text", "text": "again here"}),
        ];
        let capped = cap_tool_result_content(&content, 10);
        assert_eq!(capped.len(), 2);
        assert_eq!(capped[1]["type"], Value::String("image".into()));
        let dropped = cap_tool_result_content(&content, 0);
        assert_eq!(dropped.len(), 1);
        let untouched = cap_tool_result_content(&content, 1_000);
        assert_eq!(untouched.len(), 3);
    }
}
