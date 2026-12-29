//! Wave 3 bounded compute (Cosmo tool re-port): pure, local, deterministic
//! native work behind the restored NIF-vessel tools.
//!
//! * ast-grep search / rewrite — structural matching over tree-sitter syntax
//!   trees. NEW builds from the shelved Python behaviour spec
//!   (`omp_tools.py` classes `AstGrep` / `AstEdit` at tag
//!   `python-build-final-2026-12-23`, themselves an MIT port of oh-my-pi's
//!   ast-grep tools): `$NAME` binds one node, `$$$NAME` binds a run of
//!   sibling nodes, `$_` is the anonymous wildcard, and a repeated
//!   metavariable must capture identical code. Grammars wired and tested:
//!   Python, Elixir, JavaScript, Rust — no other language is claimed.
//! * checkpoint / rewind core — content hashing (SHA-256) plus file-set
//!   snapshot / diff / restore over a caller-supplied file set, confined
//!   under a root, symlinks refused. The protected-path refusal policy is
//!   NOT here: it is Elixir-side (`CosmoHost.CheckpointPolicy`) around this
//!   core, per the triage. File I/O and hashing run on dirty IO schedulers.
//! * Solana anchor construct / verify — the canonical payload form of the
//!   shelved `anchor_payload.py`: allowlisted fields, JSON with sorted keys
//!   and no insignificant whitespace, SHA-256 over the canonical bytes.
//!   Construct + verify only; there is no submit path in this module.
//! * `mob_*` compute four — byte deltas between build artefacts, lint
//!   baseline diffs, entitlement diffs and an added-line review-risk scan
//!   over diff text. Pure compute over files/text; the git reads that feed
//!   the diff tools are the Elixir wrapper's, exactly as the Python
//!   original shelled to git for its inputs.
//!
//! Every function is bounded (input caps, file-count caps, match caps) and
//! returns structured errors as strings; nothing here touches the network,
//! a credential, or a clock.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::path::{Component, Path, PathBuf};

use rustler::NifResult;
use sha2::{Digest, Sha256};

// ---------------------------------------------------------------------------
// Shared bounds and helpers

const MAX_SOURCE_BYTES: usize = 4 * 1024 * 1024;
const MAX_PATTERN_BYTES: usize = 64 * 1024;
const MAX_MATCHES: usize = 10_000;
/// The match-work budget (review F-33): charged per node-match
/// attempt and per split trial (a trial also pays for the capture
/// texts it builds, capped per trial). Sequence matching with
/// several `$$$` metavariables enumerates sibling splits
/// combinatorially; the budget turns a pathological pattern/source
/// pair into a structured refusal instead of pinned dirty
/// schedulers, while ordinary queries — even a `$$$` spanning
/// thousands of siblings — stay far below it.
const MAX_MATCH_WORK: usize = 2_000_000;
/// Deepest tree nesting the matcher/rewrite walk recurses into
/// (review F-58): past it the call refuses structurally instead
/// of riding the scheduler thread's stack.
const MAX_DEPTH: usize = 512;
/// Total materialized match-text bytes one search returns
/// (review F-59): the count cap alone would let 10,000 matches
/// carry unbounded text (a whole-source match repeated down a
/// deep tree); past the byte cap the result reports truncated.
const MAX_MATCH_TEXT_BYTES: usize = 32 * 1024 * 1024;
const MAX_DIFF_BYTES: usize = 16 * 1024 * 1024;

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(64);
    for byte in digest {
        out.push_str(&format!("{byte:02x}"));
    }
    out
}

// ---------------------------------------------------------------------------
// ast-grep: pattern translation

const SINGLE_PREFIX: &str = "__w3_meta_";
const MANY_PREFIX: &str = "__w3_many_";

fn is_name_start(byte: u8) -> bool {
    byte.is_ascii_uppercase() || byte == b'_'
}

fn is_name_char(byte: u8) -> bool {
    byte.is_ascii_uppercase() || byte.is_ascii_digit() || byte == b'_'
}

/// One metavariable occurrence found in a pattern or template.
#[derive(Debug, Clone, PartialEq)]
struct MetaRef {
    name: String,
    many: bool,
    /// Byte range of the `$NAME` / `$$$NAME` token in the original text.
    start: usize,
    end: usize,
}

/// Scan `text` for `$NAME` / `$$$NAME` tokens (the Python port's
/// `_META_SINGLE_RE` / `_META_MANY_RE` shapes: `[A-Z_][A-Z0-9_]*`).
fn scan_metas(text: &str) -> Vec<MetaRef> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'$' {
            i += 1;
            continue;
        }
        let many = bytes[i..].starts_with(b"$$$");
        let name_start = if many { i + 3 } else { i + 1 };
        if name_start < bytes.len() && is_name_start(bytes[name_start]) {
            let mut end = name_start + 1;
            while end < bytes.len() && is_name_char(bytes[end]) {
                end += 1;
            }
            out.push(MetaRef {
                name: text[name_start..end].to_string(),
                many,
                start: i,
                end,
            });
            i = end;
        } else {
            i += 1;
        }
    }
    out
}

/// Rewrite metavariables as parseable placeholder identifiers, the Python
/// port's `_translate_pattern` move. Returns the translated text and the
/// placeholder -> (name, many) map.
fn translate(snippet: &str) -> (String, HashMap<String, (String, bool)>) {
    let metas = scan_metas(snippet);
    let mut out = String::with_capacity(snippet.len());
    let mut map = HashMap::new();
    let mut pos = 0;
    for meta in &metas {
        out.push_str(&snippet[pos..meta.start]);
        let placeholder = if meta.many {
            format!("{MANY_PREFIX}{}", meta.name)
        } else {
            format!("{SINGLE_PREFIX}{}", meta.name)
        };
        map.insert(placeholder.clone(), (meta.name.clone(), meta.many));
        out.push_str(&placeholder);
        pos = meta.end;
    }
    out.push_str(&snippet[pos..]);
    (out, map)
}

// ---------------------------------------------------------------------------
// ast-grep: tree matching

#[derive(Debug, Clone, PartialEq)]
enum Capture {
    Single(String),
    Many(Vec<String>),
}

type Captures = BTreeMap<String, Capture>;

fn language(name: &str) -> Result<tree_sitter::Language, String> {
    match name {
        "python" => Ok(tree_sitter_python::LANGUAGE.into()),
        "elixir" => Ok(tree_sitter_elixir::LANGUAGE.into()),
        "javascript" => Ok(tree_sitter_javascript::LANGUAGE.into()),
        "rust" => Ok(tree_sitter_rust::LANGUAGE.into()),
        other => Err(format!(
            "unsupported language {other:?}: grammars wired and tested are python, elixir, javascript, rust"
        )),
    }
}

fn parse(source: &str, lang: &tree_sitter::Language) -> Result<tree_sitter::Tree, String> {
    let mut parser = tree_sitter::Parser::new();
    parser
        .set_language(lang)
        .map_err(|error| format!("grammar load failed: {error}"))?;
    parser
        .parse(source, None)
        .ok_or_else(|| "parse failed".to_string())
}

fn node_text<'a>(node: tree_sitter::Node<'a>, source: &'a [u8]) -> &'a str {
    node.utf8_text(source).unwrap_or("")
}

/// The effective pattern node: the Python port parsed a snippet as one
/// expression (eval first) or one statement, so unwrap the grammar's root
/// wrapper (module / source / program / source_file) and one
/// expression-statement layer to reach that single node.
fn effective_pattern_node<'a>(tree: &'a tree_sitter::Tree) -> tree_sitter::Node<'a> {
    let mut node = tree.root_node();
    while node.child_count() == 1
        && matches!(
            node.kind(),
            "module" | "source" | "program" | "source_file"
        )
    {
        node = node.child(0).expect("one child counted");
    }
    if node.kind() == "expression_statement" && node.child_count() == 1 {
        node = node.child(0).expect("one child counted");
    }
    node
}

fn meta_of(
    node: tree_sitter::Node,
    source: &[u8],
    placeholders: &HashMap<String, (String, bool)>,
) -> Option<(String, bool)> {
    if node.child_count() != 0 {
        return None;
    }
    placeholders.get(node_text(node, source)).cloned()
}

fn bind_single(
    name: &str,
    node: tree_sitter::Node,
    source: &[u8],
    caps: &mut Captures,
    budget: &mut usize,
) -> bool {
    if name == "_" {
        return true; // $_ is the anonymous wildcard: matches, never binds
    }
    let text = node_text(node, source).to_string();
    // Binding copies the node's text; charge the copy to the work
    // budget per KiB so copy amplification is bounded too
    // (review F-59).
    *budget = budget.saturating_sub(text.len() / 1024 + 1);
    match caps.get(name) {
        // A repeated metavariable must capture identical code.
        Some(Capture::Single(existing)) => *existing == text,
        Some(Capture::Many(_)) => false,
        None => {
            caps.insert(name.to_string(), Capture::Single(text));
            true
        }
    }
}

fn bind_many(name: &str, texts: Vec<String>, caps: &mut Captures, budget: &mut usize) -> bool {
    if name == "_" {
        return true;
    }
    let copied: usize = texts.iter().map(|text| text.len() / 1024 + 1).sum();
    *budget = budget.saturating_sub(copied);
    match caps.get(name) {
        Some(Capture::Many(existing)) => *existing == texts,
        Some(Capture::Single(_)) => false,
        None => {
            caps.insert(name.to_string(), Capture::Many(texts));
            true
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn match_node(
    pattern: tree_sitter::Node,
    pattern_source: &[u8],
    node: tree_sitter::Node,
    source: &[u8],
    placeholders: &HashMap<String, (String, bool)>,
    caps: &mut Captures,
    budget: &mut usize,
    depth: usize,
    depth_blown: &mut bool,
) -> bool {
    if *budget == 0 {
        return false;
    }
    *budget -= 1;
    // The matcher recurses over tree depth; a pathological
    // nesting (tens of thousands of parentheses in a small
    // source) must meet a bound, not the scheduler thread's
    // stack (review F-58).
    if depth > MAX_DEPTH {
        *depth_blown = true;
        return false;
    }
    if let Some((name, many)) = meta_of(pattern, pattern_source, placeholders) {
        if many {
            return false; // many-metavars are bound by sequence matching
        }
        return bind_single(&name, node, source, caps, budget);
    }
    if pattern.kind() != node.kind() {
        return false;
    }
    if pattern.child_count() == 0 {
        // A leaf: literal text must be identical (names, literals, tokens).
        return node_text(pattern, pattern_source) == node_text(node, source);
    }
    let pattern_children: Vec<tree_sitter::Node> = (0..pattern.child_count())
        .filter_map(|i| pattern.child(i as u32))
        .collect();
    let node_children: Vec<tree_sitter::Node> = (0..node.child_count())
        .filter_map(|i| node.child(i as u32))
        .collect();
    match_children(
        &pattern_children,
        pattern_source,
        &node_children,
        source,
        placeholders,
        caps,
        budget,
        depth,
        depth_blown,
    )
}

#[allow(clippy::too_many_arguments)]
fn match_children(
    pattern: &[tree_sitter::Node],
    pattern_source: &[u8],
    nodes: &[tree_sitter::Node],
    source: &[u8],
    placeholders: &HashMap<String, (String, bool)>,
    caps: &mut Captures,
    budget: &mut usize,
    depth: usize,
    depth_blown: &mut bool,
) -> bool {
    if pattern.is_empty() {
        return nodes.is_empty();
    }
    let head = pattern[0];
    if let Some((name, true)) = meta_of(head, pattern_source, placeholders) {
        // $$$NAME consumes a run of siblings; try every split, shortest
        // first, with capture state rolled back on failure (the Python
        // port's list matcher).
        let rest = pattern.len() - 1;
        if nodes.len() < rest {
            return false;
        }
        for take in 0..=(nodes.len() - rest) {
            let mut trial = caps.clone();
            // A many-capture binds *named* nodes only (the ast-grep
            // rule): anonymous separators — commas, semicolons —
            // are structure, not content, and the template's own
            // text re-renders them (review F-29).
            let texts: Vec<String> = nodes[..take]
                .iter()
                .filter(|child| child.is_named())
                .map(|child| node_text(*child, source).to_string())
                .collect();
            // Charge the trial's capture work to the budget
            // (review F-33).
            *budget = budget.saturating_sub(8 + texts.len().min(64));
            if *budget == 0 {
                return false;
            }
            if bind_many(&name, texts, &mut trial, budget)
                && match_children(
                    &pattern[1..],
                    pattern_source,
                    &nodes[take..],
                    source,
                    placeholders,
                    &mut trial,
                    budget,
                    depth,
                    depth_blown,
                )
            {
                *caps = trial;
                return true;
            }
        }
        return false;
    }
    if nodes.is_empty() {
        return false;
    }
    let mut trial = caps.clone();
    if match_node(
        head,
        pattern_source,
        nodes[0],
        source,
        placeholders,
        &mut trial,
        budget,
        depth + 1,
        depth_blown,
    ) && match_children(
        &pattern[1..],
        pattern_source,
        &nodes[1..],
        source,
        placeholders,
        &mut trial,
        budget,
        depth,
        depth_blown,
    ) {
        *caps = trial;
        return true;
    }
    false
}

/// (start_byte, end_byte, row, column, kind, text, captures as sorted
/// (name, is_many, joined_text) triples; many-captures join with "\n")
type AstMatchOut = (
    usize,
    usize,
    usize,
    usize,
    String,
    String,
    Vec<(String, bool, String)>,
);

fn captures_out(caps: &Captures) -> Vec<(String, bool, String)> {
    caps.iter()
        .map(|(name, capture)| match capture {
            Capture::Single(text) => (name.clone(), false, text.clone()),
            Capture::Many(texts) => (name.clone(), true, texts.join("\n")),
        })
        .collect()
}

/// A prepared pattern: (pattern tree, placeholder map, translated
/// pattern source).
type PreparedPattern = (tree_sitter::Tree, HashMap<String, (String, bool)>, String);

fn prepare_pattern(
    pattern: &str,
    lang: &tree_sitter::Language,
) -> Result<PreparedPattern, String> {
    if pattern.len() > MAX_PATTERN_BYTES {
        return Err("pattern exceeds the 64 KiB bound".to_string());
    }
    let (translated, placeholders) = translate(pattern);
    let tree = parse(&translated, lang)?;
    if tree.root_node().has_error() {
        return Err("pattern does not parse in the named language".to_string());
    }
    Ok((tree, placeholders, translated))
}

/// The pattern reduced to its effective node — or a refusal when the
/// pattern is not a single expression or statement. A multi-statement
/// pattern leaves the effective node at the grammar's program root,
/// which could only ever "match" a whole file; the Python port parsed
/// one snippet, so refuse rather than silently match nothing
/// (review F-3).
fn single_pattern_node<'a>(
    tree: &'a tree_sitter::Tree,
) -> Result<tree_sitter::Node<'a>, String> {
    let node = effective_pattern_node(tree);
    if matches!(node.kind(), "module" | "source" | "program" | "source_file") {
        return Err("the pattern must be a single expression or statement".to_string());
    }
    Ok(node)
}

/// Structural search: every node of `source` matching `pattern`.
#[rustler::nif(schedule = "DirtyCpu")]
fn ast_search(
    source: String,
    pattern: String,
    language_name: String,
) -> Result<(Vec<AstMatchOut>, bool), String> {
    if source.len() > MAX_SOURCE_BYTES {
        return Err("source exceeds the 4 MiB bound".to_string());
    }
    let lang = language(&language_name)?;
    let (pattern_tree, placeholders, pattern_source) = prepare_pattern(&pattern, &lang)?;
    let pattern_node = single_pattern_node(&pattern_tree)?;
    let tree = parse(&source, &lang)?;
    if tree.root_node().has_error() {
        return Err("source does not parse in the named language".to_string());
    }
    let source_bytes = source.as_bytes();
    let pattern_bytes = pattern_source.as_bytes();
    let mut matches = Vec::new();
    let mut core_truncated = false;
    // Past the cap the walk continues in probe mode (review F-40):
    // one further match proves truncation; a completed probe
    // proves the result exact — an exact-fit final match is not
    // reported as a truncation.
    let mut probing = false;
    let mut budget = MAX_MATCH_WORK;
    let mut text_bytes: usize = 0;
    let mut depth_blown = false;
    // The walk carries each node's depth alongside it (the stack
    // is the traversal state; depth rides for the F-58 bound).
    let mut stack = vec![(tree.root_node(), 0usize)];
    while let Some((node, depth)) = stack.pop() {
        let mut caps = Captures::new();
        if match_node(
            pattern_node,
            pattern_bytes,
            node,
            source_bytes,
            &placeholders,
            &mut caps,
            &mut budget,
            depth,
            &mut depth_blown,
        ) {
            if probing {
                core_truncated = true;
                break;
            }
            let position = node.start_position();
            let text = node_text(node, source_bytes).to_string();
            let captures = captures_out(&caps);
            let size = text.len()
                + captures
                    .iter()
                    .map(|(_, _, captured)| captured.len())
                    .sum::<usize>();
            if text_bytes + size > MAX_MATCH_TEXT_BYTES {
                // This match exists but cannot be materialized
                // within the byte cap — a genuine truncation
                // (review F-59).
                core_truncated = true;
                break;
            }
            text_bytes += size;
            matches.push((
                node.start_byte(),
                node.end_byte(),
                position.row,
                position.column,
                node.kind().to_string(),
                text,
                captures,
            ));
            if matches.len() >= MAX_MATCHES {
                probing = true;
            }
        }
        // Preorder: push children reversed so the walk visits in order.
        for i in (0..node.child_count()).rev() {
            if let Some(child) = node.child(i as u32) {
                stack.push((child, depth + 1));
            }
        }
        if depth_blown {
            return Err(format!(
                "source nests deeper than the {MAX_DEPTH}-level bound"
            ));
        }
        if budget == 0 {
            return Err(
                "match work bound exceeded: the pattern is too combinatorial for this source"
                    .to_string(),
            );
        }
    }
    matches.sort_by_key(|entry| (entry.0, entry.1));
    Ok((matches, core_truncated))
}

/// Render one rewrite template against a match's captures, substituting
/// the `$NAME` / `$$$NAME` tokens in the template text (many-captures
/// join with ", ", the list-splice shape for argument/element lists).
fn render_template(template: &str, caps: &Captures) -> Result<String, String> {
    let metas = scan_metas(template);
    let mut out = String::with_capacity(template.len());
    let mut pos = 0;
    for meta in &metas {
        out.push_str(&template[pos..meta.start]);
        match caps.get(&meta.name) {
            Some(Capture::Single(text)) if !meta.many => out.push_str(text),
            Some(Capture::Many(texts)) if meta.many => out.push_str(&texts.join(", ")),
            Some(Capture::Many(_)) => {
                return Err(format!(
                    "replacement metavar ${} captured a node list but was used as a single node",
                    meta.name
                ));
            }
            Some(Capture::Single(_)) => {
                return Err(format!(
                    "replacement metavar $$${} (many) captured a single node, not a node list",
                    meta.name
                ));
            }
            None => {
                return Err(format!(
                    "replacement metavar ${} was not captured by the pattern",
                    meta.name
                ));
            }
        }
        pos = meta.end;
    }
    out.push_str(&template[pos..]);
    Ok(out)
}

/// Structural rewrite: replace every topmost match of `pattern` with the
/// rendered `replacement`; returns (new_source, replacement_count).
#[rustler::nif(schedule = "DirtyCpu")]
fn ast_rewrite(
    source: String,
    pattern: String,
    replacement: String,
    language_name: String,
) -> Result<(String, usize), String> {
    if source.len() > MAX_SOURCE_BYTES {
        return Err("source exceeds the 4 MiB bound".to_string());
    }
    if replacement.len() > MAX_PATTERN_BYTES {
        return Err("replacement exceeds the 64 KiB bound".to_string());
    }
    let lang = language(&language_name)?;
    let (pattern_tree, placeholders, pattern_source) = prepare_pattern(&pattern, &lang)?;
    let pattern_node = single_pattern_node(&pattern_tree)?;
    // The template must parse too (the Python port parsed it as a snippet).
    let (translated_template, _) = translate(&replacement);
    let template_tree = parse(&translated_template, &lang)?;
    if template_tree.root_node().has_error() {
        return Err("replacement does not parse in the named language".to_string());
    }
    let tree = parse(&source, &lang)?;
    if tree.root_node().has_error() {
        return Err("source does not parse in the named language".to_string());
    }
    let source_bytes = source.as_bytes();
    let pattern_bytes = pattern_source.as_bytes();
    let mut splices: Vec<(usize, usize, String)> = Vec::new();
    // A recursive tree walk: the pattern context travels whole
    // rather than behind a one-off struct.
    #[allow(clippy::too_many_arguments)]
    fn visit(
        node: tree_sitter::Node,
        pattern_node: tree_sitter::Node,
        pattern_bytes: &[u8],
        source_bytes: &[u8],
        placeholders: &HashMap<String, (String, bool)>,
        replacement: &str,
        splices: &mut Vec<(usize, usize, String)>,
        budget: &mut usize,
        depth: usize,
        depth_blown: &mut bool,
    ) -> Result<(), String> {
        if *budget == 0 {
            return Err(
                "match work bound exceeded: the pattern is too combinatorial for this source"
                    .to_string(),
            );
        }
        if depth > MAX_DEPTH {
            return Err(format!(
                "source nests deeper than the {MAX_DEPTH}-level bound"
            ));
        }
        let mut caps = Captures::new();
        if match_node(
            pattern_node,
            pattern_bytes,
            node,
            source_bytes,
            placeholders,
            &mut caps,
            budget,
            depth,
            depth_blown,
        ) {
            // Topmost match wins; do not descend into it.
            let rendered = render_template(replacement, &caps)?;
            splices.push((node.start_byte(), node.end_byte(), rendered));
            return Ok(());
        }
        if *depth_blown {
            return Err(format!(
                "source nests deeper than the {MAX_DEPTH}-level bound"
            ));
        }
        for i in 0..node.child_count() {
            if let Some(child) = node.child(i as u32) {
                visit(
                    child,
                    pattern_node,
                    pattern_bytes,
                    source_bytes,
                    placeholders,
                    replacement,
                    splices,
                    budget,
                    depth + 1,
                    depth_blown,
                )?;
            }
        }
        Ok(())
    }
    let mut budget = MAX_MATCH_WORK;
    let mut depth_blown = false;
    visit(
        tree.root_node(),
        pattern_node,
        pattern_bytes,
        source_bytes,
        &placeholders,
        &replacement,
        &mut splices,
        &mut budget,
        0,
        &mut depth_blown,
    )?;
    let count = splices.len();
    let mut out = source.clone();
    for (start, end, text) in splices.iter().rev() {
        out.replace_range(*start..*end, text);
    }
    Ok((out, count))
}

// ---------------------------------------------------------------------------
// Solana anchor: canonical payload + SHA-256 (construct / verify only)

/// Escape exactly as the Python build's `json.dumps(...,
/// ensure_ascii=True)` did (review F-9): the short escapes, `\uXXXX`
/// for every other control character and for DEL, and `\uXXXX` (with
/// a surrogate pair past the BMP) for all non-ASCII. Anything looser
/// diverges from the Python canonical form, and with it the hash, for
/// non-ASCII field values.
fn json_escape(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            ch if (ch as u32) < 0x20 || (ch as u32) >= 0x7f => {
                let code = ch as u32;
                if code <= 0xffff {
                    out.push_str(&format!("\\u{code:04x}"));
                } else {
                    let v = code - 0x1_0000;
                    out.push_str(&format!(
                        "\\u{:04x}\\u{:04x}",
                        0xd800 + (v >> 10),
                        0xdc00 + (v & 0x3ff)
                    ));
                }
            }
            ch => out.push(ch),
        }
    }
    out
}

fn anchor_validate(
    content_hash: &str,
    timestamp: &str,
    correlation_id: &str,
    task_id: &str,
    programme_id: &str,
) -> Result<(), String> {
    let hex_ok = content_hash.len() == 64
        && content_hash
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte));
    if !hex_ok {
        return Err("content_hash must be 64 lowercase hex characters".to_string());
    }
    for (field, value) in [
        ("timestamp", timestamp),
        ("correlation_id", correlation_id),
        ("task_id", task_id),
        ("programme_id", programme_id),
    ] {
        if value.trim().is_empty() {
            return Err(format!("{field} must be a non-empty string"));
        }
    }
    Ok(())
}

/// The canonical form: JSON, keys sorted, no insignificant whitespace —
/// `anchor_payload.canonical_json` in the shelved Python build.
fn anchor_canonical(
    content_hash: &str,
    timestamp: &str,
    correlation_id: &str,
    task_id: &str,
    programme_id: &str,
) -> String {
    format!(
        "{{\"content_hash\":\"{}\",\"correlation_id\":\"{}\",\"payload_version\":1,\"programme_id\":\"{}\",\"task_id\":\"{}\",\"timestamp\":\"{}\"}}",
        json_escape(content_hash),
        json_escape(correlation_id),
        json_escape(programme_id),
        json_escape(task_id),
        json_escape(timestamp)
    )
}

/// Build the canonical form and its SHA-256 anchor hash.
/// Returns (canonical_json, anchor_hash).
#[rustler::nif(schedule = "DirtyCpu")]
fn anchor_build(
    content_hash: String,
    timestamp: String,
    correlation_id: String,
    task_id: String,
    programme_id: String,
) -> Result<(String, String), String> {
    anchor_validate(
        &content_hash,
        &timestamp,
        &correlation_id,
        &task_id,
        &programme_id,
    )?;
    let canonical = anchor_canonical(
        &content_hash,
        &timestamp,
        &correlation_id,
        &task_id,
        &programme_id,
    );
    let hash = sha256_hex(canonical.as_bytes());
    Ok((canonical, hash))
}

/// Re-derive the canonical form + hash and compare with `expected`.
/// Returns (verified, derived_hash, canonical_json).
#[rustler::nif(schedule = "DirtyCpu")]
fn anchor_verify(
    content_hash: String,
    timestamp: String,
    correlation_id: String,
    task_id: String,
    programme_id: String,
    expected: String,
) -> Result<(bool, String, String), String> {
    anchor_validate(
        &content_hash,
        &timestamp,
        &correlation_id,
        &task_id,
        &programme_id,
    )?;
    let canonical = anchor_canonical(
        &content_hash,
        &timestamp,
        &correlation_id,
        &task_id,
        &programme_id,
    );
    let derived = sha256_hex(canonical.as_bytes());
    // Constant-time comparison (review F-9): the expected hash is
    // caller-supplied, but prefix agreement is not leaked either.
    let verified = derived.len() == expected.len()
        && derived
            .bytes()
            .zip(expected.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0;
    Ok((verified, derived, canonical))
}

// ---------------------------------------------------------------------------
// Checkpoint / rewind core: confined file-set snapshot, diff, restore

const MAX_CKPT_FILES: usize = 10_000;
const MAX_CKPT_FILE_BYTES: u64 = 64 * 1024 * 1024;
const MAX_CKPT_TOTAL_BYTES: u64 = 512 * 1024 * 1024;
/// The snapshot store's own directory name under the root; never tracked.
const STORE_DIR_NAME: &str = ".cosmo-checkpoints";

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        out.push_str(&format!("{byte:02x}"));
    }
    out
}

fn hex_decode(text: &str) -> Result<Vec<u8>, String> {
    if !text.len().is_multiple_of(2) {
        return Err("corrupt manifest: odd hex length".to_string());
    }
    let mut out = Vec::with_capacity(text.len() / 2);
    for pair in text.as_bytes().chunks(2) {
        let digit = |byte: u8| -> Result<u8, String> {
            match byte {
                b'0'..=b'9' => Ok(byte - b'0'),
                b'a'..=b'f' => Ok(byte - b'a' + 10),
                _ => Err("corrupt manifest: bad hex".to_string()),
            }
        };
        out.push(digit(pair[0])? * 16 + digit(pair[1])?);
    }
    Ok(out)
}

/// Validate a caller-supplied relative path and split it into components.
/// Absolute paths, `..`, and empty components are refused — the set a
/// checkpoint may touch is strictly under the root.
fn rel_components(rel: &str) -> Result<Vec<String>, String> {
    if rel.is_empty() || rel.starts_with('/') {
        return Err(format!("path must be relative to the root: {rel:?}"));
    }
    let mut parts = Vec::new();
    for part in rel.split('/') {
        match part {
            "" | "." => return Err(format!("path has an empty component: {rel:?}")),
            ".." => return Err(format!("path escapes the root: {rel:?}")),
            name => parts.push(name.to_string()),
        }
    }
    Ok(parts)
}

fn join_rel(root: &Path, rel: &str) -> Result<PathBuf, String> {
    let mut path = root.to_path_buf();
    for part in rel_components(rel)? {
        path.push(part);
    }
    Ok(path)
}

/// Refuse if any component of `path` (below the root) is a symlink.
fn refuse_symlink_components(root: &Path, path: &Path) -> Result<(), String> {
    let mut current = root.to_path_buf();
    let relative = path
        .strip_prefix(root)
        .map_err(|_| "path outside the root".to_string())?;
    for component in relative.components() {
        if let Component::Normal(name) = component {
            current.push(name);
            let metadata = fs::symlink_metadata(&current)
                .map_err(|error| format!("cannot stat {}: {error}", current.display()))?;
            if metadata.file_type().is_symlink() {
                return Err(format!(
                    "refusing to follow a symlink: {}",
                    current.display()
                ));
            }
        }
    }
    Ok(())
}

/// Refuse if any *existing* component of `path` below the root is a
/// symlink; a missing component ends the walk (nothing below it can
/// exist yet). Restore uses this where the stricter
/// `refuse_symlink_components` cannot: a restore target may not
/// exist yet.
/// Pre-flight the target's shape (review F-57): every existing
/// ancestor under the root must be a directory (a regular file
/// where a directory belongs makes the write fail mid-pass) and
/// the leaf, when it exists, must not be a directory. Missing
/// components end the walk — they are created in the write pass.
fn refuse_misshapen_target(root: &Path, path: &Path, rel: &str) -> Result<(), String> {
    let relative = path
        .strip_prefix(root)
        .map_err(|_| "path outside the root".to_string())?;
    let components: Vec<_> = relative.components().collect();
    let mut current = root.to_path_buf();
    for (index, component) in components.iter().enumerate() {
        if let Component::Normal(name) = component {
            current.push(name);
            match fs::symlink_metadata(&current) {
                Ok(metadata) => {
                    let leaf = index + 1 == components.len();
                    if leaf && metadata.is_dir() {
                        return Err(format!(
                            "refusing to restore over a directory: {rel}"
                        ));
                    }
                    if !leaf && !metadata.is_dir() {
                        return Err(format!(
                            "restore target's parent is not a directory: {rel}"
                        ));
                    }
                }
                Err(_) => break,
            }
        }
    }
    Ok(())
}

fn refuse_existing_symlink_components(root: &Path, path: &Path) -> Result<(), String> {
    let mut current = root.to_path_buf();
    let relative = path
        .strip_prefix(root)
        .map_err(|_| "path outside the root".to_string())?;
    for component in relative.components() {
        if let Component::Normal(name) = component {
            current.push(name);
            match fs::symlink_metadata(&current) {
                Ok(metadata) => {
                    if metadata.file_type().is_symlink() {
                        return Err(format!(
                            "refusing to follow a symlink: {}",
                            current.display()
                        ));
                    }
                }
                Err(_) => break,
            }
        }
    }
    Ok(())
}

/// Expand the tracked set: files stay files, directories walk
/// recursively (sorted, for determinism). The store directory and any
/// symlink are refused/skipped per the rules noted inline.
fn expand_set(root: &Path, rel_paths: &[String]) -> Result<Vec<String>, String> {
    let mut files = BTreeSet::new();
    for rel in rel_paths {
        if rel == STORE_DIR_NAME || rel.starts_with(&format!("{STORE_DIR_NAME}/")) {
            return Err("the checkpoint store itself cannot be tracked".to_string());
        }
        let path = join_rel(root, rel)?;
        let metadata = fs::symlink_metadata(&path)
            .map_err(|error| format!("cannot stat {rel}: {error}"))?;
        if metadata.file_type().is_symlink() {
            return Err(format!("refusing to track a symlink: {rel}"));
        }
        if metadata.is_file() {
            files.insert(rel.clone());
        } else if metadata.is_dir() {
            expand_dir(root, &path, rel, &mut files)?;
        } else {
            return Err(format!("not a regular file or directory: {rel}"));
        }
        if files.len() > MAX_CKPT_FILES {
            return Err(format!(
                "tracked set exceeds the {MAX_CKPT_FILES} file bound"
            ));
        }
    }
    Ok(files.into_iter().collect())
}

fn expand_dir(
    root: &Path,
    dir: &Path,
    rel_prefix: &str,
    files: &mut BTreeSet<String>,
) -> Result<(), String> {
    let mut entries: Vec<(String, PathBuf)> = Vec::new();
    let read = fs::read_dir(dir).map_err(|error| format!("cannot list {rel_prefix}: {error}"))?;
    for entry in read {
        let entry = entry.map_err(|error| format!("cannot list {rel_prefix}: {error}"))?;
        // Refuse a non-UTF-8 name rather than lossy-convert it
        // (review F-41): the converted path would not round-trip
        // to the real file.
        let name = entry
            .file_name()
            .to_str()
            .ok_or_else(|| {
                format!("a non-UTF-8 file name under {rel_prefix} cannot be tracked")
            })?
            .to_owned();
        entries.push((name, entry.path()));
    }
    entries.sort();
    for (name, path) in entries {
        let rel = format!("{rel_prefix}/{name}");
        if rel_prefix == STORE_DIR_NAME || rel.starts_with(&format!("{STORE_DIR_NAME}/")) {
            continue; // the store never tracks itself
        }
        let _ = root;
        let metadata = fs::symlink_metadata(&path)
            .map_err(|error| format!("cannot stat {rel}: {error}"))?;
        if metadata.file_type().is_symlink() {
            return Err(format!("refusing to track a symlink: {rel}"));
        }
        if metadata.is_file() {
            files.insert(rel);
        } else if metadata.is_dir() {
            expand_dir(root, &path, &rel, files)?;
        } else {
            // A fifo/socket/device in a tracked directory refuses
            // (review F-41): silently skipping it would make the
            // snapshot quietly incomplete.
            return Err(format!("not a regular file or directory: {rel}"));
        }
        if files.len() > MAX_CKPT_FILES {
            return Err(format!(
                "tracked set exceeds the {MAX_CKPT_FILES} file bound"
            ));
        }
    }
    Ok(())
}

struct Manifest {
    roots: Vec<String>,
    /// rel path -> (sha256 hex, size)
    files: BTreeMap<String, (String, u64)>,
}

fn manifest_path(store: &Path, label: &str) -> PathBuf {
    store.join(label).join("manifest.txt")
}

fn write_manifest(store: &Path, label: &str, manifest: &Manifest) -> Result<(), String> {
    let mut text = String::new();
    for root in &manifest.roots {
        text.push_str(&format!("R {}\n", hex_encode(root.as_bytes())));
    }
    for (rel, (hash, size)) in &manifest.files {
        text.push_str(&format!("F {} {} {}\n", hex_encode(rel.as_bytes()), hash, size));
    }
    let dir = store.join(label);
    fs::create_dir_all(&dir).map_err(|error| format!("cannot create snapshot dir: {error}"))?;
    fs::write(manifest_path(store, label), text)
        .map_err(|error| format!("cannot write manifest: {error}"))
}

fn read_manifest(store: &Path, label: &str) -> Result<Manifest, String> {
    let text = fs::read_to_string(manifest_path(store, label))
        .map_err(|_| format!("unknown checkpoint label: {label}"))?;
    let mut manifest = Manifest {
        roots: Vec::new(),
        files: BTreeMap::new(),
    };
    for line in text.lines() {
        let mut parts = line.split(' ');
        match parts.next() {
            Some("R") => {
                let hex = parts.next().ok_or("corrupt manifest: root line")?;
                let rel = String::from_utf8(hex_decode(hex)?)
                    .map_err(|_| "corrupt manifest: root path is not UTF-8")?;
                manifest.roots.push(rel);
            }
            Some("F") => {
                let hex = parts.next().ok_or("corrupt manifest: file line")?;
                let rel = String::from_utf8(hex_decode(hex)?)
                    .map_err(|_| "corrupt manifest: file path is not UTF-8")?;
                let hash = parts
                    .next()
                    .ok_or("corrupt manifest: missing hash")?
                    .to_string();
                let size: u64 = parts
                    .next()
                    .ok_or("corrupt manifest: missing size")?
                    .parse()
                    .map_err(|_| "corrupt manifest: bad size")?;
                manifest.files.insert(rel, (hash, size));
            }
            _ => return Err("corrupt manifest: unknown line".to_string()),
        }
    }
    Ok(manifest)
}

fn hash_file(path: &Path) -> Result<(String, u64), String> {
    let metadata =
        fs::metadata(path).map_err(|error| format!("cannot stat {}: {error}", path.display()))?;
    if metadata.len() > MAX_CKPT_FILE_BYTES {
        return Err(format!(
            "file exceeds the snapshot size bound: {}",
            path.display()
        ));
    }
    let bytes = fs::read(path).map_err(|error| format!("cannot read {}: {error}", path.display()))?;
    Ok((sha256_hex(&bytes), bytes.len() as u64))
}

/// A checkpoint diff's four sets: (same, changed, missing, added)
/// relative paths, each sorted.
type CkptDiff = (Vec<String>, Vec<String>, Vec<String>, Vec<String>);

/// The tracked set's current state against a manifest.
fn diff_against(root: &Path, manifest: &Manifest) -> Result<CkptDiff, String> {
    let mut same = Vec::new();
    let mut changed = Vec::new();
    let mut missing = Vec::new();
    for (rel, (hash, _size)) in &manifest.files {
        let path = join_rel(root, rel)?;
        match fs::symlink_metadata(&path) {
            Ok(metadata) if metadata.is_file() && !metadata.file_type().is_symlink() => {
                let (current, _) = hash_file(&path)?;
                if current == *hash {
                    same.push(rel.clone());
                } else {
                    changed.push(rel.clone());
                }
            }
            Ok(_) => changed.push(rel.clone()),
            Err(_) => missing.push(rel.clone()),
        }
    }
    // Deduplicated (review F-48): overlapping manifest roots must
    // not report the same added file twice.
    let mut added = BTreeSet::new();
    for root_rel in &manifest.roots {
        // A captured root that no longer exists contributes no
        // added files — its manifest files already read as missing
        // above (review F-26). Any other expansion failure (a
        // symlink where the root stood, an unreadable directory)
        // still refuses: the diff must not guess.
        if fs::symlink_metadata(join_rel(root, root_rel)?).is_err() {
            continue;
        }
        for rel in expand_set(root, std::slice::from_ref(root_rel))? {
            if !manifest.files.contains_key(&rel) {
                added.insert(rel);
            }
        }
    }
    Ok((same, changed, missing, added.into_iter().collect()))
}

/// Expand the tracked set (walk only). The Elixir policy layer checks
/// every returned path before a capture or restore is allowed to run.
#[rustler::nif(schedule = "DirtyIo")]
fn ckpt_expand(root: String, rel_paths: Vec<String>) -> Result<Vec<String>, String> {
    expand_set(Path::new(&root), &rel_paths)
}

/// Snapshot the tracked set under `label` in `store` (content-addressed
/// blobs + manifest). Returns (file_count, total_bytes).
#[rustler::nif(schedule = "DirtyIo")]
fn ckpt_capture(
    root: String,
    store: String,
    label: String,
    rel_paths: Vec<String>,
) -> Result<(usize, u64), String> {
    let root = Path::new(&root);
    let store = Path::new(&store);
    if read_manifest(store, &label).is_ok() {
        return Err(format!("checkpoint {label:?} already exists"));
    }
    let files = expand_set(root, &rel_paths)?;
    let blob_dir = store.join(&label).join("blobs");
    fs::create_dir_all(&blob_dir)
        .map_err(|error| format!("cannot create blob dir: {error}"))?;
    let mut manifest = Manifest {
        roots: rel_paths,
        files: BTreeMap::new(),
    };
    let mut total: u64 = 0;
    for rel in &files {
        let path = join_rel(root, rel)?;
        refuse_symlink_components(root, &path)?;
        // Stat before reading (review F-27): the size bound must
        // gate the allocation, not follow it. The post-read check
        // stays for a file that grows between the two.
        let metadata =
            fs::metadata(&path).map_err(|error| format!("cannot stat {rel}: {error}"))?;
        if metadata.len() > MAX_CKPT_FILE_BYTES {
            return Err(format!("file exceeds the snapshot size bound: {rel}"));
        }
        let bytes =
            fs::read(&path).map_err(|error| format!("cannot read {rel}: {error}"))?;
        if bytes.len() as u64 > MAX_CKPT_FILE_BYTES {
            return Err(format!("file exceeds the snapshot size bound: {rel}"));
        }
        total += bytes.len() as u64;
        if total > MAX_CKPT_TOTAL_BYTES {
            return Err("snapshot exceeds the total size bound".to_string());
        }
        let hash = sha256_hex(&bytes);
        let blob = blob_dir.join(&hash);
        // An existing blob is reused only if it verifies — size
        // and hash (review F-28): a truncated or corrupt blob left
        // by an interrupted capture must not be trusted by name.
        let reuse = match fs::read(&blob) {
            Ok(existing) => {
                existing.len() as u64 == bytes.len() as u64 && sha256_hex(&existing) == hash
            }
            Err(_) => false,
        };
        if !reuse {
            fs::write(&blob, &bytes).map_err(|error| format!("cannot write blob: {error}"))?;
        }
        manifest
            .files
            .insert(rel.clone(), (hash, bytes.len() as u64));
    }
    let count = manifest.files.len();
    write_manifest(store, &label, &manifest)?;
    Ok((count, total))
}

/// The labels of every snapshot in the store, sorted.
#[rustler::nif(schedule = "DirtyIo")]
fn ckpt_list(store: String) -> Result<Vec<String>, String> {
    let store = Path::new(&store);
    let mut labels = Vec::new();
    if store.is_dir() {
        let read =
            fs::read_dir(store).map_err(|error| format!("cannot list the store: {error}"))?;
        for entry in read {
            let entry = entry.map_err(|error| format!("cannot list the store: {error}"))?;
            if entry.path().join("manifest.txt").is_file() {
                labels.push(entry.file_name().to_string_lossy().into_owned());
            }
        }
    }
    labels.sort();
    Ok(labels)
}

/// One checkpoint's manifest paths (the policy layer checks these
/// before a restore) plus its diff against the current tree:
/// (manifest_files, same, changed, missing, added).
type CkptStatusOut = (Vec<String>, Vec<String>, Vec<String>, Vec<String>, Vec<String>);

#[rustler::nif(schedule = "DirtyIo")]
fn ckpt_status(root: String, store: String, label: String) -> Result<CkptStatusOut, String> {
    let root = Path::new(&root);
    let manifest = read_manifest(Path::new(&store), &label)?;
    let (same, changed, missing, added) = diff_against(root, &manifest)?;
    let manifest_files: Vec<String> = manifest.files.keys().cloned().collect();
    Ok((manifest_files, same, changed, missing, added))
}

/// Restore the named checkpoint byte-for-byte: files that existed are
/// rewritten, files absent at checkpoint time are removed (the Python
/// `CheckpointManager.rewind`). Returns (restored, removed).
#[rustler::nif(schedule = "DirtyIo")]
fn ckpt_restore(
    root: String,
    store: String,
    label: String,
) -> Result<(usize, usize), String> {
    let root = Path::new(&root);
    let store = Path::new(&store);
    let manifest = read_manifest(store, &label)?;
    let blob_dir = store.join(&label).join("blobs");
    // Pass 1 — read and verify every blob (present, and true to
    // the manifest's hash and size), holding the verified bytes:
    // the store is content-addressed, so a restore that did not
    // check would land corrupt bytes silently (review F-10), and
    // the write pass lands exactly the bytes that verified rather
    // than re-reading them (review F-50). Nothing is touched yet.
    let mut verified: Vec<(&String, Vec<u8>)> = Vec::new();
    let mut held: u64 = 0;
    for (rel, (hash, size)) in &manifest.files {
        let bytes = fs::read(blob_dir.join(hash))
            .map_err(|_| format!("snapshot blob missing for {rel}; nothing was restored"))?;
        if bytes.len() as u64 != *size || sha256_hex(&bytes) != *hash {
            return Err(format!(
                "snapshot blob for {rel} fails its integrity check; nothing was restored"
            ));
        }
        held += bytes.len() as u64;
        if held > MAX_CKPT_TOTAL_BYTES {
            return Err("snapshot exceeds the total size bound".to_string());
        }
        verified.push((rel, bytes));
    }
    let (_same, _changed, _missing, added) = diff_against(root, &manifest)?;
    // Pass 2 — pre-flight every target chain before writing
    // anything (review F-36): a refusal anywhere in the set leaves
    // the whole tree untouched, not half-restored. Never write
    // through a symlink: a linked component in a target's chain
    // would land the bytes outside the root (review F-10).
    // Missing components are fine — they are created as real
    // directories in the write pass.
    for (rel, _) in &verified {
        let path = join_rel(root, rel)?;
        refuse_existing_symlink_components(root, &path)?;
        refuse_misshapen_target(root, &path, rel)?;
        if let Ok(metadata) = fs::symlink_metadata(&path) {
            if metadata.file_type().is_symlink() {
                return Err(format!("refusing to overwrite a symlink: {rel}"));
            }
        }
    }
    for rel in &added {
        let path = join_rel(root, rel)?;
        // Unlinking never follows the leaf itself, but a linked
        // ancestor would resolve the deletion outside the root.
        if let Some(parent) = path.parent() {
            refuse_existing_symlink_components(root, parent)?;
        }
    }
    // Pass 3 — write the verified bytes, then remove the additions.
    let mut restored = 0;
    for (rel, bytes) in &verified {
        let path = join_rel(root, rel)?;
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)
                .map_err(|error| format!("cannot create directory for {rel}: {error}"))?;
            refuse_symlink_components(root, parent)?;
        }
        fs::write(&path, bytes).map_err(|error| format!("cannot restore {rel}: {error}"))?;
        restored += 1;
    }
    let mut removed = 0;
    for rel in &added {
        let path = join_rel(root, rel)?;
        fs::remove_file(&path).map_err(|error| format!("cannot remove {rel}: {error}"))?;
        removed += 1;
    }
    Ok((restored, removed))
}

// ---------------------------------------------------------------------------
// mob_* compute four

fn confined_file_size(root: &Path, rel: &str) -> Result<u64, String> {
    let path = join_rel(root, rel)?;
    refuse_symlink_components(root, &path)?;
    let metadata =
        fs::metadata(&path).map_err(|_| format!("not a file under this root: {rel}"))?;
    if !metadata.is_file() {
        return Err(format!("not a file under this root: {rel}"));
    }
    Ok(metadata.len())
}

/// Byte delta between two artefact files under `root`.
/// Returns (before_bytes, after_bytes, delta_bytes, delta_pct | nil).
#[rustler::nif(schedule = "DirtyIo")]
fn mob_artifact_delta(
    root: String,
    before_rel: String,
    after_rel: String,
) -> Result<(u64, u64, i64, Option<f64>), String> {
    let root = Path::new(&root);
    let before = confined_file_size(root, &before_rel)?;
    let after = confined_file_size(root, &after_rel)?;
    let delta = after as i64 - before as i64;
    let pct = if before == 0 {
        None
    } else {
        Some((delta as f64 / before as f64 * 100.0 * 100.0).round() / 100.0)
    };
    Ok((before, after, delta, pct))
}

/// Count `<issue` tags (the Python `ISSUE_TAG_PATTERN`: `<issue`
/// followed by whitespace, `/` or `>`).
fn count_issue_tags(text: &str) -> usize {
    let bytes = text.as_bytes();
    let mut count = 0;
    let mut i = 0;
    while i + 6 < bytes.len() {
        if &bytes[i..i + 6] == b"<issue"
            && matches!(bytes[i + 6], b' ' | b'\t' | b'\n' | b'\r' | b'/' | b'>')
        {
            count += 1;
            i += 6;
        } else {
            i += 1;
        }
    }
    count
}

/// Every `id="..."` value in the text (the Python baseline regex).
fn extract_ids(text: &str) -> BTreeSet<String> {
    let mut ids = BTreeSet::new();
    let bytes = text.as_bytes();
    let mut i = 0;
    while i + 4 < bytes.len() {
        if &bytes[i..i + 4] == b"id=\"" {
            let start = i + 4;
            let mut end = start;
            while end < bytes.len() && bytes[end] != b'"' {
                end += 1;
            }
            if end < bytes.len() && end > start {
                ids.insert(text[start..end].to_string());
            }
            i = end;
        } else {
            i += 1;
        }
    }
    ids
}

/// Lint baseline diff over two baseline texts:
/// (issues_before, issues_after, new_ids, removed_ids).
#[rustler::nif(schedule = "DirtyCpu")]
fn mob_lint_diff(
    base_text: String,
    head_text: String,
) -> NifResult<(usize, usize, Vec<String>, Vec<String>)> {
    if base_text.len() > MAX_DIFF_BYTES || head_text.len() > MAX_DIFF_BYTES {
        return Err(rustler::Error::BadArg);
    }
    let base_ids = extract_ids(&base_text);
    let head_ids = extract_ids(&head_text);
    Ok((
        count_issue_tags(&base_text),
        count_issue_tags(&head_text),
        head_ids.difference(&base_ids).cloned().collect(),
        base_ids.difference(&head_ids).cloned().collect(),
    ))
}

/// The first `NS…UsageDescription` key on a line, if any (the Python
/// usage-key regex shape: `NS` + letters + `UsageDescription`).
fn usage_key_in(line: &str) -> Option<String> {
    // The Python regex `NS[A-Za-z]+UsageDescription` backtracks: the
    // letter run gives characters back until the literal suffix fits.
    let bytes = line.as_bytes();
    let mut i = 0;
    while i + 2 < bytes.len() {
        if &bytes[i..i + 2] == b"NS" {
            let mut end = i + 3; // [A-Za-z]+ takes at least one character
            while end < bytes.len() && bytes[end - 1].is_ascii_alphabetic() {
                if line[end..].starts_with("UsageDescription") {
                    return Some(line[i..end + "UsageDescription".len()].to_string());
                }
                end += 1;
            }
            i += 2;
        } else {
            i += 1;
        }
    }
    None
}

/// An entitlement key on a diff line whose content (after the sign and
/// optional whitespace) is `<key>com.apple.…</key>`.
fn entitlement_key_in(content: &str) -> Option<String> {
    let trimmed = content.trim_start();
    let inner = trimmed.strip_prefix("<key>")?.strip_suffix("</key>")?;
    if inner.starts_with("com.apple.")
        && inner
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'.' || byte == b'-')
    {
        Some(inner.to_string())
    } else {
        None
    }
}

/// An entitlement scan's four sets: (usage_added, usage_removed,
/// entitlements_added, entitlements_removed).
type EntitlementScan = (Vec<String>, Vec<String>, Vec<String>, Vec<String>);

/// Entitlement / usage-description diff over unified-diff text.
#[rustler::nif(schedule = "DirtyCpu")]
fn mob_entitlements_scan(diff_text: String) -> NifResult<EntitlementScan> {
    if diff_text.len() > MAX_DIFF_BYTES {
        return Err(rustler::Error::BadArg);
    }
    let mut usage_added = BTreeSet::new();
    let mut usage_removed = BTreeSet::new();
    let mut ent_added = BTreeSet::new();
    let mut ent_removed = BTreeSet::new();
    for line in diff_text.lines() {
        if let Some(content) = line.strip_prefix('+') {
            if !line.starts_with("+++") {
                if let Some(key) = usage_key_in(content) {
                    usage_added.insert(key);
                }
            }
            if let Some(key) = entitlement_key_in(content) {
                ent_added.insert(key);
            }
        } else if let Some(content) = line.strip_prefix('-') {
            if !line.starts_with("---") {
                if let Some(key) = usage_key_in(content) {
                    usage_removed.insert(key);
                }
            }
            if let Some(key) = entitlement_key_in(content) {
                ent_removed.insert(key);
            }
        }
    }
    Ok((
        usage_added.into_iter().collect(),
        usage_removed.into_iter().collect(),
        ent_added.into_iter().collect(),
        ent_removed.into_iter().collect(),
    ))
}

const PRIVATE_API_MARKERS: &[&str] = &[
    "dlopen(",
    "dlsym(",
    "NSSelectorFromString",
    "performSelector",
    "_UIBackdropView",
    "objc_msgSend",
];
const STOREKIT_MARKERS: &[&str] = &[
    "StoreKit",
    "SKProduct",
    "Product.products",
    "Transaction.updates",
];
const ACCOUNT_MARKERS: &[&str] = &[
    "deleteAccount",
    "delete account",
    "Account deletion",
    "DeleteAccount",
];

/// App Review risk scan over unified-diff text: the risk keys found in
/// added lines, in the Python original's reporting order.
#[rustler::nif(schedule = "DirtyCpu")]
fn mob_risk_scan(diff_text: String) -> NifResult<Vec<String>> {
    if diff_text.len() > MAX_DIFF_BYTES {
        return Err(rustler::Error::BadArg);
    }
    let added: String = diff_text
        .lines()
        .filter(|line| line.starts_with('+') && !line.starts_with("+++"))
        .collect::<Vec<_>>()
        .join("\n");
    let mut risks = Vec::new();
    if usage_key_in(&added).is_some() {
        risks.push("permission".to_string());
    }
    if PRIVATE_API_MARKERS.iter().any(|m| added.contains(m)) {
        risks.push("private_api".to_string());
    }
    if STOREKIT_MARKERS.iter().any(|m| added.contains(m)) {
        risks.push("purchases".to_string());
    }
    if ACCOUNT_MARKERS.iter().any(|m| added.contains(m)) {
        risks.push("account_deletion".to_string());
    }
    if added.contains("NSLocationAlwaysAndWhenInUseUsageDescription")
        || added.contains("NSLocationAlwaysUsageDescription")
    {
        risks.push("always_location".to_string());
    }
    Ok(risks)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn metas_scan_single_many_and_anonymous() {
        let metas = scan_metas("f($A, $$$REST) + $_");
        assert_eq!(metas.len(), 3);
        assert_eq!(metas[0].name, "A");
        assert!(!metas[0].many);
        assert_eq!(metas[1].name, "REST");
        assert!(metas[1].many);
        assert_eq!(metas[2].name, "_");
    }

    #[test]
    fn anchor_canonical_form_is_sorted_and_compact() {
        let canonical = anchor_canonical(
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "2026-12-29T00:00:00Z",
            "corr-1",
            "task-1",
            "prog-1",
        );
        assert_eq!(
            canonical,
            "{\"content_hash\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"correlation_id\":\"corr-1\",\"payload_version\":1,\"programme_id\":\"prog-1\",\"task_id\":\"task-1\",\"timestamp\":\"2026-12-29T00:00:00Z\"}"
        );
        // SHA-256 of "abc" is a fixed public test vector.
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn anchor_validation_refuses_bad_content_hash() {
        assert!(anchor_validate("XYZ", "t", "c", "ta", "p").is_err());
        assert!(anchor_validate(
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            " ",
            "c",
            "ta",
            "p"
        )
        .is_err());
    }

    #[test]
    fn issue_tags_and_ids() {
        let text = "<issue id=\"A\" severity=\"x\"/><issue\n id=\"B\"/><issues id=\"C\"/>";
        assert_eq!(count_issue_tags(text), 2);
        let ids = extract_ids(text);
        assert!(ids.contains("A") && ids.contains("B") && ids.contains("C"));
    }

    #[test]
    fn usage_key_shape() {
        assert_eq!(
            usage_key_in("let k = \"NSCameraUsageDescription\""),
            Some("NSCameraUsageDescription".to_string())
        );
        assert_eq!(usage_key_in("NSUsageDescription"), None);
        assert_eq!(usage_key_in("plain text"), None);
    }

    #[test]
    fn rel_paths_refuse_escape() {
        assert!(rel_components("../outside").is_err());
        assert!(rel_components("/abs/path").is_err());
        assert!(rel_components("a/b.txt").is_ok());
    }
}
