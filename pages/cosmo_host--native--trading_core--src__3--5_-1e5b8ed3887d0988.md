<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src (3/5)","sourcesHash":"9ed7679239a27b98d1d8656ff60570bc42955d6b008c07c4e620b9dd41cab02d","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/trading_core/src/iceberg_archive.rs"]} -->
# cosmo_host/native/trading_core/src (3/5)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module in `cosmo_host/native/trading_core/src/iceberg_archive.rs` reconstructs `MarketEvent` values from an Iceberg snapshot and converts them to canonical archive bytes for hash comparison.

## Interface

- Constants: `TRADING_EVENTS_NAMESPACE` (`archive`), `TRADING_EVENTS_TABLE` (`trading_events`), `MAX_ID_STRING_BYTES` (1024), `MAX_PAYLOAD_JSON_BYTES` (1,048,576), `MAX_MAX_EVENTS` (10,000,000), `MAX_REPLAY_TIMEOUT_SECS` (86,400), `DEFAULT_OPERATION_TIMEOUT_SECS` (120), `DEFAULT_MAX_EVENTS` (1,000,000), and `DEFAULT_DEADLINE_SECS` (300).
- `IcebergReplayConfig` holds `rest_uri`, `warehouse`, `s3_endpoint`, `s3_access_key_id`, `s3_secret_access_key`, `s3_region`, `max_events`, and `deadline_secs`; `IcebergReplayConfig::from_env` builds it from `ICEBERG_*` variables, and its manual `Debug` impl prints both credential fields as `<​redacted>`.
- `load_events_at_snapshot(config, snapshot_id)` returns `Result<​Vec<​MarketEvent>, String>` in scan order; it is called by `replay_bytes_at_snapshot` in the same file and by the in-file tests.
- `replay_bytes_at_snapshot(config, snapshot_id)` calls `load_events_at_snapshot`, then `canonical_order`, then `archive_bytes`; `replay_bytes_at_snapshot_verified` calls it and then `verify_replay_sha256`.
- `verify_replay_sha256(bytes, expected_sha256)` returns `Result<​(), String>` and compares `sha256_hex(bytes)` with the trimmed, lowercased expected value.
- `events_from_batch(batch)` calls `events_from_batch_capped(batch, DEFAULT_MAX_EVENTS)`; both return `Result<​Vec<​MarketEvent>, String>` and are called by the loader path via the internal `events_from_batch_inner` and by the in-file tests.

## Contracts

- `from_env` requires non-empty `ICEBERG_S3_ACCESS_KEY_ID` and `ICEBERG_S3_SECRET_ACCESS_KEY` with no fallback, defaults the URIs, warehouse, and region when unset, and rejects empty, non-Unicode, non-numeric, zero, or over-cap values for `ICEBERG_REPLAY_MAX_EVENTS`, `ICEBERG_REPLAY_DEADLINE_SECS`, and `ICEBERG_REPLAY_TIMEOUT_SECS` instead of defaulting.
- `validate` enforces non-empty credentials, `1..=MAX_MAX_EVENTS` for `max_events`, and `1..=MAX_REPLAY_TIMEOUT_SECS` for `deadline_secs`; it runs in `from_env` and at the start of `load_events_at_snapshot`.
- `validate_endpoint` accepts only `http`/`https` URLs with a host; plaintext `http` is accepted only for `localhost`, a loopback IP, or an IPv4 address in 100.64.0.0/10, classified from the parsed `url::Host`, and its errors never echo the input value.
- `validate_warehouse` accepts only `[link removed]` with no backslash, control, or whitespace characters, no userinfo, query, or fragment, and no `.`/`..` segment in the raw value, parsed path, or host, after repeated percent-decoding of segments.
- `load_events_at_snapshot` rejects negative `snapshot_id` and returns an error when called inside a Tokio runtime; it builds a multi-thread runtime, applies one `deadline_secs` timeout to the spawned load, sets an `AtomicBool` cancellation flag and aborts the task handle on expiry, and shuts the runtime down in the background.
- Each catalog, table, scan, and batch-read operation is wrapped in `operation_timeout()`; the loader pre-checks each batch against the remaining `max_events` allowance before decoding on `spawn_blocking`, then re-checks the accumulated count with `check_event_cap`.
- `events_from_batch_capped` rejects `max_rows > MAX_MAX_EVENTS`; `events_from_batch_inner` clamps `max_rows` to that ceiling, rejects over-cap batches before column extraction, and checks the cancellation flag once per row.
- Row conversion requires every column present by name and non-null, caps `event_id`/`kind`/`source`/`instrument`/`chain` at `MAX_ID_STRING_BYTES` and `payload_json` at `MAX_PAYLOAD_JSON_BYTES` before copying, rejects negative or `u32`-overflowing integers with distinct messages, requires `confidence_bps <​= 10_000` and `schema_version == SCHEMA_VERSION`, and maps only `chain_block`, `chain_tx`, `chain_log`, and `price_tick` kinds, returning the fixed string `unknown event kind` otherwise.
- `payload_json` is parsed with `serde_json::from_str` into `BlockData`, `TxData`, `LogData`, or `PriceData` according to kind, and parse failures return a fixed message containing the kind but not the payload or serde error text.
- Timestamps are converted to microseconds from second, millisecond, microsecond, or nanosecond Arrow columns with checked multiplication, nanosecond values with a non-zero sub-second remainder rejected before scaling, and `micros_to_seconds` rejects negative values and non-whole-second remainders.
- String and integer extraction accepts `Utf8`/`LargeUtf8`, `Int32`/`Int64`, and dictionary-encoded variants; negative dictionary keys and out-of-bounds keys are explicit errors distinct from nulls.
- `redact_secrets` replaces raw, percent-encoded (upper and lower hex), JSON-escaped, `Debug`-escaped, and `\u{..}`-escaped spellings of both credentials, sorted longest-first, and the loader wraps its error strings with it.
- `ReplayStorage` delegates `exists`, `metadata`, `read`, `reader`, and `new_input` only after `checked` confirms the path passes `validate_warehouse` and parses to the configured bucket; `write`, `writer`, `delete`, `delete_prefix`, `delete_stream`, and `new_output` return the fixed `replay storage is read-only` error, and `ReplayStorageFactory::build` refuses when catalog properties change `s3.endpoint`.

## Connections

- Depends on `crate::archive` for `archive_bytes`, `canonical_order`, and `sha256_hex`, and on `crate::event` for `BlockData`, `EventKind`, `LogData`, `MarketEvent`, `PriceData`, `TxData`, and `SCHEMA_VERSION`.
- Depends on `iceberg` and `iceberg_catalog_rest` for `RestCatalogBuilder`, `TableIdent`, snapshot scans, and storage traits, on `iceberg_storage_opendal` for the underlying storage backend, and on `arrow_array`/`arrow_schema` for batch decoding.
- Depends on `tokio` for the runtime, per-operation timeouts, and `spawn_blocking`, on `url` for endpoint and warehouse parsing, and on `serde`/`serde_json` for config storage types and payload parsing.

## Review notes

- Check any change to caps or defaults (`DEFAULT_MAX_EVENTS`, `MAX_MAX_EVENTS`, `MAX_REPLAY_TIMEOUT_SECS`, string and payload byte caps) against both the parse functions and `validate`, since the same bounds are enforced in several places.
- Check changes to `secret_variants` or `redact_secrets` for a spelling a new error path could emit, and confirm loader, batch-decode, and config errors still pass through redaction or fixed strings.
- Check endpoint and warehouse changes against parsed-host classification and percent-decoded dot-segment detection, including userinfo, fragment, and non-decimal IPv4 forms exercised in the tests.
- Check changes to `ReplayStorage::checked` or `ReplayStorageFactory::build` so catalog-supplied locations and `s3.endpoint` cannot move reads outside the configured bucket or endpoint.
- Check timestamp unit conversions for overflow and sub-second rejection, and batch decoding for null, dictionary-key, and per-string cap handling before allocation.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/iceberg_archive.rs`
