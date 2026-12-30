<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/6)","sourcesHash":"8d261862d8e85514c35c671cb2098591ce64bb4db22ed2718cea6b56f9deeae8","sourceSha":"9a3a07cb8cd2c79d48c112a192df15d56e13b662","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part provides exact decimal arithmetic, a balanced paper PnL ledger, and a keyed lesson ledger with evidence verification and an apply gate.

## Interface

- `cosmo_host/native/trading_core/src/money.rs`: exports `SCALE_DIGITS` and `Decimal` with `ZERO`, `ONE_UNIT`, `from_i64`, `parse`, `is_zero`, `is_positive`, `checked_add`, `checked_sub`, `checked_mul`, `checked_mul_ceil`, `mul_bps`, `mul_bps_ceil`, `mul_ratio`, `mul_ratio_ceil`, `div_u64`, `div_u64_ceil`, `proportional`, and `proportional_ceil`.
- `cosmo_host/native/trading_core/src/ledger.rs`: exports `Account`, `LedgerEntry` accessors, `Posting`, and `Ledger::{new, entries, append_transaction, trial_balance, account_balance}`.
- `cosmo_host/native/trading_core/src/learning.rs`: exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `LessonKeyring`, `Lesson`, `LessonIdParts`, `regime_for`, `capture_from_receipts`, `capture_from_backtest`, `LessonLedger`, `EvidenceSource`, `verify_lesson`, `RecallExamReport`, `recall_exam`, `GateDecision`, `GatePolicy`, `lesson_gate`, and `ApplyExamReport`.
- `LessonKeyring` exports `from_secret`, `dev_default`, `is_dev_default`, `fingerprint`, `attest`, and `verify_attestation`; `key_eq` is crate-internal.
- `LessonLedger` exports `new`, `with_keyring`, `keyring`, `retain_evidence`, `record`, `record_all`, `apply_clearing`, `capture_into`, `lessons`, `len`, `is_empty`, and `query`.
- `cosmo_host/native/trading_core/src/lib.rs`: declares the public modules, conditionally declares `iceberg_archive` under `iceberg-replay`, forbids unsafe code, and exports `VERSION`. Within the shown code, `capture_from_backtest` calls `capture_from_receipts`, `recall_exam` calls `query` and `verify_lesson`, and `lesson_gate` calls `query` and `verify_lesson`.

## Contracts

- `Decimal::parse` rejects empty input, exponent notation, non-canonical leading zeros, bare or trailing fractions, trailing fractional zeros, negative zero, non-digits, more than 18 fractional digits, and out-of-range values. Arithmetic returns `Err` on overflow or zero denominators; plain multiplication truncates toward zero, while `_ceil` variants bump only positive inexact quotients.
- `Ledger::append_transaction` rejects empty posting lists, non-zero posting sums, and sequence-range overflow before appending. Sequences start at 1. `trial_balance` and `account_balance` propagate checked-addition errors.
- `capture_from_receipts` skips clearing receipts and receipts whose `timestamp + LESSON_TTL_SECS` overflows. It sets confidence to 7500 when a lesson candidate is present and 5000 otherwise, and sets expiry to `recorded_ts + LESSON_TTL_SECS`.
- Lesson recording rejects empty prose or scope fields, non-canonical regimes, malformed evidence refs, lessons without a `halt_receipt:` ref, confidence above 10000, expiry other than `recorded_ts + LESSON_TTL_SECS`, and ids that fail `Lesson::id_is_intact` under the ledger keyring. `record` deduplicates by lesson id; `record_all` validates all lessons before inserting any.
- `retain_evidence` deduplicates exact receipts and refuses conflicting same-sequence receipts or relabelling a retained run to another origin. `capture_into` validates lessons and retains evidence before applying clearing, insertion, supersession, or revival effects.
- `query` returns only non-superseded lessons in `[recorded_ts, expires_ts)`, matching regime exactly and instrument exactly except that `BOOK_INSTRUMENT` matches every instrument.
- `verify_lesson` checks id integrity, origin, run id, data hash, cited receipt existence, non-clearing kind, regime, effective instrument, observation and timestamp binding, candidate event completeness, exact reproduction through `capture_from_receipts`, and that every `event:` ref belongs to a cited receipt candidate. Duplicate cited sequences must all bind.
- `lesson_gate` filters by `GatePolicy`, ranks by descending confidence then ascending `recorded_ts`, returns `Block` for the first candidate that verifies, `Refuse` naming the highest-ranked candidate when candidates exist but none verify, and `Allow` when there are no candidates.

## Connections

- `cosmo_host/native/trading_core/src/learning.rs` depends on `crate::backtest::BacktestResult`, `crate::governor::{HaltKind, HaltReceipt}`, `serde`, and `sha2`; its HMAC-SHA256 implementation is local.
- `cosmo_host/native/trading_core/src/ledger.rs` depends on `crate::money::Decimal` and `serde`.
- `cosmo_host/native/trading_core/src/money.rs` depends on `serde` for string-based serialization and deserialization.
- Tests in `cosmo_host/native/trading_core/src/learning.rs` also exercise `crate::broker`, `crate::event`, `crate::governor::Governor`, and `crate::money::Decimal`.

## Review notes

- Check that `Lesson::compute_id`, `LessonIdParts`, `origin_tag`, the `v3` domain string, and length-prefixing stay consistent between capture and verification.
- Check that `regime_for` and `is_canonical_regime` remain in sync, and that `effective_instrument` keeps receipt, candidate, `strategy:`-qualified, then `BOOK_INSTRUMENT` precedence.
- Check changes to retention, clearing timestamps, revival in `capture_into`, gate ranking, and the `Block`/`Refuse`/`Allow` boundary.
- Check `Decimal` parse/`Display` round-tripping, 256-bit `mul_div_rem` edge cases including `i128::MIN`, and ceiling behaviour for negative values.
- Check that `Ledger` sequence reservation remains atomic on overflow and that no path appends partial unbalanced transactions.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
