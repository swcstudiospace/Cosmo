//! The paper PnL ledger: double-entry-style postings for every fill.
//!
//! Every broker transaction posts a set of signed account deltas (in the
//! quote currency) that sum to exactly zero — cash, inventory at cost,
//! fee expense, and realised PnL as the balancing equity account. The
//! ledger is append-only and sequence-numbered, so a run's fills can be
//! replayed against it entry by entry.

use crate::money::Decimal;
use serde::{Deserialize, Serialize};

/// Ledger accounts. Amounts are signed balance deltas in quote currency:
/// assets/expenses move positive when they grow, cash moves by what it
/// actually gains or loses, and `RealizedPnl` is the equity account that
/// balances each transaction (negative when profit is realised).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Account {
    Cash,
    Inventory,
    FeeExpense,
    RealizedPnl,
}

/// One posting line. Fields are private (F-10): entries are created
/// only by [`Ledger::append_transaction`], so callers cannot edit or
/// delete history and break the append-only/balanced invariants.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LedgerEntry {
    sequence: u64,
    transaction_id: String,
    account: Account,
    amount: Decimal,
    instrument: Option<String>,
    /// The fill (or other evidence) this posting belongs to.
    reference: String,
}

impl LedgerEntry {
    pub fn sequence(&self) -> u64 {
        self.sequence
    }
    pub fn transaction_id(&self) -> &str {
        &self.transaction_id
    }
    pub fn account(&self) -> Account {
        self.account
    }
    pub fn amount(&self) -> Decimal {
        self.amount
    }
    pub fn instrument(&self) -> Option<&str> {
        self.instrument.as_deref()
    }
    pub fn reference(&self) -> &str {
        &self.reference
    }
}

/// An append-only ledger whose transactions must balance to zero.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Ledger {
    entries: Vec<LedgerEntry>,
    next_sequence: u64,
}

/// A posting as supplied by the broker, before sequencing.
pub struct Posting {
    pub account: Account,
    pub amount: Decimal,
    pub instrument: Option<String>,
}

impl Ledger {
    pub fn new() -> Self {
        Ledger {
            entries: Vec::new(),
            next_sequence: 1,
        }
    }

    /// Read-only view of the append-only entries (F-10).
    pub fn entries(&self) -> &[LedgerEntry] {
        &self.entries
    }

    /// Append one balanced transaction. Rejects an unbalanced set: the
    /// ledger never records a transaction that creates or destroys value
    /// on paper.
    pub fn append_transaction(
        &mut self,
        transaction_id: &str,
        reference: &str,
        postings: Vec<Posting>,
    ) -> Result<(), String> {
        if postings.is_empty() {
            return Err(format!(
                "empty ledger transaction {transaction_id}: no postings to record"
            ));
        }
        // Reserve the whole sequence range up front so exhaustion is
        // an atomic error, never a wrap to a duplicate sequence 0
        // part-way through a transaction.
        self.next_sequence
            .checked_add(postings.len() as u64)
            .ok_or_else(|| "ledger sequence overflow".to_string())?;
        let mut sum = Decimal::ZERO;
        for posting in &postings {
            sum = sum.checked_add(posting.amount)?;
        }
        if !sum.is_zero() {
            return Err(format!(
                "unbalanced ledger transaction {transaction_id}: postings sum to {sum}"
            ));
        }
        for posting in postings {
            let sequence = self.next_sequence;
            self.next_sequence = self
                .next_sequence
                .checked_add(1)
                .ok_or_else(|| "ledger sequence overflow".to_string())?;
            self.entries.push(LedgerEntry {
                sequence,
                transaction_id: transaction_id.to_string(),
                account: posting.account,
                amount: posting.amount,
                instrument: posting.instrument,
                reference: reference.to_string(),
            });
        }
        Ok(())
    }

    /// Sum of every posting — must be zero for a well-formed ledger.
    pub fn trial_balance(&self) -> Result<Decimal, String> {
        let mut sum = Decimal::ZERO;
        for entry in &self.entries {
            sum = sum.checked_add(entry.amount)?;
        }
        Ok(sum)
    }

    /// Current balance of one account (sum of its postings).
    pub fn account_balance(&self, account: Account) -> Result<Decimal, String> {
        let mut sum = Decimal::ZERO;
        for entry in self.entries.iter().filter(|e| e.account == account) {
            sum = sum.checked_add(entry.amount)?;
        }
        Ok(sum)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn posting(account: Account, amount: &str) -> Posting {
        Posting {
            account,
            amount: Decimal::parse(amount).unwrap(),
            instrument: None,
        }
    }

    #[test]
    fn balanced_transaction_appends_and_sums_zero() {
        let mut ledger = Ledger::new();
        ledger
            .append_transaction(
                "tx-1",
                "fill-1",
                vec![
                    posting(Account::Cash, "-100.25"),
                    posting(Account::Inventory, "100"),
                    posting(Account::FeeExpense, "0.25"),
                ],
            )
            .unwrap();
        assert_eq!(ledger.entries.len(), 3);
        assert_eq!(ledger.trial_balance().unwrap(), Decimal::ZERO);
        assert_eq!(
            ledger.account_balance(Account::Cash).unwrap().to_string(),
            "-100.25"
        );
    }

    #[test]
    fn empty_transaction_is_rejected() {
        let mut ledger = Ledger::new();
        let err = ledger
            .append_transaction("tx-1", "fill-1", vec![])
            .unwrap_err();
        assert!(err.contains("empty"), "got: {err}");
        assert!(ledger.entries.is_empty());
    }

    #[test]
    fn sequence_overflow_is_rejected_atomically() {
        let mut ledger = Ledger::new();
        ledger.next_sequence = u64::MAX;
        let err = ledger
            .append_transaction("tx-1", "fill-1", vec![posting(Account::Cash, "0")])
            .unwrap_err();
        assert!(err.contains("overflow"), "got: {err}");
        assert!(ledger.entries.is_empty());
        assert_eq!(ledger.next_sequence, u64::MAX);
    }

    #[test]
    fn unbalanced_transaction_is_rejected_atomically() {
        let mut ledger = Ledger::new();
        let err = ledger
            .append_transaction("tx-1", "fill-1", vec![posting(Account::Cash, "-1")])
            .unwrap_err();
        assert!(err.contains("unbalanced"), "got: {err}");
        assert!(ledger.entries.is_empty());
    }
}
