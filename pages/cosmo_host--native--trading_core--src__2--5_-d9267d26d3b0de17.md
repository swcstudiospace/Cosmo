<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (2/5)","sourcesHash":"f6536ec6ac5b6122b379239441eebf0ca640a3a3f6cc6b225d2480239dc2dd64","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/trading_core/src/governor.rs","cosmo_host/native/trading_core/src/host.rs"]} -->
# cosmo_host/native/trading_core/src (2/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase implements the paper-trading risk governor in `cosmo_host/native/trading_core/src/governor.rs` and the host key-custody, run-attestation, and live-gate seam in `cosmo_host/native/trading_core/src/host.rs`.

## Interface

- `cosmo_host/native/trading_core/src/governor.rs` exports `RISK_LIMITS_JSON`, `GovernorToken`, `RiskLimits`, `HaltKind`, `LessonCandidate`, `HaltReceipt`, and `Governor`.
- `RiskLimits` exposes read-only getters plus `from_json`, `embedded`, `position_cap`, `daily_loss_threshold`, and `drawdown_threshold_for`. Its fields are private.
- `Governor::from_embedded_config` is the public constructor shown; `Governor::new` and `Governor::pre_trade` are `pub(crate)`. Public governor operations include `on_tick`, `owner_reset_drawdown`, `check_stale`, `check_disagreement`, `record_marking_overflow`, `clear_instrument_halt`, kill-switch trips and reset, `receipts`, halt-state queries, and `execute`.
- `Governor::execute` calls the crate-internal `pre_trade_with_modelled` gate, then `PaperBroker::execute`. `pre_trade` is exercised directly by this file's tests.
- `cosmo_host/native/trading_core/src/host.rs` exports `KeySource`, `KeyPosture`, `ProvisionedKeyring`, `provision_keyring`, `RunAttestation`, `MintAuthority`, `GateVerifier`, `capture_attested`, `LiveGatePolicy`, and `live_gate`.
- `ProvisionedKeyring::split_custody` consumes the keyring and returns a `MintAuthority` and `GateVerifier`. `MintAuthority` exposes `fingerprint` and `attest_run`; `GateVerifier` exposes `fingerprint`, `verify`, `gate`, and `gate_default`, with no keyring accessor in the shown code.

## Contracts

- `RiskLimits::from_json` requires a positive `paper_book.amount`, a positive percentage in `1..=100` for the position cap, and negative percentages in `-100..=-1` for daily-loss and drawdown thresholds, storing the latter as magnitudes. Integer fields reject spellings containing `.`, `e`, or `E`; exponent-form book amounts are expanded by digit shifting with an absolute shift limit of 4096. `Deserialize` routes config-shaped input through `from_json` and validates the flat shape separately.
- `Governor::on_tick` rejects any timestamp earlier than the last accepted timestamp by tripping the stale-data kill once, without updating day, peak, or equity state. A later day re-bases day-start equity at the prior `last_equity` and clears only the daily halt.
- Daily-loss and drawdown checks in `on_tick` set their halt state when the computed loss reaches the threshold, and also set it when threshold or subtraction arithmetic fails. The drawdown latch is not cleared by day rollover or equity recovery.
- `owner_reset_drawdown` returns `None` for an empty owner, no latch, or a reset day earlier than the current day; otherwise it clears only the latch, re-bases peak at `last_equity`, and appends a `DrawdownReset` receipt.
- Every `record` call appends a `HaltReceipt` with sequence numbers starting at 1. Stale-data receipts deduplicate by kind, instrument, and event IDs; disagreement receipts deduplicate by kind and instrument only; marking-overflow receipts deduplicate by kind, instrument, and detail.
- `pre_trade_with_modelled` rejects, in order, global kill, stale-data kill, strategy kill, latched drawdown, daily halt, instrument halt, negative current position, non-positive quantity, modelled slippage above tolerance, mismatched or price-less execution tick, and non-positive price. For buys only, it checks the projected value from `PaperBroker::buy_pricing` against `position_cap`; on success it mints an `ExecutionPermit` bound to the intent and execution event.
- `Governor::execute` derives the current position from `broker.position_quantity` and slippage from `broker.config().slippage_bps`, not from the governor's stored modelled slippage.
- In `cosmo_host/native/trading_core/src/host.rs`, `capture_attested` refuses empty run ID or data hash, a dev-default ledger keyring, a MAC that does not verify under the ledger keyring, a receipts digest mismatch, or an attestation timestamp earlier than the latest receipt timestamp; only then does it call `ledger.capture_into`.
- `GateVerifier::verify` refuses a dev-default verifier keyring and rebinds the supplied `EvidenceSource` to the verifier's own keyring before calling `verify_lesson`. `GateVerifier::gate` returns `GateDecision::Refuse` when the ledger keyring differs from the verifier keyring.
- `live_gate` refuses when the ledger uses the dev-default key or when the policy is `LiveGatePolicy::Undecided`. `LiveGatePolicy::default` is `PaperOnly`.

## Connections

- `cosmo_host/native/trading_core/src/governor.rs` depends on `crate::broker` (`ExecutionPermit`, `Fill`, `OrderIntent`, `OrderRejection`, `PaperBroker`, `Side`), `crate::event`, `crate::money::Decimal`, `crate::quality` staleness and disagreement checks, `serde`, and the embedded file referenced by `include_str!("../../../priv/trading/risk_limits.json")`.
- `cosmo_host/native/trading_core/src/host.rs` depends on `crate::governor::HaltReceipt`, `crate::learning` (`lesson_gate`, `verify_lesson`, evidence and gate types, `LessonKeyring`, `LessonLedger`), `serde`, `sha2::Sha256`, and `std::path::PathBuf`.
- `receipts_digest` hashes the receipt count and, per receipt, sequence, timestamp, kind string, instrument, strategy, detail, triggering values, and lesson-candidate fields into the attestation MAC payload.

## Review notes

- Check any change to visibility of `Governor::new`, `pre_trade`, `GovernorToken::mint`, or `ExecutionPermit` construction, since the shown permit path is confined to `pre_trade_with_modelled`.
- Check that new `RiskLimits` fields update both `from_json` validation and the hand-written `Deserialize` validation, including sign, range, and integer-spelling rules.
- Check halt changes against receipt deduplication, especially the different fault keys for stale data, disagreement, and marking overflow, and against `clear_instrument_halt` removing fault keys for that instrument.
- Check `on_tick` changes for day-boundary, non-monotonic, peak-update, and prior-close re-basing order; a regressed tick must not mutate equity state in the shown logic.
- Check `execute` still prices the gate from the broker's position and configured slippage, and that buy-cap projection still uses `PaperBroker::buy_pricing`.
- Check host changes for dev-default refusal parity across `capture_attested`, `GateVerifier::verify`, `GateVerifier::gate` via `live_gate`, and `live_gate`, for digest coverage if `HaltReceipt` or `LessonCandidate` fields change, and for any new accessor that returns a `LessonKeyring` from `MintAuthority` or `GateVerifier`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/governor.rs`
- `cosmo_host/native/trading_core/src/host.rs`
