//! O-5 (oh-my-pi `crates/diff`) — line diff primitives: a Myers O(ND)
//! core over interned line tokens, run coalescing, change building,
//! and structured unified-diff hunks.
//!
//! oh-my-pi's crate is a jsdiff-compatible port (MIT; port matrix row
//! O-5 — the closest thing in the matrix to a direct port, already
//! Rust). This port keeps the crate's public shape — `Run` (a run of
//! tokens sharing one classification), `Change` (joined values), and
//! `Hunk` (structured patch hunks) — over UTF-8 `&str` lines, with no
//! dependencies beyond the workspace's serde stack.
//!
//! Tie-breaking: the greedy Myers walk below is the formulation the
//! pure-Python fallback implements too, so both engines emit identical
//! runs. In rare ambiguous cases its choices can differ from jsdiff's
//! component-arena tie-breaking; minimality (fewest edits) holds in
//! all cases and is property-tested. That divergence is recorded in
//! the wave's phase record, not hidden.

use std::collections::HashMap;
use std::hash::Hash;

/// A run of tokens sharing one edit classification, in forward order.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Run {
    pub count: u32,
    pub added: bool,
    pub removed: bool,
}

/// A joined change value and its edit classification.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Change {
    pub value: String,
    pub count: u32,
    pub added: bool,
    pub removed: bool,
}

/// Split text into line tokens: each token ends with `\n` except
/// possibly the last. Empty text yields no tokens.
pub fn line_tokens(text: &str) -> Vec<&str> {
    let mut tokens = Vec::new();
    let mut start = 0;
    for (index, ch) in text.char_indices() {
        if ch == '\n' {
            tokens.push(&text[start..=index]);
            start = index + 1;
        }
    }
    if start < text.len() {
        tokens.push(&text[start..]);
    }
    tokens
}

/// Intern two token slices into a shared id space (oh-my-pi's
/// `intern`): equal tokens get equal ids, in first-seen order.
pub fn intern<'a, T: Eq + Hash>(old: &'a [T], new: &'a [T]) -> (Vec<u32>, Vec<u32>) {
    fn assign<'a, T: Eq + Hash>(
        ids: &mut HashMap<&'a T, u32>,
        next: &mut u32,
        token: &'a T,
    ) -> u32 {
        if let Some(id) = ids.get(token) {
            return *id;
        }
        let id = *next;
        *next += 1;
        ids.insert(token, id);
        id
    }
    let mut ids: HashMap<&T, u32> = HashMap::new();
    let mut next = 0u32;
    let old_ids: Vec<u32> = old.iter().map(|t| assign(&mut ids, &mut next, t)).collect();
    let new_ids: Vec<u32> = new.iter().map(|t| assign(&mut ids, &mut next, t)).collect();
    (old_ids, new_ids)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Op {
    Equal,
    Insert,
    Delete,
}

/// Myers O(ND) over token ids. Returns the edit script as coalesced
/// runs. Guaranteed minimal (fewest insertions + deletions).
pub fn myers_diff(old: &[u32], new: &[u32]) -> Vec<Run> {
    let ops = myers_ops(old, new);
    let mut runs: Vec<Run> = Vec::new();
    for op in ops {
        let (added, removed) = match op {
            Op::Equal => (false, false),
            Op::Insert => (true, false),
            Op::Delete => (false, true),
        };
        if let Some(last) = runs.last_mut() {
            if last.added == added && last.removed == removed {
                last.count += 1;
                continue;
            }
        }
        runs.push(Run {
            count: 1,
            added,
            removed,
        });
    }
    runs
}

fn myers_ops(old: &[u32], new: &[u32]) -> Vec<Op> {
    let n = old.len() as i64;
    let m = new.len() as i64;
    if n == 0 && m == 0 {
        return Vec::new();
    }
    if n == 0 {
        return vec![Op::Insert; m as usize];
    }
    if m == 0 {
        return vec![Op::Delete; n as usize];
    }
    let max = n + m;
    let width = (2 * max + 1) as usize;
    let offset = max;
    let idx = |k: i64| -> usize { (k + offset) as usize };
    let mut v = vec![0i64; width];
    v[idx(1)] = 0;
    let mut trace: Vec<Vec<i64>> = Vec::new();
    let mut found_d: Option<i64> = None;
    'outer: for d in 0..=max {
        trace.push(v.clone());
        let mut k = -d;
        while k <= d {
            let mut x = if k == -d || (k != d && v[idx(k - 1)] < v[idx(k + 1)]) {
                v[idx(k + 1)]
            } else {
                v[idx(k - 1)] + 1
            };
            let mut y = x - k;
            while x < n && y < m && old[x as usize] == new[y as usize] {
                x += 1;
                y += 1;
            }
            v[idx(k)] = x;
            if x >= n && y >= m {
                found_d = Some(d);
                break 'outer;
            }
            k += 2;
        }
    }
    let total_d = found_d.expect("myers always terminates");
    // Backtrack from (n, m) through the trace, building ops in reverse.
    let mut ops: Vec<Op> = Vec::new();
    let (mut x, mut y) = (n, m);
    for d in (1..=total_d).rev() {
        let prev_v = &trace[d as usize];
        let k = x - y;
        let prev_k = if k == -d || (k != d && prev_v[idx(k - 1)] < prev_v[idx(k + 1)]) {
            k + 1 // down move: the step was an insertion
        } else {
            k - 1 // right move: the step was a deletion
        };
        let prev_x = prev_v[idx(prev_k)];
        let prev_y = prev_x - prev_k;
        while x > prev_x && y > prev_y {
            ops.push(Op::Equal);
            x -= 1;
            y -= 1;
        }
        if x == prev_x {
            ops.push(Op::Insert);
            y -= 1;
        } else {
            ops.push(Op::Delete);
            x -= 1;
        }
    }
    while x > 0 && y > 0 {
        ops.push(Op::Equal);
        x -= 1;
        y -= 1;
    }
    ops.reverse();
    ops
}

/// Map runs back to joined values (oh-my-pi's `build_changes`).
pub fn build_changes(runs: &[Run], old_tokens: &[&str], new_tokens: &[&str]) -> Vec<Change> {
    let mut changes = Vec::new();
    let (mut oi, mut ni) = (0usize, 0usize);
    for run in runs {
        let count = run.count as usize;
        let value: String = if run.added {
            let joined: String = new_tokens[ni..ni + count].concat();
            ni += count;
            joined
        } else if run.removed {
            let joined: String = old_tokens[oi..oi + count].concat();
            oi += count;
            joined
        } else {
            let joined: String = new_tokens[ni..ni + count].concat();
            oi += count;
            ni += count;
            joined
        };
        changes.push(Change {
            value,
            count: run.count,
            added: run.added,
            removed: run.removed,
        });
    }
    changes
}

/// Line-level changes between two texts.
pub fn diff_lines(old: &str, new: &str) -> Vec<Change> {
    let old_tokens = line_tokens(old);
    let new_tokens = line_tokens(new);
    let (old_ids, new_ids) = intern(&old_tokens, &new_tokens);
    let runs = myers_diff(&old_ids, &new_ids);
    build_changes(&runs, &old_tokens, &new_tokens)
}

/// One body row of a unified hunk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HunkLine {
    Context(String),
    Removed(String),
    Added(String),
    /// `\ No newline at end of file` after the preceding row.
    NoNewlineAtEof,
}

/// One hunk of a unified diff.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hunk {
    /// 1-based first line of the hunk in the old text (for a zero-line
    /// range, the line before the hunk — the unified convention).
    pub old_start: u32,
    pub old_lines: u32,
    pub new_start: u32,
    pub new_lines: u32,
    pub lines: Vec<HunkLine>,
}

/// Structured patch hunks between two texts, with `context` lines of
/// context around each change group. Changes separated by more than
/// `2 * context` unchanged lines form separate hunks.
pub fn structured_patch(old: &str, new: &str, context: usize) -> Vec<Hunk> {
    let old_tokens = line_tokens(old);
    let new_tokens = line_tokens(new);
    let (old_ids, new_ids) = intern(&old_tokens, &new_tokens);
    let runs = myers_diff(&old_ids, &new_ids);

    // Flatten runs into per-line ops with positions.
    #[derive(Clone, Copy)]
    struct LineOp {
        kind: Op,
        old_index: Option<usize>,
        new_index: Option<usize>,
    }
    let mut ops: Vec<LineOp> = Vec::new();
    let (mut oi, mut ni) = (0usize, 0usize);
    for run in &runs {
        for _ in 0..run.count {
            if run.added {
                ops.push(LineOp {
                    kind: Op::Insert,
                    old_index: None,
                    new_index: Some(ni),
                });
                ni += 1;
            } else if run.removed {
                ops.push(LineOp {
                    kind: Op::Delete,
                    old_index: Some(oi),
                    new_index: None,
                });
                oi += 1;
            } else {
                ops.push(LineOp {
                    kind: Op::Equal,
                    old_index: Some(oi),
                    new_index: Some(ni),
                });
                oi += 1;
                ni += 1;
            }
        }
    }

    let changed: Vec<usize> = ops
        .iter()
        .enumerate()
        .filter(|(_, op)| op.kind != Op::Equal)
        .map(|(index, _)| index)
        .collect();
    if changed.is_empty() {
        return Vec::new();
    }
    // Group changed ops: gaps of equal ops longer than 2*context split.
    let mut groups: Vec<(usize, usize)> = Vec::new();
    let (mut start, mut end) = (changed[0], changed[0]);
    for &index in &changed[1..] {
        if index - end - 1 > 2 * context {
            groups.push((start, end));
            start = index;
        }
        end = index;
    }
    groups.push((start, end));

    let mut hunks = Vec::new();
    for (group_start, group_end) in groups {
        let from = group_start.saturating_sub(context);
        let to = (group_end + context).min(ops.len() - 1);
        let slice = &ops[from..=to];
        let old_count = slice.iter().filter(|op| op.old_index.is_some()).count() as u32;
        let new_count = slice.iter().filter(|op| op.new_index.is_some()).count() as u32;
        let old_before = slice
            .first()
            .and_then(|op| op.old_index)
            .unwrap_or_else(|| ops[..from].iter().filter(|op| op.old_index.is_some()).count());
        let new_before = slice
            .first()
            .and_then(|op| op.new_index)
            .unwrap_or_else(|| ops[..from].iter().filter(|op| op.new_index.is_some()).count());
        let old_start = if old_count == 0 {
            old_before as u32
        } else {
            old_before as u32 + 1
        };
        let new_start = if new_count == 0 {
            new_before as u32
        } else {
            new_before as u32 + 1
        };
        let mut lines = Vec::new();
        for op in slice {
            let (token, kind) = match op.kind {
                Op::Equal => (old_tokens[op.old_index.unwrap()], HunkKind::Context),
                Op::Delete => (old_tokens[op.old_index.unwrap()], HunkKind::Removed),
                Op::Insert => (new_tokens[op.new_index.unwrap()], HunkKind::Added),
            };
            let (body, has_newline) = match token.strip_suffix('\n') {
                Some(stripped) => (stripped, true),
                None => (token, false),
            };
            lines.push(match kind {
                HunkKind::Context => HunkLine::Context(body.to_string()),
                HunkKind::Removed => HunkLine::Removed(body.to_string()),
                HunkKind::Added => HunkLine::Added(body.to_string()),
            });
            if !has_newline {
                lines.push(HunkLine::NoNewlineAtEof);
            }
        }
        hunks.push(Hunk {
            old_start,
            old_lines: old_count,
            new_start,
            new_lines: new_count,
            lines,
        });
    }
    hunks
}

#[derive(Clone, Copy)]
enum HunkKind {
    Context,
    Removed,
    Added,
}

fn range_text(start: u32, count: u32) -> String {
    if count == 1 {
        format!("{start}")
    } else {
        format!("{start},{count}")
    }
}

/// A unified patch (`--- label` / `+++ label` header plus hunks), or
/// the empty string when the texts are identical.
pub fn unified_patch(
    old: &str,
    new: &str,
    context: usize,
    old_label: &str,
    new_label: &str,
) -> String {
    let hunks = structured_patch(old, new, context);
    if hunks.is_empty() {
        return String::new();
    }
    let mut out = String::new();
    out.push_str(&format!("--- {old_label}\n+++ {new_label}\n"));
    for hunk in &hunks {
        out.push_str(&format!(
            "@@ -{} +{} @@\n",
            range_text(hunk.old_start, hunk.old_lines),
            range_text(hunk.new_start, hunk.new_lines)
        ));
        for line in &hunk.lines {
            match line {
                HunkLine::Context(text) => out.push_str(&format!(" {text}\n")),
                HunkLine::Removed(text) => out.push_str(&format!("-{text}\n")),
                HunkLine::Added(text) => out.push_str(&format!("+{text}\n")),
                HunkLine::NoNewlineAtEof => out.push_str("\\ No newline at end of file\n"),
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lcs_len(a: &[u32], b: &[u32]) -> usize {
        let mut dp = vec![vec![0usize; b.len() + 1]; a.len() + 1];
        for i in 1..=a.len() {
            for j in 1..=b.len() {
                dp[i][j] = if a[i - 1] == b[j - 1] {
                    dp[i - 1][j - 1] + 1
                } else {
                    dp[i - 1][j].max(dp[i][j - 1])
                };
            }
        }
        dp[a.len()][b.len()]
    }

    #[test]
    fn myers_is_minimal_and_reconstructs() {
        // Deterministic pseudo-random small cases (LCG; no deps).
        let mut state = 0x2545_u64;
        let mut next = move || {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (state >> 33) as u32
        };
        for _ in 0..200 {
            let n = (next() % 9) as usize;
            let m = (next() % 9) as usize;
            let old: Vec<u32> = (0..n).map(|_| next() % 3).collect();
            let new: Vec<u32> = (0..m).map(|_| next() % 3).collect();
            let runs = myers_diff(&old, &new);
            let (mut edits, mut equals) = (0u32, 0u32);
            let (mut oi, mut ni) = (0usize, 0usize);
            let mut rebuilt = Vec::new();
            for run in &runs {
                if run.added {
                    rebuilt.extend_from_slice(&new[ni..ni + run.count as usize]);
                    ni += run.count as usize;
                    edits += run.count;
                } else if run.removed {
                    oi += run.count as usize;
                    edits += run.count;
                } else {
                    rebuilt.extend_from_slice(&new[ni..ni + run.count as usize]);
                    oi += run.count as usize;
                    ni += run.count as usize;
                    equals += run.count;
                }
            }
            assert_eq!(rebuilt, new, "runs must rebuild the new input");
            assert_eq!(oi, n);
            assert_eq!(ni, m);
            let minimal = (n + m) as u32 - 2 * lcs_len(&old, &new) as u32;
            assert_eq!(edits, minimal, "edit count must be minimal");
            assert_eq!(equals, lcs_len(&old, &new) as u32);
        }
    }

    #[test]
    fn unified_patch_shape() {
        let old = "one\ntwo\nthree\n";
        let new = "one\nTWO\nthree\n";
        let patch = unified_patch(old, new, 3, "a", "b");
        assert_eq!(
            patch,
            "--- a\n+++ b\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n"
        );
        assert_eq!(unified_patch(old, old, 3, "a", "b"), "");
    }

    #[test]
    fn no_newline_marker() {
        let patch = unified_patch("a\nb", "a\nc", 3, "a", "b");
        assert!(patch.contains("-b\n\\ No newline at end of file\n"), "{patch}");
        assert!(patch.contains("+c\n\\ No newline at end of file\n"), "{patch}");
    }

    #[test]
    fn insertion_at_start_uses_zero_old_range() {
        let patch = unified_patch("b\n", "a\nb\n", 3, "a", "b");
        assert!(patch.contains("@@ -1 +1,2 @@"), "{patch}");
        let patch = unified_patch("", "a\n", 3, "a", "b");
        assert!(patch.contains("@@ -0,0 +1 @@"), "{patch}");
    }
}
