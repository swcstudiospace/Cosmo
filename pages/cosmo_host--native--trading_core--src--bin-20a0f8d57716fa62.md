<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"51367902758f7131593024fdf81191c99a5af71d39e06b337265d49f2871c88f","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides four standalone binaries in `cosmo_host/native/trading_core/src/bin` for building a canonical market-data archive, backtesting it, replaying its Iceberg form, and anchoring a paper-ledger witness batch.

## Interface

No `pub` items are shown; entry is each binary's `main`, invoked from the shell.

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaulting to `PLUME` and `100`. Prints a pretty-JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `fetch <​dir>`, `build <​dir> <​out>`, or `verify <​out>`. Internal `fetch`, `build`, and `verify` return `Result<​(), String>`; in-file tests call `build` directly.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`, parsed by `flag_value`. Prints snapshot id, event count, and digest lines.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `main` delegates to `run() -> Result<​bool, String>`. Required flags are `--rpc-url` and `--keypair`; optional flags are `--program-id`, `--airdrop-lamports`, and `--expected-genesis`. In-file tests call `curl_args`, `resolve_genesis_pin`, and `airdrop_needed`.

## Contracts

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: archive byte size is checked from metadata and again after a read capped at `MAX_ARCHIVE_BYTES + 1` (64 MiB), parsing is capped at 1,000,000 events via `read_archive_bounded`, and decoded size is checked via `canonical_archive_len_capped` against a 256 MiB cap reduced by `events.len() * 128`. Open, read, parse, and invalid-quantity errors exit `2`; either `run_backtest` failure exits `1`. The spec is fixed except instrument and quantity. Exit is success only when `first.run_hash == second.run_hash && first == second`.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `build` requires `meta.json` with `ingest_ts`. SQD completeness requires a recorded `sqd.from_block`/`sqd.to_block` range with `hi >= lo`, a deduplicated `ChainBlock` count equal to the range size, and first/last block numbers equal to the range ends; absent range, missing payload, or parse error yields `complete: false`. DIA and CoinMarketCap entries expect exactly one parsed event; Pyth expects `PYTH_FEEDS.len()` events. Missing or unparseable payloads still produce completeness entries with `received: 0`. `build` writes `archive.jsonl` and `manifest.json`; `verify` reloads both and calls `verify_archive`. `main` exits `1` on any returned error, including wrong argument shape.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: missing `--snapshot-id`, negative or non-integer ids, unknown arguments, flag values that are missing or begin with `--`, malformed expected digests after trim/lowercase (must be 64 hex characters), and `IcebergReplayConfig::from_env` errors exit `2`; replay errors exit `1`. With an expected digest it calls `replay_bytes_at_snapshot_verified`, otherwise `replay_bytes_at_snapshot` and labels the printed digest unverified.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `rpc` rejects non-`http(s)` URLs before spawning `curl`, and `curl_args` places the URL after `--`. Genesis resolution returns the recorded pin from `expected_genesis_for_rpc` when present and errors if an explicit pin differs; with no recorded pin the explicit pin is required. A fetched genesis hash differing from the resolved pin returns an error before blockhash or transaction construction. Polling is bounded: 30 balance polls after an airdrop, 90 signature-status polls for finalization, and 10 `getTransaction` attempts. `Ok(false)` exits `1`; `Err` prints one `{"ok": false, "error": ...}` object and exits `1`. The success receipt's `ok` is the conjunction of memo, root, inclusion-proof, payer, and genesis comparisons.

## Connections

Code depends on `trading_core::archive`, `trading_core::backtest`, `trading_core::money::Decimal`, `trading_core::event`, `trading_core::source` adapters and `PYTH_FEEDS`, `trading_core::iceberg_archive`, and `trading_core::ledger`/`trading_core::witness`; it also uses `std::env`, filesystem and `std::process::Command`, `serde_json`, and system time. `cosmo_host/native/trading_core/src/bin/build_sample.rs` and `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` invoke a `curl` subprocess; endpoint strings are constants in `build_sample.rs`, while `witness_anchor.rs` receives its RPC URL by flag. `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs` obtains connection settings through `IcebergReplayConfig::from_env`.

## Review notes

Check bound checks in `cosmo_host/native/trading_core/src/bin/backtest_demo.rs` stay ahead of `run_backtest` and that exit codes `1` versus `2` are preserved per failure site. In `cosmo_host/native/trading_core/src/bin/build_sample.rs`, check any change to which `meta.json` fields feed completeness, especially the SQD requested-range path versus the payload-derived DIA, Pyth, and CoinMarketCap paths. In `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`, check flag-value parsing and that unverified output remains labelled when no digest is supplied. In `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`, check genesis-pin precedence, the `--` placement in `curl_args`, and that every path still emits a single JSON object on stdout.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
