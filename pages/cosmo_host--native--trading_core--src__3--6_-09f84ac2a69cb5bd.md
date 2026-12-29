<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (3/6)","sourcesHash":"8399be2940e5fa4fe2c8bb1f26e5ab11474bbf67ac3cf6c39f211938f2f7ec51","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/host.rs","cosmo_host/native/trading_core/src/iceberg_archive.rs"]} -->
# cosmo_host/native/trading_core/src (3/6)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides the host-facing custody, attestation, and live-gate seam in `cosmo_host/native/trading_core/src/host.rs`, and the snapshot-based Iceberg replay read path in `cosmo_host/native/trading_core/src/iceberg_archive.rs`.

## Interface

`cosmo_host/native/trading_core/src/host.rs` exports `KeySource`, `KeyPosture`, `ProvisionedKeyring`, `provision_keyring`, `RunAttestation`, `MintAuthority`, `GateVerifier`, `capture_attested`, `LiveGatePolicy`, and `live_gate`. `ProvisionedKeyring::split_custody` consumes itself to produce a `MintAuthority` and a `GateVerifier`; the former exposes `fingerprint` and `attest_run`, the latter exposes `fingerprint`, `verify`, `gate`, and `gate_default`. `GateVerifier::gate` calls `live_gate`; `capture_attested` calls `LessonLedger::capture_into` only after its checks pass.

`cosmo_host/native/trading_core/src/iceberg_archive.rs` exports `TRADING_EVENTS_NAMESPACE`, `TRADING_EVENTS_TABLE`, `IcebergReplayConfig::from_env`, `load_events_at_snapshot`, `replay_bytes_at_snapshot`, `verify_replay_sha256`, `replay_bytes_at_snapshot_verified`, `events_from_batch`, `events_from_batch_capped`, and the bound constants `MAX_ID_STRING_BYTES`, `MAX_PAYLOAD_JSON_BYTES`, `MAX_MAX_EVENTS`, `MAX_REPLAY_TIMEOUT_SECS`, `DEFAULT_OPERATION_TIMEOUT_SECS`, `DEFAULT_MAX_EVENTS`, and `DEFAULT_DEADLINE_SECS`. `replay_bytes_at_snapshot` calls `load_events_at_snapshot`, then `canonical_order` and `archive_bytes`; the verified variant additionally calls `verify_replay_sha256`.

## Contracts

In `cosmo_host/native/trading_core/src/host.rs`, `provision_keyring` derives the keyring via `LessonKeyring::dev_default` or `LessonKeyring::from_secret` on trimmed input and reports only `source`, `fingerprint`, and `is_dev_default` in `KeyPosture`. `GateVerifier` and `MintAuthority` expose no keyring accessor; only `fingerprint` leaves either type. `GateVerifier::verify` returns an error when its keyring `is_dev_default`, and otherwise rebinds the supplied `EvidenceSource` to its own keyring before calling `verify_lesson`. `GateVerifier::gate` returns `GateDecision::Refuse` when `keyring.key_eq(ledger.keyring())` is false.

`capture_attested` returns `Err` with no call to `capture_into` when `run_id` or `data_hash` is empty, the ledger keyring is the dev default, `attestation.verifies_under(ledger.keyring())` is false, `attestation.receipts_digest` differs from `receipts_digest(receipts)`, `attested_ts` is less than the maximum receipt `timestamp`, or `attested_ts` is less than the maximum `lesson_candidate.recorded_ts`. `receipts_digest` hashes a domain separator, the receipt count, and length-prefixed fields for every receipt, with a presence byte distinguishing `None` from `Some("")` for `instrument`, `strategy_id`, and `lesson_candidate`. `RunAttestation::payload` length-prefixes `run_id`, `data_hash`, origin name, and `receipts_digest`, then appends `attested_ts`.

`live_gate` returns `GateDecision::Refuse` when the ledger keyring is the dev default, and returns `Refuse` for `LiveGatePolicy::Undecided`; `TrustAll` maps to `GatePolicy::trust_all()` and `PaperOnly` to `GatePolicy::paper_only()` before calling `lesson_gate`. `LiveGatePolicy::default` returns `PaperOnly`.

In `cosmo_host/native/trading_core/src/iceberg_archive.rs`, `IcebergReplayConfig::from_env` errors when `ICEBERG_S3_ACCESS_KEY_ID` or `ICEBERG_S3_SECRET_ACCESS_KEY` is unset, and `validate` rejects empty credentials, `max_events` outside `1..=MAX_MAX_EVENTS`, and `deadline_secs` outside `1..=MAX_REPLAY_TIMEOUT_SECS`. `validate_endpoint` accepts `https` for any host and accepts `http` only for `localhost`, loopback IPs, or IPv4 addresses in `100.64.0.0/10`; other schemes and hosts error. `validate_warehouse` accepts only `[link removed]` without userinfo, query, fragment, backslash, control or whitespace characters, or `.`/`..` segments after repeated percent-decoding. Bound environment variables that are set but empty or non-Unicode error rather than defaulting. `load_events_at_snapshot` errors for negative `snapshot_id` and when a Tokio runtime handle is already current; it applies a total deadline, per-operation timeouts, a pre-decode remaining-cap check per batch, and post-batch `check_event_cap`. `ReplayStorage` rejects locations failing `validate_warehouse` or outside the configured bucket, and its `write`, `writer`, `delete`, `delete_prefix`, `delete_stream`, and `new_output` return errors. `events_from_batch_capped` rejects `max_rows > MAX_MAX_EVENTS`, and the inner decoder rejects missing columns, null required values, strings over the per-column caps, `confidence_bps` outside `0..=10000` after checked `u32` conversion, `schema_version != SCHEMA_VERSION`, unknown `kind` strings, negative or non-whole-second timestamps, and sub-microsecond nanosecond remainders.

## Connections

`cosmo_host/native/trading_core/src/host.rs` depends on `crate::governor::HaltReceipt` and on `crate::learning` for `lesson_gate`, `verify_lesson`, `EvidenceOrigin`, `EvidenceSource`, `GateDecision`, `GatePolicy`, `LessonKeyring`, and `LessonLedger`, plus `serde` and `sha2` for serialisation and the receipts digest.

`cosmo_host/native/trading_core/src/iceberg_archive.rs` depends on `crate::archive` (`archive_bytes`, `canonical_order`, `sha256_hex`) and `crate::event` (`BlockData`, `EventKind`, `LogData`, `MarketEvent`, `PriceData`, `TxData`, `SCHEMA_VERSION`), and on Arrow, Iceberg, the REST catalog builder, OpenDAL storage, Tokio, `futures`, `bytes`, `serde`, `serde_json`, and `url`. It reads configuration from the `ICEBERG_*` environment variables named in `from_env`, `bound_env`, and `operation_timeout`.

## Review notes

When `cosmo_host/native/trading_core/src/host.rs` changes, check that every new receipt or candidate field is added to `receipts_digest` in order with the same length-prefix and presence-byte encoding, that `RunAttestation::payload` and `verifies_under` stay in agreement, that no new method on `GateVerifier` returns the keyring or calls an attestation function, and that dev-default and `Undecided` paths still return errors or `GateDecision::Refuse` before any ledger or gate call.

When `cosmo_host/native/trading_core/src/iceberg_archive.rs` changes, check that error strings from warehouse, catalog, endpoint, and payload paths still pass through `redact_secrets` or use fixed text, that `secret_variants` still covers raw, percent-encoded, JSON-escaped, and Debug-escaped spellings longest-first, that endpoint and warehouse checks operate on the parsed host rather than string prefixes, and that caps are checked before allocation in batch decode.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/host.rs`
- `cosmo_host/native/trading_core/src/iceberg_archive.rs`
