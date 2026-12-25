<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (3/5)","sourcesHash":"8399be2940e5fa4fe2c8bb1f26e5ab11474bbf67ac3cf6c39f211938f2f7ec51","sourceSha":"c6e7ca9e0125216db3f2fb30c1f8bef921da0213","sources":["cosmo_host/native/trading_core/src/host.rs","cosmo_host/native/trading_core/src/iceberg_archive.rs"]} -->
# cosmo_host/native/trading_core/src (3/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides host-side key custody and live gating for the lesson ledger, plus a read-only Iceberg snapshot replay path that reconstructs archived market events.

## Interface

In `cosmo_host/native/trading_core/src/host.rs`: `provision_keyring(&​KeySource)` with `KeySource::DevDefault|SecretFile(PathBuf)|SecretEnv(String)` returns `ProvisionedKeyring`, which exposes `keyring()`, `posture()` returning `KeyPosture{source,fingerprint,is_dev_default}`, and `split_custody()` consuming it into `(MintAuthority, GateVerifier)` over copies of the same `LessonKeyring`. `MintAuthority::attest_run(run_id,data_hash,origin,attested_ts,receipts)` and `fingerprint()` are the only mint-side methods shown; `GateVerifier` exposes `fingerprint()`, `verify(lesson,source)`, `gate(ledger,instrument,regime,now_ts,policy)`, and `gate_default(..)` which calls `gate(.., LiveGatePolicy::default())`. Free functions are `capture_attested(&​mut LessonLedger,&[HaltReceipt],&​RunAttestation) -> Result<​usize,String>`, `live_gate(..,LiveGatePolicy) -> GateDecision`, and `RunAttestation::verifies_under(&​LessonKeyring)`.

In `cosmo_host/native/trading_core/src/iceberg_archive.rs`: `IcebergReplayConfig::from_env()`, `load_events_at_snapshot(&​config,snapshot_id)`, `replay_bytes_at_snapshot(..)` which calls the former then `canonical_order`/`archive_bytes`, `replay_bytes_at_snapshot_verified(..,expected_sha256)`, `verify_replay_sha256(bytes,expected)`, `events_from_batch(&​RecordBatch)` and `events_from_batch_capped(batch,max_rows)`, plus constants `TRADING_EVENTS_NAMESPACE`, `TRADING_EVENTS_TABLE`, `MAX_ID_STRING_BYTES`, `MAX_PAYLOAD_JSON_BYTES`, `MAX_MAX_EVENTS`, `MAX_REPLAY_TIMEOUT_SECS`, `DEFAULT_MAX_EVENTS`, `DEFAULT_DEADLINE_SECS`, `DEFAULT_OPERATION_TIMEOUT_SECS`.

## Contracts

`cosmo_host/native/trading_core/src/host.rs` enforces, in code order in `capture_attested`: empty `run_id`/`data_hash` returns `Err`; `ledger.keyring().is_dev_default()` returns `Err`; `!attestation.verifies_under(ledger.keyring())` returns `Err`; recomputed `receipts_digest(receipts)` inequality returns `Err`; `attested_ts` below the maximum receipt `timestamp` or below the maximum `lesson_candidate.recorded_ts` returns `Err`; only then it calls `ledger.capture_into(..)`. `receipts_digest` hashes a domain string, receipt count, and length-prefixed fields including presence tags for `Option` fields. `GateVerifier::verify` returns `Err` if its keyring `is_dev_default()`, and rebuilds `EvidenceSource` with `keyring: self.keyring` before calling `verify_lesson`. `GateVerifier::gate` returns `GateDecision::Refuse` when `!keyring.key_eq(ledger.keyring())`. `live_gate` returns `Refuse` for a dev-default ledger keyring and for `LiveGatePolicy::Undecided`; `TrustAll`/`PaperOnly` map to `GatePolicy::trust_all()`/`paper_only()`, and `Default for LiveGatePolicy` is `PaperOnly`. `MintAuthority` and `GateVerifier` shown have no `keyring()` accessor.

`cosmo_host/native/trading_core/src/iceberg_archive.rs` returns `Err` for negative `snapshot_id`, for being called inside a Tokio runtime, on total-deadline timeout after setting a cancellation flag and aborting, when event counts exceed caps checked before batch conversion and after extension, and in batch decoding for missing columns, unexpected Arrow types, null required values, negative or `>u32::MAX` integers, `confidence_bps>10000`, `schema_version != SCHEMA_VERSION`, unknown `kind`, oversize strings, non-whole-second or negative timestamps, and out-of-bounds or negative dictionary keys. `validate()` rejects empty credentials, zero or over-max bounds, plaintext `http` endpoints whose parsed host is not loopback, `localhost`, or `100.64.0.0/10`, and warehouses not matching `[link removed]` without userinfo, query, fragment, or dot segments. `ReplayStorage::checked` rejects locations not `s3:​//` in the configured bucket; `write`, `writer`, `delete*`, and `new_output` return errors.

## Connections

`cosmo_host/native/trading_core/src/host.rs` depends on `crate::learning::{LessonKeyring,LessonLedger,verify_lesson,lesson_gate,EvidenceOrigin,EvidenceSource,GateDecision,GatePolicy}`, `crate::governor::HaltReceipt`, `sha2::Sha256`, and `serde`. `cosmo_host/native/trading_core/src/iceberg_archive.rs` depends on `crate::archive::{archive_bytes,canonical_order,sha256_hex}`, `crate::event::{MarketEvent,BlockData,TxData,LogData,PriceData,EventKind,SCHEMA_VERSION}`, Arrow arrays/schema, `iceberg` catalog/storage traits, `iceberg_catalog_rest`, `iceberg_storage_opendal`, Tokio, `futures`, `url`, and `serde_json`.

## Review notes

Check any change to `receipts_digest` or `RunAttestation::payload` field order, presence tags, or length-prefixing, since both sides must produce identical bytes for verification to pass. Check that new methods on `GateVerifier` or `MintAuthority` do not return `&​LessonKeyring` or the secret, and that `GateVerifier::verify` still overrides the caller-supplied `source.keyring`. Check `LiveGatePolicy::default()` and `to_gate_policy()` together. For `cosmo_host/native/trading_core/src/iceberg_archive.rs`, check that endpoint and warehouse validation uses parsed hosts, that caps are checked before copying batch data, that errors passed through `redact_secrets` or fixed strings do not embed credentials, endpoint values, kind strings, or payload content, and that storage locations remain bucket-checked on every operation.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/host.rs`
- `cosmo_host/native/trading_core/src/iceberg_archive.rs`
