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
/// shown, and `edits` is the parts of the edit in the order of the file. A part is accepted only
/// if one run holds every line that it replaces, so the host gives runs that neither overlap nor
/// touch, in order. An insertion needs the line before it, or the first line, to have been shown.
#[must_use]
pub fn check(total: u64, shown: &[Span], edits: &[Span]) -> Verdict {
    let refused = |why, edit, line| Verdict::Refused { why, edit, line };
    if edits.is_empty() {
        return refused(Why::NoEdits, 0, 0);
    }
    if edits.len() > MAX_EDITS || shown.len() > MAX_SHOWN {
        return refused(Why::TooMany, 0, 0);
    }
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
        if let Some(line) = unseen(total, shown, edit) {
            return refused(Why::Unseen, number, line);
        }
        last = Some(edit);
    }
    Verdict::Accepted
}

/// A line that the edit depends on and that was not shown, if there is one.
fn unseen(total: u64, shown: &[Span], edit: Span) -> Option<u64> {
    let (start, end) = if edit.start < edit.end {
        (edit.start, edit.end)
    } else if total == 0 {
        // There is no line to have seen.
        return None;
    } else {
        let anchor = edit.start.saturating_sub(1);
        (anchor, anchor.saturating_add(1))
    };
    if shown
        .iter()
        .any(|span| span.start <= start && end <= span.end)
    {
        return None;
    }
    let mut at = start;
    for span in shown {
        if span.start <= at && at < span.end && span.end < end {
            at = span.end;
        }
    }
    Some(at)
}
