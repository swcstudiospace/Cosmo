<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (5/5)","sourcesHash":"45b1d2d643809f263a7416caf874af483b82f3f7e0f6a308128996a51d2ef943","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/native/trading_core/src/quality.rs","cosmo_host/native/trading_core/src/source.rs","cosmo_host/native/trading_core/src/witness.rs"]} -->
# cosmo_host/native/trading_core/src (5/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase normalises recorded market data, flags defective event streams, and builds chain-witness anchors for ledger batches.

## Interface

In `cosmo_host/native/trading_core/src/quality.rs`: `freshness_bound_secs`, `DEFAULT_PRICE_TOLERANCE_BPS` (500), `DEFAULT_PRICE_WINDOW_SECS` (300), `FlagKind` (`Stale`, `BlockGap`, `PriceDisagreement`, `ChainLinkBreak`, `DuplicateBlock`), `DqFlag { kind, event_ids, detail }`, and gates `check_staleness`, `check_block_gaps`, `check_price_disagreement`, `check_chain_linkage`, `check_duplicate_blocks`; `check_all` is the only internal caller shown, invoking all five.

In `cosmo_host/native/trading_core/src/source.rs`: trait `SourceAdapter { name, parse(raw, ingest_ts) -> Result<​Vec<​MarketEvent>, String> }`, implemented by `SqdPortalAdapter`, `DiaAdapter`, `PythHermesAdapter`, `CmcAdapter`; `all_adapters` constructs all four. Also exported: `SQD_CONFIDENCE_BPS` (10_000), `DIA_CONFIDENCE_BPS` (8_000), `CMC_CONFIDENCE_BPS` (8_000), `PYTH_FEEDS` (BTC/ETH/SOL/PLUME), `CMC_PLUME_ID` (35364).

In `cosmo_host/native/trading_core/src/witness.rs`: hashing/Merkle `leaf_hash`, `hash_hex`, `hash_from_hex`, `merkle_root`, `merkle_root_of_hashes`, `InclusionProof`, `inclusion_proof`, `verify_inclusion`, `MAX_AUDIT_PATH_LEN` (64); anchoring `MEMO_PROGRAM_ID`, `MEMO_PREFIX`, `hour_iso`, `Anchor { period_start_ms, root, count }` with `Anchor::over`/`memo`, `parse_memo`; encoding `base58_encode`, `base58_decode`, `base58_decode_32`; endpoint/confirmation helpers `DEVNET_GENESIS_HASH`, `SOON_GENESIS_HASH`, `expected_genesis_for_rpc`, `rpc_origin`, `confirmation_finalized`, `confirmation_error`, `anchor_tx_payer`; signing `WitnessSigner` (`from_seed`, `from_keypair_bytes`, `pubkey_bytes`, `pubkey`), `build_anchor_message`, `build_anchor_message_for_program`, `build_signed_anchor_tx`, `build_signed_anchor_tx_for_program`; ledger leaves `ledger_leaf_hashes`, `attestation_leaf_hash`.

## Contracts

`cosmo_host/native/trading_core/src/quality.rs` gates take `&[MarketEvent]` and return flags without mutating the input. `check_staleness` only tests `PriceTick` events whose `source` has a bound (`pyth_hermes` 120s, `dia` 900s, `coinmarketcap` 1_800s) and uses `saturating_sub` for age. `check_block_gaps`, `check_chain_linkage`, and `check_duplicate_blocks` sort/group `ChainBlock` events by chain; events lacking a block number sort as 0 in the first two gates and are skipped by the duplicate gate. Linkage only examines contiguous pairs (`checked_add(1) == next`), skips pairs where either `block` is `None`, and flags missing or mismatched `parent_hash`. `check_price_disagreement` only pairs different sources for the same instrument, requires positive parseable prices on both sides, computes spread relative to the lower price, and compares timestamps with saturating arithmetic.

`cosmo_host/native/trading_core/src/source.rs` adapters return `Err(String)` rather than empty output for JSON parse failures, error bodies, missing/empty required identity fields, non-array `transactions`/`logs`/`topics`, wrongly-typed optional fields, and non-finite or non-positive prices; volumes must be finite, non-negative JSON numbers or numeric strings. SQD `parentHash` is optional only for the first block in a parse call and required thereafter. Pyth rejects unknown feed ids, out-of-`i32`-range `expo`, missing/unparseable/negative `conf`, and non-positive prices, deriving `confidence_bps` as `10_000 - conf/price` in bps clamped to `[0, 10_000]`.

`cosmo_host/native/trading_core/src/witness.rs`: `merkle_root`/`Anchor::over` reject empty input; `hash_from_hex` requires exactly 64 lowercase hex characters; `base58_decode_32` requires exactly 32 decoded bytes. `hour_iso` rejects non-whole-hour inputs; `parse_memo` rejects non-canonical memos (prefix, round-tripping hour ISO, 64-hex root, canonical count ≥ 1). `verify_inclusion` returns `false` for empty trees, out-of-range indices, or paths longer than `MAX_AUDIT_PATH_LEN`. `WitnessSigner::from_keypair_bytes` accepts 32 or 64 bytes and rejects a 64-byte input whose public half does not match the seed. `expected_genesis_for_rpc` returns a pin only for `[link removed]` or `127.0.0.1`/`localhost:8899`, and rejects authorities containing `\`.

## Connections

`cosmo_host/native/trading_core/src/quality.rs` depends on `std::collections::BTreeMap` and `crate::event::{EventKind, MarketEvent}`, using `block_number()`, `price_f64()`, and `price` fields. `cosmo_host/native/trading_core/src/source.rs` depends on `serde_json::Value` and `crate::event::{scaled_decimal, BlockData, LogData, MarketEvent, PriceData, TxData, rfc3339_to_unix}`. `cosmo_host/native/trading_core/src/witness.rs` depends on `sha2::{Digest, Sha256}`, `ed25519_dalek` (inside `sign`), `serde` derives on `Anchor`/`InclusionProof`, `serde_json::Value` for status/transaction inspection, and `crate::ledger::Ledger` in `ledger_leaf_hashes`.

## Review notes

Check any change to freshness bounds, tolerance/window constants, saturating arithmetic, sort keys, or the `unwrap_or(0)` fallback in `cosmo_host/native/trading_core/src/quality.rs`, as these affect flag counts on crafted timestamps and `u64::MAX` block numbers. In `cosmo_host/native/trading_core/src/source.rs`, verify new fields go through the validated-price/volume and strict-optional paths, SQD first-block handling stays positional per `parse` call, and Pyth confidence cannot exceed the clamp. In `cosmo_host/native/trading_core/src/witness.rs`, verify the RFC 6962 split (`split_point` largest power of two below n, `0x00`/`0x01` domain bytes) against external vectors, recursion bounds in `verify_inclusion`/`split_point`, memo format compatibility, and that RPC pinning parses scheme/host/port rather than substring-matching.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/quality.rs`
- `cosmo_host/native/trading_core/src/source.rs`
- `cosmo_host/native/trading_core/src/witness.rs`
