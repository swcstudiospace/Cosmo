//! R5 — native primitives (port matrix row O-5): the self-contained,
//! already-Rust helpers from oh-my-pi's crates, ported behind the
//! same contract discipline as the rest of the core.
//!
//! Landed here: the `diff` crate's line-diff core (Myers runs,
//! changes, structured unified hunks) and the `edit` crate's
//! exact-match replacement primitive. oh-my-pi's shell/vfs/builtins
//! crates are process- and filesystem-bound; they belong to the host
//! side of the HostBridge, not to this pure core, and are recorded as
//! such in the wave's phase record rather than ported by assertion.

pub mod diff;
pub mod edit;

pub use diff::{diff_lines, structured_patch, unified_patch, Change, Hunk, HunkLine, Run};
pub use edit::{apply_edit, detect_line_ending, LineEnding};
