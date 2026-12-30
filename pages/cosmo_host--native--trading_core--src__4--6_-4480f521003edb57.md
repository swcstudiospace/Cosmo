<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/6)","sourcesHash":"4ad73c8cef35dc6db65312eef319d61b431e2b086f0adacbb6b3b8aeec391354","sourceSha":"4c31085bdc0a2df1c4aaf1134505fca5159ba40c","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase implements exact decimal arithmetic, a balanced paper PnL ledger, structured trading lessons captured from governor halts, and the crate root that exposes those modules.

## Interface

`cosmo_host/native/trading_core/src/lib.rs` declares the public modules including `learning`, `ledger`, and `money`, forbids unsafe code, and exports `VERSION` from `CARGO_PKG_VERSION`.

`cosmo_host/native/trading_core/src/money.rs` exports `SCALE_DIGITS` and `Decimal`, with `parse`, `from_i64`, `is_zero`, `is_positive`, checked arithmetic, basis-point and ratio multiplication in truncating and ceiling forms, division, and proportional calculation.

`cosmo_host/native/trading_core/src/ledger.rs` exports `Account`, `LedgerEntry`, `Ledger`, and `Posting`. `Ledger` provides `new`, `entries`, `append_transaction`, `trial_balance`, and `account_balance`; `LedgerEntry` exposes only accessor methods for its private fields.

`cosmo_host/native/trading_core/src/learning.rs` exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `LessonKeyring`, `Lesson`, `LessonIdParts`, `LessonLedger`, `EvidenceSource`, `RecallExamReport`, `GateDecision`, `GatePolicy`, and `ApplyExamReport`. It also exports `regime_for`, `capture_from_receipts`, `capture_from_backtest`, `verify_lesson`, `recall_exam`, and `lesson_gate`. Within the shown code, `capture_from_backtest` calls `capture_from_receipts`, `LessonLedger::capture_into` retains evidence and records or supersedes lessons, and `lesson_gate` and `recall_exam` call `verify_lesson`. Tests in the same file call these APIs together with the governor and paper broker.

## Contracts

`Decimal::parse` accepts only the normal form produced by its `Display` implementation: optional leading `-`, no leading zeroes beyond a single `0`, no trailing fractional zeroes, no exponent, whitespace, `+`, bare fraction, trailing dot, or negative zero, and at most 18 fractional digits. Arithmetic returns `Err` on overflow or division by zero; multiplication via `mul_div_rem` uses a 256-bit intermediate and returns no result when the quotient cannot be represented.

`Ledger::append_transaction` rejects empty posting sets, rejects sets whose amounts do not sum to zero, and checks sequence-range exhaustion before appending any entry. Balances are recomputed by summing stored entries.

`validate_lesson` in `learning.rs` rejects empty prose or scope fields, regimes outside the ten names matched by `is_canonical_regime`, malformed or unrecognised evidence references, lessons with no `halt_receipt:` reference, empty run or data-hash evidence, `confidence_bps` above 10,000, any `expires_ts` other than exactly `recorded_ts + LESSON_TTL_SECS`, and any lesson whose `lesson_id` does not recompute under the ledger key. `record_all` and `capture_into` validate the whole batch before inserting; duplicate lesson ids are not inserted twice. `retain_evidence` rejects internally conflicting receipt batches, conflicting receipts for an already-retained sequence, and attempts to retain the same run under a different origin, while deduplicating identical receipts.

`capture_from_receipts` skips clearing receipt kinds and skips receipts whose expiry calculation overflows. `LessonLedger::query` returns only non-superseded lessons with `recorded_ts <​= now_ts <​ expires_ts`, matching regime exactly and instrument exactly except that `BOOK_INSTRUMENT` matches any instrument. `verify_lesson` requires keyed-id integrity, matching origin, run id and data hash, at least one halt reference, non-clearing cited receipts with matching regime and effective instrument, matching observation and timestamp, complete candidate event citation, event references belonging to cited candidates, and exact reproduction of the lesson by recapturing from at least one cited receipt. `lesson_gate` ranks trusted-origin candidates by descending confidence then earliest `recorded_ts`, returns `Block` for the first that verifies, `Refuse` naming the highest-ranked candidate when candidates exist but none verifies, and `Allow` when there are no candidates.

## Connections

`learning.rs` depends on `crate::backtest::BacktestResult`, `crate::governor::{HaltKind, HaltReceipt}`, `serde`, and `sha2`; it implements its own `HmacSha256` on `Sha256`. `ledger.rs` depends on `crate::money::Decimal` and `serde`. `money.rs` depends only on `serde` traits and the standard library. Tests in `learning.rs` additionally use `crate::broker`, `crate::event`, `crate::governor::Governor`, and `crate::money::Decimal`.

## Review notes

Check that any new `HaltKind` is handled consistently across `regime_for`, `is_canonical_regime`, `lesson_shape`, `is_clearing_receipt`, `effective_instrument`, and `LessonLedger::apply_clearing`. Check that any new `Lesson` field is added to `LessonIdParts` and to the length-prefixed MAC input in `Lesson::compute_id`, or existing ids will not bind it. Check changes to `LESSON_TTL_SECS`, expiry handling, or the live-window comparisons against both capture and validation. Check that `capture_into` ordering still processes receipts in order, including supersession and revival, and that validation and evidence retention remain before any ledger mutation. Check `GatePolicy` filtering, candidate ranking, and the `Block`/`Refuse`/`Allow` distinction. For `money.rs`, check that `parse` and `Display` remain exact inverses and that ceiling variants only bump positive inexact results. For `ledger.rs`, check that sequence reservation and balance checks remain before entry insertion.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
