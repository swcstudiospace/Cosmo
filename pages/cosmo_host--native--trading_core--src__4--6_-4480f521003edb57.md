<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (4/6)","sourcesHash":"fa00affd27ccca606a26a2489e0d288cc5bffa9153b042f850eaa9559cb91c63","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/learning.rs","cosmo_host/native/trading_core/src/ledger.rs","cosmo_host/native/trading_core/src/lib.rs","cosmo_host/native/trading_core/src/money.rs"]} -->
# cosmo_host/native/trading_core/src (4/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase implements keyed lesson capture and gating from governor halts, a balanced paper PnL ledger, and exact decimal arithmetic for the Rust trading core, wired together by the crate root.

## Interface

- `cosmo_host/native/trading_core/src/learning.rs` exports `LESSON_TTL_SECS`, `BOOK_INSTRUMENT`, `EvidenceOrigin`, `EvidenceRef`, `LessonScope`, `Lesson`, `LessonIdParts`, `EvidenceSource`, `RecallExamReport`, `ApplyExamReport`, `GateDecision`, and `GatePolicy`. `LessonKeyring` provides `from_secret`, `dev_default`, `is_dev_default`, `fingerprint`, `attest`, and `verify_attestation`; `Lesson` provides `id_is_intact`. `capture_from_receipts` and `capture_from_backtest` convert halts to lessons, `regime_for` maps `HaltKind` to a regime string, and `verify_lesson`, `recall_exam`, and `lesson_gate` verify and apply lessons. `LessonLedger` provides `new`, `with_keyring`, `retain_evidence`, `record`, `record_all`, `apply_clearing`, `capture_into`, `query`, `lessons`, `len`, and `is_empty`. Internally, `capture_into` calls `capture_from_receipts`, `retain_evidence`, and `apply_clearing`; `recall_exam` calls `query` and `verify_lesson`; `lesson_gate` calls `query` and `verify_lesson` against retained evidence.
- `cosmo_host/native/trading_core/src/ledger.rs` exports `Account`, `LedgerEntry` with read-only accessors, `Posting`, and `Ledger` with `new`, `entries`, `append_transaction`, `trial_balance`, and `account_balance`.
- `cosmo_host/native/trading_core/src/money.rs` exports `SCALE_DIGITS` and `Decimal` with `ZERO`, `ONE_UNIT`, `from_i64`, `parse`, `is_zero`, `is_positive`, `checked_add`, `checked_sub`, `checked_mul`, `checked_mul_ceil`, `mul_bps`, `mul_bps_ceil`, `mul_ratio`, `mul_ratio_ceil`, `div_u64`, `div_u64_ceil`, `proportional`, and `proportional_ceil`, plus `Display`, `Serialize`, and `Deserialize`.
- `cosmo_host/native/trading_core/src/lib.rs` declares the public modules `archive`, `backtest`, `broker`, `event`, `governor`, `host`, `learning`, `ledger`, `money`, `quality`, `session`, `source`, `sqd_series`, and `witness`, the feature-gated `iceberg_archive`, and `VERSION`.

## Contracts

- In `cosmo_host/native/trading_core/src/learning.rs`, `validate_lesson` rejects empty text fields, empty scope, non-canonical regimes, malformed or event-only evidence refs, empty `run_id` or `data_hash`, `confidence_bps > 10_000`, and any `expires_ts` other than `recorded_ts + LESSON_TTL_SECS` computed with `checked_add`. `Lesson::compute_id` HMAC-SHA256s every content field, length-prefixed, under the domain `cosmo.trading.lesson/v3`; `record` rejects a lesson whose id does not recompute under the ledger key. `capture_from_receipts` skips clearing kinds and skips receipts whose expiry overflows. `LessonLedger::query` returns only non-superseded lessons with `recorded_ts <​= now_ts <​ expires_ts`, matching instrument exactly or via `BOOK_INSTRUMENT` and regime exactly. `verify_lesson` checks id, origin, run id, data hash, cited receipt existence, regime, effective instrument, observation, timestamp, candidate event completeness, and exact reproduction via `capture_from_receipts`. `lesson_gate` returns `Block` for the first verified candidate in confidence then earliest-`recorded_ts` order, `Refuse` naming the highest-ranked candidate when candidates exist but none verify, and `Allow` otherwise. `retain_evidence` rejects intra-batch or retained same-`seq` conflicts and origin relabelling, and deduplicates identical receipts. `capture_into` and `record_all` validate before mutating.
- In `cosmo_host/native/trading_core/src/ledger.rs`, `LedgerEntry` fields are private. `append_transaction` rejects empty posting sets, checks the sequence range before appending, and rejects a non-zero sum without appending.
- In `cosmo_host/native/trading_core/src/money.rs`, `Decimal` is an `i128` count of 10^-18 units. `parse` rejects empty, exponent, leading-zero, trailing-zero-fraction, bare-fraction, trailing-dot, negative-zero, over-18-fraction-digit, and out-of-range input; arithmetic returns `Err` on overflow or zero divisors. Plain operations truncate toward zero through a 256-bit intermediate; `_ceil` variants bump only positive inexact quotients.

## Connections

- `cosmo_host/native/trading_core/src/learning.rs` depends on `crate::backtest::BacktestResult`, `crate::governor::{HaltKind, HaltReceipt}`, `serde`, and `sha2`. Its tests also construct `Governor`, `PaperBroker`, `MarketEvent`, and `Decimal`.
- `cosmo_host/native/trading_core/src/ledger.rs` depends on `crate::money::Decimal` and `serde`.
- `cosmo_host/native/trading_core/src/money.rs` depends only on `serde` and `std::fmt`.
- `cosmo_host/native/trading_core/src/lib.rs` forbids unsafe code with `#![forbid(unsafe_code)]` and sets `VERSION` from `CARGO_PKG_VERSION`.

## Review notes

- Check that `regime_for`, `is_canonical_regime`, and `lesson_shape` stay in sync, that `effective_instrument` precedence (receipt, candidate, `strategy:{id}`, `BOOK_INSTRUMENT`) is unchanged, and that any new `Lesson` field is added to `LessonIdParts` and `compute_id`.
- Check that `verify_lesson` keeps the exact-reproduction step and that `lesson_gate` still distinguishes `Block`, `Refuse`, and `Allow` and applies `GatePolicy` origin filtering before verification.
- Check that changes to `retain_evidence`, `apply_clearing` timestamp ordering, or supersede/revive handling in `capture_into` preserve validate-before-mutate behaviour.
- Check that `cosmo_host/native/trading_core/src/ledger.rs` sequence reservation stays before the balance check consumes no entries, and that `cosmo_host/native/trading_core/src/money.rs` parse normal form and ceiling directions do not drift from `Display` output.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/learning.rs`
- `cosmo_host/native/trading_core/src/ledger.rs`
- `cosmo_host/native/trading_core/src/lib.rs`
- `cosmo_host/native/trading_core/src/money.rs`
