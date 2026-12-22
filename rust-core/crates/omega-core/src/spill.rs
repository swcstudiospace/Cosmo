//! R3 spill — oversized payloads to disk (port matrix E-4).
//!
//! Direct port of Evot's `src/engine/src/spill/` (owner ruling
//! 2026-12-23 lifting C1 for this programme): `FsSpill` writes large
//! tool-result text to a file and returns a reference with a preview,
//! so an oversized output never blows up the context window. The
//! port is synchronous `std::fs` where the source is tokio — the
//! mechanics (threshold, key sanitization, preview cut) are the
//! contract; the executor differs. Architecture.md R3 names this
//! module as part of the event machinery's spill-to-disk duty.

use std::fs;
use std::path::{Path, PathBuf};

use crate::errors::CoreError;

/// Maximum bytes for a single tool result text block before spill
/// (Evot `MAX_TOOL_RESULT_BYTES`).
pub const MAX_TOOL_RESULT_BYTES: usize = 100_000;

/// Default preview length in bytes (Evot `FsSpill::new`).
pub const DEFAULT_PREVIEW_BYTES: usize = 4_000;

/// Reference to a spilled file (Evot `SpillRef`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpillRef {
    pub path: PathBuf,
    pub size_bytes: usize,
    pub preview: String,
}

/// Local filesystem spill (Evot `FsSpill`).
#[derive(Debug, Clone)]
pub struct Spill {
    dir: PathBuf,
    threshold_bytes: usize,
    preview_bytes: usize,
}

impl Spill {
    pub fn new(dir: PathBuf) -> Spill {
        Spill {
            dir,
            threshold_bytes: MAX_TOOL_RESULT_BYTES,
            preview_bytes: DEFAULT_PREVIEW_BYTES,
        }
    }

    pub fn with_threshold_bytes(mut self, value: usize) -> Spill {
        self.threshold_bytes = value;
        self
    }

    pub fn with_preview_bytes(mut self, value: usize) -> Spill {
        self.preview_bytes = value;
        self
    }

    pub fn threshold_bytes(&self) -> usize {
        self.threshold_bytes
    }

    pub fn contains_path(&self, path: &Path) -> bool {
        path.starts_with(&self.dir)
    }

    /// Path a spill file for `key` would occupy. Safe before any write.
    pub fn path_for_key(&self, key: &str) -> PathBuf {
        self.dir.join(format!("{}.txt", sanitize_key(key)))
    }

    /// Write `text` to a spill file unconditionally (Evot `spill_text`).
    pub fn spill_text(&self, key: &str, text: &str) -> Result<SpillRef, CoreError> {
        let path = self.path_for_key(key);
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(io_error)?;
        }
        fs::write(&path, text).map_err(io_error)?;
        Ok(SpillRef {
            path,
            size_bytes: text.len(),
            preview: make_preview(text, self.preview_bytes),
        })
    }

    /// Spill only when `text` exceeds the threshold; `None` means the
    /// caller keeps the text inline (Evot `spill`).
    pub fn spill(&self, key: &str, text: &str) -> Result<Option<SpillRef>, CoreError> {
        if text.len() <= self.threshold_bytes {
            return Ok(None);
        }
        Ok(Some(self.spill_text(key, text)?))
    }
}

fn io_error(error: std::io::Error) -> CoreError {
    // Evot's SpillError Display: "spill io: {error}".
    CoreError::Value(format!("spill io: {error}"))
}

/// Evot's key sanitization: ASCII alphanumerics, `-` and `_` survive;
/// everything else becomes `_`.
pub fn sanitize_key(key: &str) -> String {
    key.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

/// Evot's preview: the text up to `max_bytes` (char-boundary safe),
/// cut back to the last newline when truncated.
pub fn make_preview(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_string();
    }
    let boundary = floor_char_boundary(text, max_bytes);
    let cut = text[..boundary].rfind('\n').unwrap_or(boundary);
    text[..cut].to_string()
}

fn floor_char_boundary(text: &str, index: usize) -> usize {
    let mut boundary = index.min(text.len());
    while boundary > 0 && !text.is_char_boundary(boundary) {
        boundary -= 1;
    }
    boundary
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_spill() -> (std::path::PathBuf, Spill) {
        let dir = std::env::temp_dir().join(format!(
            "omega-spill-test-{}",
            crate::types::new_hex_id()
        ));
        let spill = Spill::new(dir.clone()).with_threshold_bytes(10);
        (dir, spill)
    }

    #[test]
    fn sanitize_and_preview() {
        assert_eq!(sanitize_key("a/b c.d:e"), "a_b_c_d_e");
        assert_eq!(sanitize_key("ok-key_1"), "ok-key_1");
        assert_eq!(make_preview("short", 100), "short");
        let text = "line one\nline two is longer\nline three";
        let preview = make_preview(text, 12);
        assert_eq!(preview, "line one");
    }

    #[test]
    fn threshold_and_round_trip() {
        let (dir, spill) = temp_spill();
        assert!(spill.spill("k1", "small").unwrap().is_none());
        let big = "x".repeat(50);
        let reference = spill.spill("a/b key", &big).unwrap().unwrap();
        assert_eq!(reference.size_bytes, 50);
        assert!(reference.path.ends_with("a_b_key.txt"));
        assert!(spill.contains_path(&reference.path));
        assert_eq!(fs::read_to_string(&reference.path).unwrap(), big);
        let forced = spill.spill_text("k2", "tiny").unwrap();
        assert_eq!(forced.size_bytes, 4);
        assert_eq!(forced.preview, "tiny");
        fs::remove_dir_all(&dir).unwrap();
    }
}
