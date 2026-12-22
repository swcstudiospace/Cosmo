//! R1 speculative execution + output budget (port matrix O-3):
//! oh-my-pi's `speculative-execution.ts` + `output-budget.ts`, as the
//! bookkeeping mechanics under Omega Prime's Python harness.
//!
//! The harness (`omega_prime/agent/harness.py`) owns the policy: which
//! tools are discard-safe, how calls are fingerprinted, and the worker
//! threads that pre-execute them. What lives here is the state those
//! decisions move through:
//!
//! - [`SpeculativeLedger`] — the single-shot store/commit cache. A
//!   prepared result is stored under its execution fingerprint and
//!   committed exactly once, when ordinary dispatch arrives with the
//!   same fingerprint; anything never committed is discarded with the
//!   ledger. This mirrors `harness.SpeculativeCache` entry-for-entry.
//! - [`OutputBudget`] — the per-turn cap on model-visible output
//!   chars. Every charge is counted in Unicode scalar values
//!   (`chars().count()`), exactly matching Python's `len(str)` in
//!   `omega_prime/agent/budget.py`'s `OutputBudget.add`, so both
//!   engines agree on the charge for any text. `add` reports whether
//!   the turn is still within budget *after* the charge; the used
//!   count keeps accruing past the cap, as the Python class does.

use std::collections::HashMap;

/// One prepared speculative result: the coerced content plus the two
/// marks the harness computed when it coerced the raw result
/// (`coerce_tool_result`'s `(content, is_error, useless)`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpeculativeEntry {
    pub content: String,
    pub is_error: bool,
    pub useless: bool,
}

/// The single-shot speculative result ledger (omp
/// `speculative-execution.ts` bookkeeping; harness `SpeculativeCache`
/// is the Python mirror).
#[derive(Debug, Default)]
pub struct SpeculativeLedger {
    entries: HashMap<String, SpeculativeEntry>,
}

impl SpeculativeLedger {
    pub fn new() -> SpeculativeLedger {
        SpeculativeLedger {
            entries: HashMap::new(),
        }
    }

    /// Store (or replace) the prepared result for a fingerprint.
    pub fn store(&mut self, fingerprint: &str, entry: SpeculativeEntry) {
        self.entries.insert(fingerprint.to_string(), entry);
    }

    /// Take the prepared result for a fingerprint, exactly once. A
    /// second commit of the same fingerprint — or one that was never
    /// stored — yields `None` (the caller runs the tool fresh).
    pub fn commit(&mut self, fingerprint: &str) -> Option<SpeculativeEntry> {
        self.entries.remove(fingerprint)
    }

    /// Whether a prepared result waits under this fingerprint,
    /// without consuming it.
    pub fn contains(&self, fingerprint: &str) -> bool {
        self.entries.contains_key(fingerprint)
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// Drop every prepared result (the turn ended; uncommitted
    /// speculation is discarded, never carried into a later turn).
    pub fn clear(&mut self) {
        self.entries.clear();
    }
}

/// The per-turn output budget (omp `output-budget.ts`; `budget.py`'s
/// `OutputBudget` is the Python mirror). One turn owns one instance.
#[derive(Debug)]
pub struct OutputBudget {
    max_chars: i64,
    used: i64,
}

impl OutputBudget {
    /// A negative cap is a programming error, refused with the same
    /// message the Python class raises (`ValueError` there, a
    /// `CoreError` here; the binding surfaces both as `ValueError`).
    pub fn new(max_chars: i64) -> Result<OutputBudget, crate::errors::CoreError> {
        if max_chars < 0 {
            return Err(crate::errors::CoreError::Value(format!(
                "max_chars must be >= 0, got {max_chars}"
            )));
        }
        Ok(OutputBudget {
            max_chars,
            used: 0,
        })
    }

    /// Charge `text`'s length in Unicode scalar values. Returns
    /// `true` while the turn stays within budget after the charge.
    pub fn add(&mut self, text: &str) -> bool {
        self.used += text.chars().count() as i64;
        self.used <= self.max_chars
    }

    /// Charge a pre-counted length (a host that already counted a
    /// payload charges the count, not a re-serialisation).
    pub fn add_count(&mut self, count: i64) -> bool {
        self.used += count;
        self.used <= self.max_chars
    }

    pub fn max_chars(&self) -> i64 {
        self.max_chars
    }

    pub fn used(&self) -> i64 {
        self.used
    }

    pub fn remaining(&self) -> i64 {
        (self.max_chars - self.used).max(0)
    }

    pub fn exceeded(&self) -> bool {
        self.used > self.max_chars
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(content: &str) -> SpeculativeEntry {
        SpeculativeEntry {
            content: content.to_string(),
            is_error: false,
            useless: false,
        }
    }

    #[test]
    fn commit_is_single_shot() {
        let mut ledger = SpeculativeLedger::new();
        ledger.store("fp1", entry("a"));
        assert_eq!(ledger.len(), 1);
        assert!(ledger.contains("fp1"));
        assert_eq!(ledger.commit("fp1"), Some(entry("a")));
        assert_eq!(ledger.commit("fp1"), None);
        assert_eq!(ledger.commit("never-stored"), None);
        assert!(ledger.is_empty());
    }

    #[test]
    fn store_replaces_and_clear_discards() {
        let mut ledger = SpeculativeLedger::new();
        ledger.store("fp", entry("first"));
        ledger.store("fp", entry("second"));
        assert_eq!(ledger.len(), 1);
        assert_eq!(ledger.commit("fp"), Some(entry("second")));
        ledger.store("fp2", entry("x"));
        ledger.clear();
        assert!(ledger.is_empty());
        assert_eq!(ledger.commit("fp2"), None);
    }

    #[test]
    fn budget_charges_and_reports() {
        let mut budget = OutputBudget::new(5).unwrap();
        assert!(budget.add("abc"));
        assert_eq!(budget.used(), 3);
        assert_eq!(budget.remaining(), 2);
        assert!(!budget.exceeded());
        assert!(!budget.add("def"));
        assert_eq!(budget.used(), 6);
        assert_eq!(budget.remaining(), 0);
        assert!(budget.exceeded());
    }

    #[test]
    fn budget_counts_unicode_scalars_not_bytes() {
        let mut budget = OutputBudget::new(2).unwrap();
        // "é" is one scalar / two UTF-8 bytes; Python len() counts 1.
        assert!(budget.add("éé"));
        assert_eq!(budget.used(), 2);
        assert!(!budget.add("x"));
    }

    #[test]
    fn budget_zero_cap_and_negative_refusal() {
        let mut budget = OutputBudget::new(0).unwrap();
        assert!(budget.add(""));
        assert!(!budget.add("a"));
        let err = OutputBudget::new(-1).unwrap_err();
        assert_eq!(err.message(), "max_chars must be >= 0, got -1");
        assert_eq!(err.python_name(), "ValueError");
    }

    #[test]
    fn budget_add_count_matches_add() {
        let mut a = OutputBudget::new(10).unwrap();
        let mut b = OutputBudget::new(10).unwrap();
        assert_eq!(a.add("hello"), b.add_count(5));
        assert_eq!(a.used(), b.used());
    }
}
