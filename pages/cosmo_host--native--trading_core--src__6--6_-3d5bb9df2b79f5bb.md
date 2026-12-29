<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (6/6)","sourcesHash":"d08556464d8831022819047bf695038eaa436cef82d763cd74d789dfe8eb3a60","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/witness.rs"]} -->
# cosmo_host/native/trading_core/src (6/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

`cosmo_host/native/trading_core/src/witness.rs` builds RFC 6962 Merkle roots and inclusion proofs over ledger and attestation hashes, formats and parses hourly anchor memos, and builds signed memo-only legacy transactions for SVM chains.

## Interface

Exported constants in `cosmo_host/native/trading_core/src/witness.rs` are `MEMO_PROGRAM_ID`, `MEMO_PREFIX` (`substrate:v1:`), `DEVNET_GENESIS_HASH`, `SOON_GENESIS_HASH`, and `MAX_AUDIT_PATH_LEN` (64). Hashing and tree functions are `leaf_hash`, `hash_hex`, `hash_from_hex`, `merkle_root`, `merkle_root_of_hashes`, `inclusion_proof`, and `verify_inclusion`, with the serializable `InclusionProof { leaf_index, leaf_count, path }`. Time and memo functions are `hour_iso`, `Anchor { period_start_ms, root, count }` with `Anchor::over` and `Anchor::memo`, and `parse_memo`. Encoding functions are `base58_encode`, `base58_decode`, and `base58_decode_32`. Chain-identity helpers are `expected_genesis_for_rpc`, `rpc_origin`, `confirmation_finalized`, `confirmation_error`, and `anchor_tx_payer`. Transaction functions are `WitnessSigner` (`from_seed`, `from_keypair_bytes`, `pubkey_bytes`, `pubkey`), `build_anchor_message`, `build_anchor_message_for_program`, `build_signed_anchor_tx`, and `build_signed_anchor_tx_for_program`. Ledger adapters are `ledger_leaf_hashes`, which takes `crate::ledger::Ledger`, and `attestation_leaf_hash`. Within the file, `Anchor::over` calls `merkle_root_of_hashes`, the signed builders call the message builders, and the included tests call most public functions; no other callers are shown.

## Contracts

`merkle_root`, `merkle_root_of_hashes`, and `Anchor::over` return `Err` on empty input, and `inclusion_proof` also errors on empty input or `index >= leaves.len()`. Leaves use `SHA256(0x00 ‖ leaf)` and inner nodes use `SHA256(0x01 ‖ left ‖ right)`, splitting at the largest power of two strictly below `n`. `verify_inclusion` returns `false` when `leaf_count == 0`, `leaf_index >= leaf_count`, `path.len() > MAX_AUDIT_PATH_LEN`, the recursive reconstruction fails, or the computed root differs. `hash_from_hex` accepts exactly 64 lowercase hex characters. `hour_iso` accepts only millisecond values divisible by 3,600,000. `parse_memo` returns `None` unless the text has the `substrate:v1:` prefix, a 64-hex root, a canonical decimal count of at least 1, and an ISO timestamp that round-trips through `hour_iso`; its internal parser requires 24 ASCII bytes, fixed separators, digit-only fields, month 1–12, day 1–31, hour at most 23, and non-negative computed days. `base58_decode` errors on characters outside the Bitcoin alphabet, and `base58_decode_32` errors unless the result is exactly 32 bytes. `WitnessSigner::from_keypair_bytes` accepts 32-byte seeds or 64-byte secret‖public forms and errors when the public half does not match the seed or the length is neither. `expected_genesis_for_rpc` returns the devnet pin only for `[link removed]` and the SOON pin only for host `127.0.0.1` or `localhost` on port 8899, after stripping userinfo and rejecting authorities containing `\`; otherwise it returns `None`. `rpc_origin` returns `[link removed]` or `[unparseable rpc url]`. `confirmation_finalized` is true only for `confirmationStatus == "finalized"`, and `anchor_tx_payer` returns the first account key as a plain string or its `pubkey` field, else `None`.

## Connections

The file depends on `sha2` for SHA-256, `serde` for `InclusionProof` and `Anchor` (de)serialization, `serde_json` for ledger-entry encoding and RPC value inspection, and `ed25519_dalek` for signer construction and signing. It reads `crate::ledger::Ledger` entries in sequence order. It performs parsing, hashing, and transaction byte construction from caller-supplied seeds, blockhashes, memo text, RPC URL strings, and JSON values.

## Review notes

Check that any change preserves the `0x00`/`0x01` domain separation, the split rule, leaf-first path ordering, and the memo wire format `substrate:v1:<​hour-iso>:<​root_hex>:<​count>`. Check overflow and recursion behaviour in `split_point`, `root_of`, `proof_of`, and `verify_node` for crafted `leaf_count` and path values. Check byte-slicing and digit checks in the ISO parser, canonical count handling in `parse_memo`, exact-length checks in `base58_decode_32` and keypair handling, and parsed scheme/host/port matching rather than substring matching in the genesis-pin and origin helpers. Check the transaction layout: header `[1, 0, 1]`, two account keys (payer then program), blockhash, one instruction with program index 1, no instruction accounts, shortvec-encoded lengths, and signature prepended as shortvec count 1.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/witness.rs`
