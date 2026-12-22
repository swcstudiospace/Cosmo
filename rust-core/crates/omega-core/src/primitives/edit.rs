//! O-5 (oh-my-pi `crates/edit`) — exact-match text replacement, the
//! contract-grade edit primitive under the edit engine.
//!
//! Semantics follow oh-my-pi's edit crate (MIT; port matrix row O-5):
//! matching happens on LF-normalized text (the crate's `text.rs`
//! normalization: CRLF folds to LF for matching, a lone CR stays
//! content), the target must match **exactly once** — zero matches and
//! multiple matches are both refusals, never a guess — and the result
//! is re-encoded in the file's own line-ending style (detected from
//! its first line ending). The crate's fuzzy matching and session
//! machinery are deliberately not part of this primitive.

use crate::errors::CoreError;

/// Which line-ending style a text uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LineEnding {
    Lf,
    CrLf,
}

impl LineEnding {
    pub fn as_str(&self) -> &'static str {
        match self {
            LineEnding::Lf => "lf",
            LineEnding::CrLf => "crlf",
        }
    }
}

/// Detect the first line ending style in `content`; LF when neither
/// is present (mirrors the source's `detect_line_ending`).
pub fn detect_line_ending(content: &str) -> LineEnding {
    let Some(lf) = content.find('\n') else {
        return LineEnding::Lf;
    };
    match content.find("\r\n") {
        Some(crlf) if crlf < lf => LineEnding::CrLf,
        _ => LineEnding::Lf,
    }
}

/// Normalize every CRLF to LF. A lone CR stays content.
pub fn normalize_to_lf(text: &str) -> String {
    text.replace("\r\n", "\n")
}

/// Re-encode LF text with the requested line ending.
pub fn restore_line_endings(text: &str, ending: LineEnding) -> String {
    match ending {
        LineEnding::Lf => text.to_string(),
        LineEnding::CrLf => text.replace('\n', "\r\n"),
    }
}

/// Count (possibly overlapping) occurrences of `needle` in `haystack`.
fn count_occurrences(haystack: &str, needle: &str) -> usize {
    if needle.is_empty() {
        return 0;
    }
    let mut count = 0;
    let mut from = 0;
    while let Some(found) = haystack[from..].find(needle) {
        count += 1;
        from += found + 1;
    }
    count
}

/// Replace the single exact occurrence of `old_text` in `content`
/// with `new_text`. Refusals (the shared error vocabulary):
/// empty target, target not found, target not unique.
pub fn apply_edit(content: &str, old_text: &str, new_text: &str) -> Result<String, CoreError> {
    if old_text.is_empty() {
        return Err(CoreError::Value(
            "edit target must be non-empty".to_string(),
        ));
    }
    let ending = detect_line_ending(content);
    let normalized = normalize_to_lf(content);
    let target = normalize_to_lf(old_text);
    let replacement = normalize_to_lf(new_text);
    let matches = count_occurrences(&normalized, &target);
    if matches == 0 {
        return Err(CoreError::Value("edit target not found".to_string()));
    }
    if matches > 1 {
        return Err(CoreError::Value(format!(
            "edit target is not unique: {matches} matches"
        )));
    }
    let edited = normalized.replacen(&target, &replacement, 1);
    Ok(restore_line_endings(&edited, ending))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exact_replacement() {
        let out = apply_edit("hello world\n", "world", "there").unwrap();
        assert_eq!(out, "hello there\n");
    }

    #[test]
    fn refusals() {
        assert_eq!(
            apply_edit("abc", "z", "y").unwrap_err().message(),
            "edit target not found"
        );
        assert_eq!(
            apply_edit("a a a", "a", "b").unwrap_err().message(),
            "edit target is not unique: 3 matches"
        );
        assert_eq!(
            apply_edit("abc", "", "b").unwrap_err().message(),
            "edit target must be non-empty"
        );
    }

    #[test]
    fn crlf_is_matched_and_restored() {
        let content = "one\r\ntwo\r\n";
        let out = apply_edit(content, "one\ntwo", "1\n2").unwrap();
        assert_eq!(out, "1\r\n2\r\n");
        assert_eq!(detect_line_ending(content), LineEnding::CrLf);
        assert_eq!(detect_line_ending("one\ntwo"), LineEnding::Lf);
    }

    #[test]
    fn overlapping_occurrences_count() {
        // "aa" occurs in "aaa" twice when overlaps count.
        assert_eq!(
            apply_edit("aaa", "aa", "b").unwrap_err().message(),
            "edit target is not unique: 2 matches"
        );
    }
}
