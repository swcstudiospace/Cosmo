<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (6/6)","sourcesHash":"21a1a8550960764af765d1ffdbc44bd807bf69284e461c0f8956991b09ba1f3c","sourceSha":"4c31085bdc0a2df1c4aaf1134505fca5159ba40c","sources":["cosmo_host/native/trading_core/src/sqd_series.rs","cosmo_host/native/trading_core/src/witness.rs"]} -->
# cosmo_host/native/trading_core/src (6/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part materialises SQD Portal block series with explicit continuity accounting and anchors paper-ledger Merkle roots in SPL Memo transactions.

## Interface

- `cosmo_host/native/trading_core/src/sqd_series.rs`: constants `SQD_DATASET`, `SQD_PORTAL_BASE`; types `GapRange`, `ContinuityReport`, `SeriesProvenance`, `SqdSeries`, `SeriesReceipt`, `PortalYieldShape`, `PortalYieldObservation`, `PortalHaltReceipt`, `PortalHealthPass`; functions `continuity_report`, `build_series`, `write_series`, `series_files`, `observe_head_payload`, `observe_stream_payload`, `portal_health_check_step`. Within the shown source, `build_series` calls `continuity_report`; `observe_head_payload` may call `observe_stream_payload`; the tests exercise all of these. No caller outside this file is shown.
- `cosmo_host/native/trading_core/src/witness.rs`: constants `MEMO_PROGRAM_ID`, `MEMO_PREFIX`, `MAX_AUDIT_PATH_LEN`, `DEVNET_GENESIS_HASH`, `SOON_GENESIS_HASH`; hashing and Merkle functions `leaf_hash`, `hash_hex`, `hash_from_hex`, `merkle_root`, `merkle_root_of_hashes`, `inclusion_proof`, `verify_inclusion`; memo functions `hour_iso`, `Anchor::over`, `Anchor::memo`, `parse_memo`; base58 functions `base58_encode`, `base58_decode`, `base58_decode_32`; endpoint functions `expected_genesis_for_rpc`, `rpc_origin`, `confirmation_finalized`, `confirmation_error`, `anchor_tx_payer`; transaction builders `WitnessSigner`, `build_anchor_message`, `build_anchor_message_for_program`, `build_signed_anchor_tx`, `build_signed_anchor_tx_for_program`; and `ledger_leaf_hashes`, `attestation_leaf_hash`. Within the shown source, these call each other and are exercised by tests; no external caller is shown.

## Contracts

- In `cosmo_host/native/trading_core/src/sqd_series.rs`, `GapRange::len` uses checked subtraction and returns `0` for an inverted range. `continuity_report` counts only events with `source == "sqd_portal"` and `kind == EventKind::ChainBlock`, filters to the requested inclusive range, counts extra in-range block events as `duplicate_blocks`, and derives `gaps` from the sorted present set. `blocks_expected` is computed in `u128` and capped at `usize::MAX`. `is_continuous` requires no gaps, `blocks_present == blocks_expected`, and zero duplicates.
- `build_series` returns `Err` for an inverted range, a range over `10_000_000` blocks, or a payload parsing to zero events, and propagates adapter parse errors. `write_series` creates the directory and writes `archive.jsonl`, `manifest.json`, and `series.json`, returning `Err` with context on filesystem or serialisation failure.
- `portal_health_check_step` returns `Err(PortalHaltReceipt)` and prints the receipt to stderr when `events_received == 0`, with a shape-specific reason for `HeadOnly` versus `Stream`, and also when `http_status` is `Some(code)` with `code != 200` and events are non-zero. `None` status with non-zero events passes.
- In `cosmo_host/native/trading_core/src/witness.rs`, `merkle_root` and `inclusion_proof` reject empty input; `inclusion_proof` rejects out-of-range index. `verify_inclusion` returns `false` for `leaf_count == 0`, `leaf_index >= leaf_count`, or `path.len() > MAX_AUDIT_PATH_LEN`. Leaves are hashed as `SHA256(0x00 ‖ leaf)` and inner nodes as `SHA256(0x01 ‖ left ‖ right)`, splitting at the largest power of two strictly below `n`.
- `hash_from_hex` accepts exactly 64 lowercase hex characters. `hour_iso` rejects instants not divisible by `3_600_000`. `parse_memo` returns `None` unless the text has prefix `substrate:v1:`, a 64-hex root, a canonical `count >= 1`, and an ISO field that round-trips through `hour_iso`; its ISO parser requires 24 ASCII bytes, digit-only fields, and valid month, day, and hour ranges.
- `base58_decode` errors on a character outside the Bitcoin alphabet; `base58_decode_32` errors unless the result is exactly 32 bytes. `expected_genesis_for_rpc` rejects non-`http`/`https` schemes, empty hosts, non-digit ports, and authorities containing `\`; it returns the devnet pin only for `https` on host `api.devnet.solana.com` port `443`, the SOON pin only for `127.0.0.1` or `localhost` port `8899`, otherwise `None`. `confirmation_finalized` is true only for `"finalized"`. `WitnessSigner::from_keypair_bytes` accepts 32- or 64-byte input and, for 64 bytes, errors when the public half does not match the seed-derived key.
- `build_anchor_message_for_program` emits header `[1, 0, 1]`, accounts payer then program, then the blockhash, then one instruction with program index `1`, no instruction accounts, and the memo bytes as data. `build_signed_anchor_tx_for_program` prepends a shortvec count of `1` and the 64-byte signature.

## Connections

- `cosmo_host/native/trading_core/src/sqd_series.rs` depends on `std::collections::BTreeSet`, `std::path`, `serde`, `crate::archive` (`build_archive_with_completeness`, `sha256_hex`, `Manifest`, `SourceCompleteness`), `crate::event` (`EventKind`, `MarketEvent`), and `crate::source` (`SourceAdapter`, `SqdPortalAdapter`).
- `cosmo_host/native/trading_core/src/witness.rs` depends on `sha2`, `serde`, `serde_json`, `ed25519_dalek` inside `sign`, and `crate::ledger::Ledger` in `ledger_leaf_hashes`.

## Review notes

- Check range edges in `continuity_report` and `build_series`: inverted ranges, a range ending at `u64::MAX`, the `10_000_000`-block bound, and the trailing-gap condition based on the last present block.
- Check that any change to `portal_health_check_step` preserves the zero-event halt for both yield shapes and does not treat `None` status as a non-200 response.
- Check `observe_head_payload`: a body containing `header`, `transactions`, or `logs` keys is reparsed as a stream payload and relabelled `HeadOnly`; changes to the key list change measured event counts.
- Check Merkle changes against the split rule and the leaf/inner domain bytes; the shown tests pin roots and audit paths, so any construction change should fail them.
- Check memo and ISO changes for non-ASCII input, signed numeric fields, and non-canonical counts, since `parse_memo` relies on round-trip equality.
- Check endpoint changes in `rpc_scheme_host_port` for userinfo, backslash authorities, and non-default ports, since the genesis pin is selected from the parsed scheme, host, and port.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/sqd_series.rs`
- `cosmo_host/native/trading_core/src/witness.rs`
