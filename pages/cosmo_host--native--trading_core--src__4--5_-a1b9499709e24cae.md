<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/5)","sourcesHash":"8965f27523a2d4893ae2b1b7f1bdc3360e9d84cf475d123d2085479c0d48212f","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase captures governor halts as verifiable lessons for gating later trades, records balanced paper PnL postings, and provides exact decimal arithmetic for prices and quantities.

## Interface

- `cosmo_host/native/trading_core/src/learning.rs` exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `Lesson`, `LessonIdParts`, `Lesson::id_is_intact`, `regime_for`, `capture_from_receipts`, and `capture_from_backtest`. It also exports `LessonKeyring` with `from_secret`, `dev_default`, `is_dev_default`, `fingerprint`, `attest`, and `verify_attestation`.
- `LessonLedger` in `cosmo_host/native/trading_core/src/learning.rs` exports `new`, `with_keyring`, `keyring`, `retain_evidence`, `record`, `record_all`, `apply_clearing`, `capture_into`, `lessons`, `len`, `is_empty`, and `query`. `EvidenceSource`, `verify_lesson`, `RecallExamReport`, `recall_exam`, `GateDecision`, `GatePolicy`, `lesson_gate`, and `ApplyExamReport` expose verification, recall, and gating. Within the shown code, `capture_from_backtest` calls `capture_from_receipts`, and tests call the ledger, recall, and gate functions.
- `cosmo_host/native/trading_core/src/ledger.rs` exports `Account`, `LedgerEntry` accessors, `Posting`, and `Ledger` with `entries`, `append_transaction`, `trial_balance`, and `account_balance`.
- `cosmo_host/native/trading_core/src/money.rs` exports `SCALE_DIGITS` and `Decimal` with `parse`, `from_i64`, `ZERO`, `ONE_UNIT`, and checked arithmetic, basis-point, ratio, division, and proportional operations.
- `cosmo_host/native/trading_core/src/lib.rs` declares the public modules and `VERSION`, and applies `#![forbid(unsafe_code)]`.

## Contracts

- `validate_lesson` in `cosmo_host/native/trading_core/src/learning.rs` rejects empty lesson or scope fields, non-canonical regimes, malformed or event-only evidence refs, missing run or data hash, `confidence_bps > 10_000`, expiry other than `recorded_ts + LESSON_TTL_SECS`, and ids that fail `id_is_intact` under the ledger keyring. `Lesson::compute_id` MACs every field except the id, with length prefixes and a versioned domain string.
- `capture_from_receipts` skips clearing receipts and receipts whose expiry overflows, uses `effective_instrument` and `regime_for` for scope, cites `halt_receipt:<​seq>` plus candidate `event:<​id>` refs, and assigns 7,500 bps with a candidate or 5,000 bps otherwise. `LessonLedger::query` excludes superseded lessons and returns only lessons where `recorded_ts <​= now_ts <​ expires_ts`, with `BOOK_INSTRUMENT` matching any instrument.
- `verify_lesson` requires an intact id, matching origin, run id, and data hash, at least one halt ref, non-clearing cited receipts matching regime and effective instrument, matching detail and timestamp, complete candidate event citation, and exact reproduction of the lesson by `capture_from_receipts` from a cited receipt. Duplicate `seq` values must all bind to the lesson.
- `retain_evidence` deduplicates identical receipts and returns `Err` without inserting conflicting same-`seq` receipts or a different origin for an existing `(run_id, data_hash)` bucket. `record_all` and `capture_into` validate before inserting; `capture_into` also checks evidence retention before applying clearing, revival, or insertion in receipt order.
- `lesson_gate` filters `query` results by `GatePolicy`, sorts by descending `confidence_bps` then ascending `recorded_ts`, returns `Block` for the first lesson verified against retained evidence, returns `Refuse` naming the highest-ranked candidate when candidates exist but none verifies, and otherwise returns `Allow`.
- `Ledger::append_transaction` in `cosmo_host/native/trading_core/src/ledger.rs` rejects empty postings, rejects a posting sum that is not zero, and pre-checks sequence-range overflow before pushing entries whose fields have no public setters. `Decimal::parse` in `cosmo_host/native/trading_core/src/money.rs` accepts only its normal form and rejects excess fractional digits, malformed input, negative zero, and out-of-range values; arithmetic returns `Err` on overflow or zero denominators.

## Connections

- `cosmo_host/native/trading_core/src/learning.rs` depends on `serde`, `sha2`, `crate::backtest::BacktestResult`, and `crate::governor::{HaltKind, HaltReceipt}`.
- `cosmo_host/native/trading_core/src/ledger.rs` and `cosmo_host/native/trading_core/src/money.rs` depend on `crate::money::Decimal` and `serde` respectively; `Decimal` also implements `Serialize` and `Deserialize` through its string form.
- `cosmo_host/native/trading_core/src/lib.rs` gates `iceberg_archive` behind the `iceberg-replay` feature and otherwise declares `learning`, `ledger`, and `money` alongside the other crate modules.

## Review notes

- Check any change to `Lesson::compute_id`, `LessonIdParts`, `origin_tag`, or key derivation against tampering of each lesson field, expiry representation, and cross-key verification.
- Check changes to capture, clearing, and `apply_clearing` for receipt order, `recorded_ts` comparison, strategy-scoped instruments, and revival after a clearing receipt.
- Check gate changes for candidate ranking, retained-evidence lookup, origin filtering, and the `Block`/`Refuse`/`Allow` boundary.
- Check `Decimal` changes at `i128::MIN`, 18-digit boundaries, ceiling versus truncating variants, and parse/`Display` round-trips; check `Ledger` changes for atomic rejection and sequence assignment.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
