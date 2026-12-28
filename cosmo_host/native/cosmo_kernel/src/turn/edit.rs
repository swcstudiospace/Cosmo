//! Origin: wanda
//!
//! Whether an edit may be applied, from line numbers alone: it has to be inside the file and on
//! lines that the model was shown, and its parts may not overlap. The host matches and splices the
//! text; this decides. Nothing here does IO.

/// The most parts in one edit.
pub const MAX_EDITS: usize = 256;
/// The most runs of shown lines.
pub const MAX_SHOWN: usize = 4096;

/// The lines from `start` up to but not including `end`, counted from 0. As a part of an edit, with
/// `start == end` it inserts before line `start`, and otherwise it replaces the lines.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Span {
    pub start: u64,
    pub end: u64,
}

/// Why an edit was refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Why {
    NoEdits,
    TooMany,
    OutOfRange,
    Unseen,
    Overlap,
}

/// The decision on one edit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verdict {
    Accepted,
    /// Why, which part of the edit and which line is at fault, both counted from 0.
    Refused {
        why: Why,
        edit: usize,
        line: u64,
    },
}

/// Decides one edit of a file of `total` lines. `shown` is the runs of lines that the model was
/// shown, best in order and joined (any order gives the same verdict), and `edits` is the parts of
/// the edit in the order of the file. A part is accepted only if the runs hold every line that it
/// replaces. An insertion needs the line before it, or the first line, to have been shown.
#[must_use]
pub fn check(total: u64, shown: &[Span], edits: &[Span]) -> Verdict {
    let refused = |why, edit, line| Verdict::Refused { why, edit, line };
    if edits.is_empty() {
        return refused(Why::NoEdits, 0, 0);
    }
    if edits.len() > MAX_EDITS || shown.len() > MAX_SHOWN {
        return refused(Why::TooMany, 0, 0);
    }
    // `unseen` walks the runs once, which needs them in order of their starts.
    let runs = if shown.is_sorted_by_key(|span| span.start) {
        std::borrow::Cow::Borrowed(shown)
    } else {
        let mut ordered = shown.to_vec();
        ordered.sort_by_key(|span| span.start);
        std::borrow::Cow::Owned(ordered)
    };
    let mut last: Option<Span> = None;
    for (number, &edit) in edits.iter().enumerate() {
        if edit.start > edit.end || edit.end > total {
            return refused(Why::OutOfRange, number, edit.start);
        }
        if let Some(last) = last {
            // Out of order counts as overlapping. So do two insertions at one place, whose order
            // would be a guess.
            let twice =
                last.start == last.end && edit.start == edit.end && last.start == edit.start;
            if edit.start < last.end || twice {
                return refused(Why::Overlap, number, edit.start);
            }
        }
        if let Some(line) = unseen(total, &runs, edit) {
            return refused(Why::Unseen, number, line);
        }
        last = Some(edit);
    }
    Verdict::Accepted
}

/// A line that the edit depends on and that was not shown, if there is one. `runs` is in order of
/// the starts.
fn unseen(total: u64, runs: &[Span], edit: Span) -> Option<u64> {
    let (start, end) = if edit.start < edit.end {
        (edit.start, edit.end)
    } else if total == 0 {
        // There is no line to have seen.
        return None;
    } else {
        // At the top of the file, the first line.
        let anchor = edit.start.saturating_sub(1);
        (anchor, anchor.saturating_add(1))
    };
    // In order, one pass gets through all the runs that touch or overlap: a run that starts past
    // `at` has only later starts behind it, so `at` is then the first line that no run holds.
    let mut at = start;
    for span in runs {
        if span.start <= at && at < span.end {
            at = span.end;
        }
    }
    (at < end).then_some(at)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn touching_and_unordered_runs_hold_a_part() {
        let verdict = |shown: &[(u64, u64)], edit: (u64, u64)| {
            let shown: Vec<Span> = shown
                .iter()
                .map(|&(start, end)| Span { start, end })
                .collect();
            check(
                10,
                &shown,
                &[Span {
                    start: edit.0,
                    end: edit.1,
                }],
            )
        };
        assert_eq!(verdict(&[(3, 6), (0, 3)], (1, 5)), Verdict::Accepted);
        for (shown, line) in [([(4, 6), (0, 3)], 3), ([(0, 4), (0, 3)], 4)] {
            assert_eq!(
                verdict(&shown, (1, 5)),
                Verdict::Refused {
                    why: Why::Unseen,
                    edit: 0,
                    line
                }
            );
        }
    }
}
