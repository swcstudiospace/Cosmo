<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"65be6902ba0c02486129fcb40d217efdd70f2dde7e730706819b4f0604325ba0","sourceSha":"370771e93805302cf26deffc31510c11d943680e","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains the executable entry points that drive the trading core's offline replay, sample building, Iceberg replay, paper sessions, and witness anchoring from the command line.

## Interface

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `main() -> ExitCode`, invoked as `backtest_demo <​archive.jsonl> [instrument] [quantity]` with defaults `PLUME` and `100`. Prints a pretty-printed JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `main()` dispatching `fetch <​dir>`, `build <​dir> <​out>`, and `verify <​out>`. `build` writes `archive.jsonl` and `manifest.json`; `fetch` writes payload files and `meta.json`; status lines go to stdout.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `main()` requiring `--snapshot-id <​ID>` and optionally `--expect-sha256 <​HEX>`. Prints snapshot id, event count, and digest lines to stdout.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `main() -> ExitCode` dispatching `fetch <​payload-dir>` and `run <​payload-dir> [run-id] [out-file]`. `fetch` writes payload files and `fetch_report.json`; `run` prints the session report JSON and optionally writes it to the output file.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `main()` requiring `--rpc-url <​url>` and `--keypair <​file>`, with optional `--program-id`, `--airdrop-lamports`, and `--expected-genesis`. Exactly one JSON object is printed to stdout on success and failure paths.

## Contracts

- `backtest_demo.rs` refuses input before replay when file metadata exceeds 64 MiB, when the capped read exceeds 64 MiB, when `read_archive_bounded` exceeds 1,000,000 events, or when `canonical_archive_len_capped` exceeds a 256 MiB working-set cap reduced by `events.len() * 128`. Input and quantity errors exit `2`; backtest failures and a non-reproducible double run exit `1`. It runs `run_backtest` twice with a fixed `BacktestSpec`, fingerprints the first result by `run_hash`, archive hash, tick count, per-collection `sha256_hex` of JSON serialisations, and whole `final_report`, drops the first result, and compares every fingerprint element against the second run.
- `build_sample.rs` always pushes a `SourceCompleteness` entry for SQD, DIA, Pyth, and CoinMarketCap, including on missing or unparseable payloads. SQD completeness requires a recorded requested range whose `sqd_stream_sha256` matches the on-disk stream, a deduplicated `ChainBlock` count equal to `hi - lo + 1`, and first/last block numbers equal to the requested endpoints. DIA and CoinMarketCap require exactly one parsed event. Pyth requires every instrument in `PYTH_FEEDS` to appear at least once via `pyth_completeness`. Argument-shape errors and mode failures exit `1`.
- `iceberg_replay.rs` treats a missing flag value and a following `--` flag as distinct usage errors, requires a non-negative snapshot id, and normalises `--expect-sha256` to trimmed lowercase 64-character hex before use. Usage and config errors exit `2`, replay errors exit `1`. Without an expected hash it labels the digest `sha256 (unverified)`; with one it calls the verified library path.
- `paper_session.rs` honours the lesson-key path override only when the opt-in variable equals `1`, after canonicalisation, and only when a path component contains a whole `test`/`tests`/`shadow`/`throwaway` token; an armed override that does not govern is an error. `runner_keyring` uses `symlink_metadata`, falls back to the dev default only on `NotFound`, and rejects symlinks and non-regular files. `feed_input` parses a payload only when the recorded HTTP status is `200`; otherwise the feed enters as `Unavailable`, and unreadable or unparseable payloads enter as `Failed` with no events.
- `witness_anchor.rs` resolves the genesis pin before any RPC: a recorded pin for a known endpoint conflicts with a differing explicit pin as an error, and an endpoint with neither is refused. It compares the RPC genesis hash to the pin before sending, polls finalization up to 90 times and transaction read-back up to 10 times, and requires memo, root, payer, genesis, and inclusion-proof checks all true for `ok: true`.

## Connections

All five binaries depend on the `trading_core` library: `archive`, `backtest`, and `money` in `backtest_demo.rs`; `archive`, `event`, and `source` adapters in `build_sample.rs`; `archive` and `iceberg_archive` in `iceberg_replay.rs`; `backtest`, `host`, `learning`, `money`, `session`, and `source` in `paper_session.rs`; `ledger`, `money`, and `witness` in `witness_anchor.rs`. `build_sample.rs`, `paper_session.rs`, and `witness_anchor.rs` invoke `curl` via `std::process::Command`; `witness_anchor.rs` also reads a Solana keypair JSON file, and `iceberg_replay.rs` obtains connection settings from `IcebergReplayConfig::from_env`.

## Review notes

Check CLI parsing changes against exit codes and stdout shape, especially the single-JSON-object rule in `witness_anchor.rs` and the verified/unverified digest labelling in `iceberg_replay.rs`. Check any bound change in `backtest_demo.rs` for saturating arithmetic and for fingerprint coverage of every compared field. In `build_sample.rs`, check missing-file, unparseable, duplicate-block, and truncated-range cases still produce incomplete entries. In `paper_session.rs`, check the override opt-in, canonicalisation, whole-token, symlink, file-type, and dev-default-with-override-path branches together.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
