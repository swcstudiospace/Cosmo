<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (5/5)","sourcesHash":"2a1504454e239ae8f8126ee0e9939f7f247768f4c95b411c0baf10e702fe3784","sourceSha":"6c72d1486d0e9ffbabc0a90309bdb7ee37bd7d8a","sources":["cosmo_host/native/trading_core/src/quality.rs","cosmo_host/native/trading_core/src/session.rs","cosmo_host/native/trading_core/src/source.rs","cosmo_host/native/trading_core/src/witness.rs"]} -->
# cosmo_host/native/trading_core/src (5/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides pure data-quality checks, recorded-payload source adapters, the paper-session lifecycle, and Merkle/witness anchoring for `cosmo_host/native/trading_core/src`.

## Interface

- `cosmo_host/native/trading_core/src/quality.rs`: exports `freshness_bound_secs`, `DEFAULT_PRICE_TOLERANCE_BPS` (`500`), `DEFAULT_PRICE_WINDOW_SECS` (`300`), `FlagKind`, `DqFlag`, `check_staleness`, `check_block_gaps`, `check_price_disagreement`, `check_chain_linkage`, `check_duplicate_blocks`, and `check_all`. `check_all` calls the five individual gates with the default tolerance and window.
- `cosmo_host/native/trading_core/src/source.rs`: exports the `SourceAdapter` trait (`name`, `parse(raw, ingest_ts) -> Result<​Vec<​MarketEvent>, String>`), `SqdPortalAdapter`, `DiaAdapter`, `PythHermesAdapter`, `CmcAdapter`, `all_adapters`, `PYTH_FEEDS`, `CMC_PLUME_ID`, and `SQD_CONFIDENCE_BPS`/`DIA_CONFIDENCE_BPS`/`CMC_CONFIDENCE_BPS`.
- `cosmo_host/native/trading_core/src/session.rs`: exports `FeedState`, `FeedInput`, `FeedStatus`, `SessionConfig`, `KeyPostureReport`, `WitnessSummary`, `SessionMetrics`, `SessionReport`, `SESSION_LIMITATIONS`, and `run_session(config, feeds, keyring)`. Within the shown code, `run_session` is exercised only by its own tests.
- `cosmo_host/native/trading_core/src/witness.rs`: exports hashing and Merkle functions (`leaf_hash`, `hash_hex`, `hash_from_hex`, `merkle_root`, `merkle_root_of_hashes`, `inclusion_proof`, `verify_inclusion`, `MAX_AUDIT_PATH_LEN`), memo functions (`MEMO_PROGRAM_ID`, `MEMO_PREFIX`, `hour_iso`, `Anchor`, `parse_memo`), base58 helpers, genesis/RPC helpers (`DEVNET_GENESIS_HASH`, `SOON_GENESIS_HASH`, `expected_genesis_for_rpc`, `rpc_origin`, `confirmation_finalized`, `confirmation_error`, `anchor_tx_payer`), `WitnessSigner`, transaction builders, `ledger_leaf_hashes`, and `attestation_leaf_hash`. `session.rs` calls `leaf_hash`, `hash_hex`, and `merkle_root_of_hashes`.

## Contracts

- `quality.rs` gates take slices and return new `Vec<​DqFlag>` values. `check_staleness` only flags `PriceTick` events whose source has a bound and whose saturating age exceeds it. `check_block_gaps` and `check_chain_linkage` sort chain blocks by `block_number().unwrap_or(0)`; linkage only checks pairs where `checked_add(1) == next`, flags mismatched or missing `parent_hash` on the later block, and skips pairs lacking block data. `check_duplicate_blocks` ignores blocks without a block number and emits one flag per duplicated `(chain, number)`. `check_price_disagreement` only compares different sources within the saturating timestamp window; unusable, non-finite, or non-positive prices produce a `PriceDisagreement` flag, and spread is computed relative to the lower price.
- `source.rs` parsers return `Err(String)` rather than partial success for malformed JSON shapes shown: error bodies, missing required identity fields, non-array `transactions`/`logs`/`topics`, wrongly typed optional fields, invalid prices, and invalid volumes. `validated_price` requires finite values `> 0`; `validated_volume` requires finite values `>= 0`. SQD requires `parentHash` for every parsed block after the first in that parse call. Pyth rejects unknown feed ids, out-of-`i32` exponents, missing/unparseable/negative `conf`, and non-positive prices.
- `session.rs::run_session` returns `Err` for an empty `run_id`, a failing `spec.validate()`, zero assembled events, lesson-capture divergence between ledger and standalone capture, serialisation failures propagated with `?`, and drawdown calculation errors. Only `FeedState::Present` feeds contribute events; all feeds produce a `FeedStatus`. The returned `mode` is always `"paper"`, and `trial_balance_zero` is the boolean result of `trial_balance_closes`, not an assertion that aborts the session.
- `witness.rs` rejects empty Merkle inputs and empty anchors, requires hashes to be exactly 64 lowercase hex characters, requires whole-hour values in `hour_iso`, and makes `parse_memo` return `None` unless count, root, and ISO hour round-trip exactly. `verify_inclusion` returns `false` for empty/out-of-range proofs or paths longer than `MAX_AUDIT_PATH_LEN`. `base58_decode_32` errors unless decoding yields exactly 32 bytes, and `WitnessSigner::from_keypair_bytes` accepts only 32- or 64-byte inputs and rejects a mismatched public half.

## Connections

- `quality.rs` depends on `crate::event::{EventKind, MarketEvent}` and `std::collections::BTreeMap`.
- `source.rs` depends on `serde_json::Value` and `crate::event::{scaled_decimal, BlockData, LogData, MarketEvent, PriceData, TxData}` plus `rfc3339_to_unix`.
- `session.rs` depends on `crate::archive::sha256_hex`, `crate::backtest::{run_backtest, BacktestResult, BacktestSpec}`, `crate::broker::Side`, `crate::governor::RISK_LIMITS_JSON`, `crate::learning`, `crate::money::Decimal`, and `crate::witness`.
- `witness.rs` depends on `sha2`, `serde`, `serde_json`, `ed25519_dalek` for signing, and `crate::ledger::Ledger` in `ledger_leaf_hashes`.

## Review notes

- Check changes to freshness bounds, tolerance/window defaults, `unwrap_or(0)` block handling, duplicate sorting, and the pairwise price comparison for altered flag counts or missed extreme timestamps/block numbers.
- Check adapter changes against both numeric and string JSON forms, missing versus wrongly typed fields, SQD first-block `parentHash` handling, and Pyth exponent/confidence conversion.
- Check `run_session` changes for feed-state handling, the ledger-versus-standalone lesson ID comparison, witness leaf ordering, `max_drawdown` string parsing/clamping, and any path that could produce a report after an error condition.
- Check `witness.rs` changes for RFC 6962 split/leaf/node hashing, audit-path recursion bounds, memo round-tripping, RPC authority parsing including userinfo/backslash/port cases, genesis pin scope, and transaction byte layout.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/quality.rs`
- `cosmo_host/native/trading_core/src/session.rs`
- `cosmo_host/native/trading_core/src/source.rs`
- `cosmo_host/native/trading_core/src/witness.rs`
