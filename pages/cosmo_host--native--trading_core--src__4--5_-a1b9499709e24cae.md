<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/5)","sourcesHash":"5f31bbef70fd317a5fb04eef5ced8c74cd01ff19613faecc76892626f7dd8991","sourceSha":"8df3e047d4ce752f883ab9716597bfbff07e570b","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `cosmo_host/native/trading_core/src` provides exact money arithmetic, an append-only paper PnL ledger, and a keyed lesson ledger that captures governor halts and gates later trades on verified lessons, wired together as the `trading_core` crate root.

## Interface

- `cosmo_host/native/trading_core/src/lib.rs` declares `pub mod` for `archive`, `backtest`, `broker`, `event`, `governor`, `host`, `learning`, `ledger`, `money`, `quality`, `session`, `source`, and `witness`, plus feature-gated `iceberg_archive`, sets `#![forbid(unsafe_code)]`, and exports `VERSION`.
- `cosmo_host/native/trading_core/src/money.rs` exports `SCALE_DIGITS` and `Decimal` with `parse`, `from_i64`, `is_zero`, `is_positive`, `checked_add`, `checked_sub`, `checked_mul`, `checked_mul_ceil`, `mul_bps`, `mul_bps_ceil`, `mul_ratio`, `mul_ratio_ceil`, `div_u64`, `div_u64_ceil`, `proportional`, and `proportional_ceil`, plus `Display`, `Serialize`, and `Deserialize`.
- `cosmo_host/native/trading_core/src/ledger.rs` exports `Account`, `LedgerEntry` with getter methods only, `Posting`, and `Ledger` with `new`, `entries`, `append_transaction`, `trial_balance`, and `account_balance`.
- `cosmo_host/native/trading_core/src/learning.rs` exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `LessonKeyring`, `Lesson`, `LessonIdParts`, `capture_from_receipts`, `capture_from_backtest`, `regime_for`, `LessonLedger`, `EvidenceSource`, `verify_lesson`, `recall_exam`, `RecallExamReport`, `GateDecision`, `GatePolicy`, `lesson_gate`, and `ApplyExamReport`; within the shown source these are called mainly by its own tests and by each other.

## Contracts

- `Decimal` in `cosmo_host/native/trading_core/src/money.rs` is an `i128` count of 10^-18 units; `parse` rejects empty, exponent, leading-zero, trailing-zero-fraction, bare-fraction, trailing-dot, negative-zero, whitespace, `+`, and over-18-fraction-digit forms, and arithmetic returns `Err(String)` on overflow or zero denominators rather than wrapping.
- `Ledger::append_transaction` in `cosmo_host/native/trading_core/src/ledger.rs` rejects empty posting lists, pre-checks sequence-range overflow before appending, and rejects any transaction whose `Decimal` postings do not sum to zero; on those errors no entries are appended.
- `validate_lesson` in `cosmo_host/native/trading_core/src/learning.rs` rejects empty prose or scope fields, non-canonical regimes, malformed or event-only evidence refs, empty run or data hash, `confidence_bps > 10_000`, any `expires_ts` other than `recorded_ts + LESSON_TTL_SECS`, and any lesson whose `lesson_id` does not recompute under the ledger keyring.
- `capture_from_receipts` skips clearing receipts and receipts whose `timestamp + LESSON_TTL_SECS` overflows, emits `halt_receipt:<​seq>` plus candidate `event:<​id>` refs, and assigns 7_500 bps with a candidate or 5_000 bps without.
- `LessonLedger::query` returns only non-superseded lessons matching the instrument or `BOOK_INSTRUMENT`, matching regime exactly when given, with `recorded_ts <​= now_ts <​ expires_ts`; `lesson_gate` returns `Block` for the first policy-trusted candidate that verifies, `Refuse` when candidates exist but none verifies, and `Allow` when there are no candidates.

## Connections

- `cosmo_host/native/trading_core/src/learning.rs` depends on `serde`, `sha2`, `crate::backtest::BacktestResult`, and `crate::governor::{HaltKind, HaltReceipt}`; its tests also use `crate::broker`, `crate::event`, and `crate::money`.
- `cosmo_host/native/trading_core/src/ledger.rs` depends on `crate::money::Decimal` and `serde`.
- `cosmo_host/native/trading_core/src/money.rs` depends only on `serde` and `std::fmt` besides its own internal 256-bit `mul_div` helpers.
- `LessonLedger` retains evidence in an in-memory `BTreeMap<​(String, String), RetainedEvidence>` and lessons in an insertion-ordered `Vec`; no persistence call appears in the shown code.

## Review notes

- When changing `regime_for`, check `is_canonical_regime`, `lesson_shape`, `apply_clearing`, and gate regime strings stay in sync, since recall and verification compare regime names exactly.
- When changing `Lesson::compute_id`, check every `Lesson` field except `lesson_id` remains length-prefixed in the MAC input and that `capture_from_receipts` and `id_is_intact` still share `LessonIdParts`.
- When changing `capture_into` or `retain_evidence`, check atomicity on invalid batches, conflict refusal for same-seq different receipts or changed origin, dedup by lesson id, and the supersede-then-revive ordering.
- When changing `Decimal` parsing or rounding, check `Display`/`parse` round-tripping, the `i128::MIN` boundary, and that ceiling variants only bump positive inexact quotients.
- When changing `cosmo_host/native/trading_core/src/ledger.rs`, check `next_sequence` pre-reservation so overflow cannot partially append a transaction.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
