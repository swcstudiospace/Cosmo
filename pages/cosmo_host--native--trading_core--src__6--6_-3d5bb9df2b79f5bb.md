<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (6/6)","sourcesHash":"e227dd8cc2a510359c4b80abe61b4f188169e6d4b7dbbdd1006e34f54ad221f8","sourceSha":"19fd64842358aa93d474d9a53033a234ec19fe16","sources":["cosmo_host/native/trading_core/src/sqd_series.rs","cosmo_host/native/trading_core/src/witness.rs"]} -->
# cosmo_host/native/trading_core/src (6/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase materialises SQD Portal series with explicit continuity accounting and builds SVM witness anchors over paper-ledger hashes, both operating on caller-supplied payloads rather than performing network fetching in the shown code.

## Interface

In `cosmo_host/native/trading_core/src/sqd_series.rs`: `SQD_DATASET` (`plume-mainnet`), `SQD_PORTAL_BASE`, `GapRange { from_block, to_block }` with `len()`/`is_empty()`, `ContinuityReport` with `is_continuous()`/`missing_blocks()`, `continuity_report(events, from, to)`, `SeriesProvenance`, `SqdSeries`, `SeriesReceipt`, `build_series(raw, ingest_ts, from, to, fetched_at, head) -> Result<​SqdSeries, String>`, `write_series(dir, &​series) -> Result<​SeriesReceipt, String>`, `series_files(dir)`, `PortalYieldShape::{HeadOnly, Stream}`, `PortalYieldObservation`, `PortalHaltReceipt` (implements `Display` and `Error`), `PortalHealthPass`, `observe_head_payload(body, status)`, `observe_stream_payload(raw, ingest_ts, status, detail)`, and `portal_health_check_step(&​observation) -> Result<​PortalHealthPass, PortalHaltReceipt>`.

In `cosmo_host/native/trading_core/src/witness.rs`: `MEMO_PROGRAM_ID`, `MEMO_PREFIX`, `DEVNET_GENESIS_HASH`, `SOON_GENESIS_HASH`, `MAX_AUDIT_PATH_LEN` (64), `leaf_hash`, `hash_hex`, `hash_from_hex`, `merkle_root`, `merkle_root_of_hashes`, `InclusionProof`, `inclusion_proof`, `verify_inclusion`, `hour_iso`, `Anchor` with `over()`/`memo()`, `parse_memo`, `base58_encode`/`base58_decode`/`base58_decode_32`, `expected_genesis_for_rpc`, `rpc_origin`, `confirmation_finalized`, `confirmation_error`, `anchor_tx_payer`, `AnchorChecks` with `all_pass()`, `WitnessSigner` (`from_seed`, `from_keypair_bytes`, `pubkey_bytes`, `pubkey`), `build_anchor_message`/`build_anchor_message_for_program`, `build_signed_anchor_tx`/`build_signed_anchor_tx_for_program`, `ledger_leaf_hashes`, and `attestation_leaf_hash`.

Within the given sources, the only callers visible are internal cross-calls (for example `build_series` calling `continuity_report`, `observe_head_payload` calling `observe_stream_payload`) and the `#[cfg(test)]` modules; external binaries and other callers are not shown.

## Contracts

- `build_series` returns `Err` for an inverted range, a range over 10,000,000 blocks, or a payload parsing to zero events; adapter parse errors propagate unchanged. Gap derivation walks the sorted present set rather than iterating the range, and `blocks_expected` is computed in `u128` capped at `usize::MAX`.
- `continuity_report` counts only `sqd_portal` `ChainBlock` events with an in-range block number toward presence; extra block events for an already-present number increment `duplicate_blocks`; out-of-range blocks are excluded from presence, duplicates, and timestamps. `is_continuous()` requires empty gaps, `blocks_present == blocks_expected`, and zero duplicates. `GapRange::len()` uses checked subtraction, so an inverted gap reports 0.
- `write_series` creates the directory and writes fixed names `archive.jsonl`, `manifest.json`, `series.json`; each filesystem or serialisation failure returns a formatted `Err`. The receipt takes `archive_sha256` and `manifest_verified` from the manifest fields as stored.
- `observe_head_payload` returns zero events for a body without `header`/`transactions`/`logs` keys, including for unparseable JSON; if any of those keys exist it parses the body as a stream payload, keeps shape `HeadOnly`, and reports the parsed counts. `observe_stream_payload` converts a parse error into zero events with the error appended to `detail`.
- `portal_health_check_step` returns `Err(PortalHaltReceipt)` and prints the receipt to stderr whenever `events_received == 0`, for either shape and any HTTP status, and also when status is `Some(code)` with `code != 200` and events are non-zero. `None` status with non-zero events passes.
- `merkle_root`, `merkle_root_of_hashes`, `inclusion_proof`, and `Anchor::over` return `Err` on empty input; `inclusion_proof` also errors on `index >= leaves.len()`. `verify_inclusion` returns `false` for `leaf_count == 0`, `leaf_index >= leaf_count`, or `path.len() > 64`, and otherwise compares the recomputed root. Hashing uses domain bytes `0x00` for leaves and `0x01` for inner nodes, splitting at the largest power of two strictly below `n`.
- `hash_from_hex` accepts exactly 64 lowercase hex characters. `hour_iso` errors unless the input is a whole hour. `parse_memo` returns `None` unless the text has the `substrate:v1:` prefix, a 64-hex root, a canonical count `>= 1`, and an ISO field that round-trips through `hour_iso`; `iso_to_ms` rejects non-ASCII, wrong length or separators, non-digit fields, and pre-epoch days.
- `base58_decode` errors on a character outside the Bitcoin alphabet; `base58_decode_32` errors unless the decode is exactly 32 bytes. `WitnessSigner::from_keypair_bytes` accepts 32-byte seeds or 64-byte secret‖public forms, errors on other lengths, and errors when the public half does not match the derived key.
- `expected_genesis_for_rpc` returns the devnet pin only for host `api.devnet.solana.com` with scheme `https` and port 443, and the SOON pin only for `127.0.0.1`/`localhost` on port 8899; it parses scheme/host/port after stripping userinfo, rejects a backslash anywhere in the authority, and returns `None` otherwise. `rpc_origin` formats only `[link removed]`, or `[unparseable rpc url]`. `confirmation_finalized` is true only for the string `finalized`. `AnchorChecks::all_pass()` is the conjunction of all five fields.

## Connections

`cosmo_host/native/trading_core/src/sqd_series.rs` depends on `std::collections::BTreeSet`, `std::path`, `serde`, `crate::archive::{build_archive_with_completeness, sha256_hex, Manifest, SourceCompleteness}`, `crate::event::{EventKind, MarketEvent}`, and `crate::source::{SourceAdapter, SqdPortalAdapter}`; its test module reads `fixtures/sqd_batch.jsonl` via `include_str!` and uses `crate::archive::{read_archive, verify_archive}`.

`cosmo_host/native/trading_core/src/witness.rs` depends on `sha2::{Digest, Sha256}`, `serde` derives, `serde_json::Value`, `ed25519_dalek` signing inside `WitnessSigner::sign`, and `crate::ledger::Ledger` for `ledger_leaf_hashes`.

## Review notes

- Check gap, duplicate, and timestamp behaviour at range boundaries: inverted ranges, `u64::MAX` as `to_block`, duplicate block numbers, and block events outside the requested range.
- Check that `build_series` completeness text, `manifest_verified` in the receipt, and `archive_sha256` stay consistent with what `build_archive_with_completeness` actually produces; `SourceCompleteness.events` is set to 0 before the archive builder is called.
- Check `observe_head_payload` detail strings: the keys list is emitted as the literal `[redacted]` regardless of parsed keys, and the batch-keys-present branch overwrites the caller's detail-derived observation detail with a fixed-format string.
- Check any change to `split_point`, `root_of`, `proof_of`, or `verify_node` against large `leaf_count` values and overlong paths, since `InclusionProof` is deserialisable from untrusted input.
- Check memo parsing changes for non-ASCII input, signed or non-canonical numeric fields, and hour values that are not whole hours, because `parse_memo` relies on byte-offset slicing guarded by the ASCII and length checks in `iso_to_ms`.
- Check endpoint-pin changes for userinfo, default-port, backslash-in-authority, and lookalike-host cases; the pin decision is made from the parsed authority, so parser changes alter which genesis is expected.
- Check `anchor_tx_payer` against both account-key shapes (plain string and `{"pubkey": [redacted] object), and confirm `AnchorChecks` callers set all five fields rather than a subset.
- Check transaction-building changes byte-for-byte: header `[1, 0, 1]`, account order payer then program, shortvec encodings, and memo bytes as the sole instruction data with zero instruction accounts.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/sqd_series.rs`
- `cosmo_host/native/trading_core/src/witness.rs`
