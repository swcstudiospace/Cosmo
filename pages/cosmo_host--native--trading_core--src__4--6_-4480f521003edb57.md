<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/6)","sourcesHash":"ddc69ed9316e6dc7ec3ddd2af852c5429a891b664f776fd839278202ee9e1e33","sourceSha":"31d85db51d05e57e782d31f8ca83a397b37d41c3","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part provides exact money arithmetic, balanced paper PnL postings, and keyed governor-halt lessons with verified recall and gating for the trading core.

## Interface (exported names and what calls them)

- `cosmo_host/native/trading_core/src/money.rs` exports `SCALE_DIGITS` and `Decimal` with `ZERO`, `ONE_UNIT`, `from_i64`, `parse`, `is_zero`, `is_positive`, `checked_add`, `checked_sub`, `checked_mul`, `checked_mul_ceil`, `mul_bps`, `mul_bps_ceil`, `mul_ratio`, `mul_ratio_ceil`, `div_u64`, `div_u64_ceil`, `proportional`, and `proportional_ceil`; it also implements `Display`, `Serialize`, and `Deserialize` via `parse`.
- `cosmo_host/native/trading_core/src/ledger.rs` exports `Account`, `LedgerEntry` with read-only accessors, `Posting`, and `Ledger` with `new`, `entries`, `append_transaction`, `trial_balance`, and `account_balance`.
- `cosmo_host/native/trading_core/src/learning.rs` exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `LessonKeyring`, `Lesson`, `LessonIdParts`, `regime_for`, `capture_from_receipts`, `capture_from_backtest`, `LessonLedger`, `EvidenceSource`, `verify_lesson`, `RecallExamReport`, `recall_exam`, `GateDecision`, `GatePolicy`, `lesson_gate`, and `ApplyExamReport`. `LessonKeyring` exports `from_secret`, `dev_default`, `is_dev_default`, `fingerprint`, `attest`, and `verify_attestation`; `LessonLedger` exports `new`, `with_keyring`, `keyring`, `retain_evidence`, `record`, `record_all`, `apply_clearing`, `capture_into`, `lessons`, `len`, `is_empty`, and `query`.
- `cosmo_host/native/trading_core/src/lib.rs` declares the public modules including `learning`, `ledger`, and `money`, conditionally declares `iceberg_archive` under `iceberg-replay`, forbids unsafe code, and exports `VERSION`.

## Contracts (invariants and failure behaviour the code enforces)

- `Decimal::parse` in `cosmo_host/native/trading_core/src/money.rs` accepts only the displayed normal form, rejects empty or malformed input, exponent notation, leading-zero forms, trailing fractional zeros, negative zero, and more than 18 fractional digits; arithmetic returns `Err` on overflow, zero denominators, or zero proportional wholes instead of wrapping. Plain multiplication and ratios truncate toward zero; the `_ceil` variants bump only positive inexact quotients.
- `Ledger::append_transaction` in `cosmo_host/native/trading_core/src/ledger.rs` rejects empty postings and any posting set whose amounts do not sum to zero, checks sequence-range overflow before appending, and leaves entries unchanged on those errors; `LedgerEntry` fields are private and exposed only through accessors.
- `validate_lesson` in `cosmo_host/native/trading_core/src/learning.rs` rejects empty prose or scope fields, non-canonical regimes, malformed or unrecognised evidence refs, lessons with no `halt_receipt:<​seq>` ref, empty run or data hash, `confidence_bps` above 10,000, any `expires_ts` other than `recorded_ts + LESSON_TTL_SECS`, and ids that fail `Lesson::id_is_intact` under the ledger key.
- `capture_from_receipts` skips clearing receipts and receipts whose expiry computation overflows; `LessonLedger::record_all` and `capture_into` validate before mutating, retain evidence as part of the atomic pre-check in `capture_into`, and deduplicate by `lesson_id`. `retain_evidence` refuses internally conflicting batches, same-`seq` conflicts with retained receipts, and origin relabelling for an already retained `(run_id, data_hash)` bucket.
- `LessonLedger::query` returns only non-superseded lessons whose instrument matches exactly or is `BOOK_INSTRUMENT`, whose regime matches when supplied, and where `recorded_ts <​= now_ts <​ expires_ts`; lessons with `expires_ts: None` are never returned. `apply_clearing` supersedes only lessons recorded at or before the clearing receipt, using the drawdown, kill-switch, or instrument-clearing mappings shown in the code.
- `verify_lesson` fails on id mismatch, origin mismatch with `EvidenceSource`, missing halt refs, run or data-hash mismatch, missing or ambiguous cited receipts, clearing receipts cited as halts, regime or effective-instrument mismatch, observation or timestamp mismatch, missing candidate event citations, event refs outside cited candidates, and when no cited receipt reproduces the lesson exactly through `capture_from_receipts`. `lesson_gate` returns `Block` only for the first candidate that verifies in confidence-then-`recorded_ts` order, `Refuse` when candidates exist but none verifies or retained evidence is absent, and `Allow` when there are no trusted live candidates. `RecallExamReport::passed` requires `recalled > 0`, no failures, and `verified == recalled`; `ApplyExamReport::delta_attributable` requires differing fill counts, at least one block, and non-empty blocking lesson ids.

## Connections (what it depends on)

- `cosmo_host/native/trading_core/src/learning.rs` depends on `crate::backtest::BacktestResult`, `crate::governor::{HaltKind, HaltReceipt}`, `serde`, and `sha2`; its internal `HmacSha256` is built on `Sha256`.
- `cosmo_host/native/trading_core/src/ledger.rs` depends on `crate::money::Decimal` and `serde`.
- `cosmo_host/native/trading_core/src/money.rs` depends on `serde` for its string wire form.
- The tests in `cosmo_host/native/trading_core/src/learning.rs` additionally call `crate::broker`, `crate::event`, `crate::governor::Governor`, and `crate::money::Decimal`.

## Review notes (what to check when it changes)

- Check any change to `Lesson::compute_id`, `LessonIdParts`, `origin_tag`, or `regime_for` against `capture_from_receipts`, `verify_lesson`, `is_canonical_regime`, and the exact-reproduction check, because capture and verification share these definitions.
- Check changes to `LessonLedger::capture_into`, `retain_evidence`, and `apply_clearing` for atomicity, receipt-order effects, revival after clearing, and refusal on conflicting evidence.
- Check changes to `lesson_gate` for candidate ordering, `GatePolicy` filtering, retained-evidence lookup by `(run_id, data_hash)`, and the `Block`/`Refuse`/`Allow` distinction.
- Check changes to `Decimal` parsing or `mul_div_rem` against the 18-digit limit, `i128::MIN` handling, and the truncation versus ceiling split; check `Ledger::append_transaction` for balanced-sum and sequence-overflow behaviour before any entry is pushed.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
