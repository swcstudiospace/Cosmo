<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"b424591a1d58edc12a96ef4168d9bbe129be551cb32d9076f2e3ecf942258279","sourceSha":"8df3e047d4ce752f883ab9716597bfbff07e570b","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides the `trading_core` crate's command-line executables for backtesting, sample building, Iceberg replay, paper sessions, and witness anchoring.

## Interface

Each file is a binary crate with a `main` entry point and no library exports; operators invoke them directly:

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaults `PLUME` and `100`. Prints a pretty-JSON summary containing hashes, counts, and `reproducible`.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `build_sample fetch <​dir>`, `build <​dir> <​out>`, or `verify <​out>`. `build` writes `archive.jsonl` and `manifest.json`; internal helpers include `pyth_completeness`.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`. Prints snapshot ID, event count, digest, and manifest-match status.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `paper_session fetch <​payload-dir>` or `run <​payload-dir> [run-id] [out-file]`. `fetch` writes payload files plus `fetch_report.json`; `run` prints the session report JSON and optionally writes it to a file.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `witness_anchor --rpc-url <​url> --keypair <​file> [--program-id <​id>] [--airdrop-lamports <​n>] [--expected-genesis <​hash>]`. Stdout carries one JSON receipt or one JSON error object.

## Contracts

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs` refuses archives over 64 MiB (metadata pre-check and a capped reader), over 1,000,000 events via `read_archive_bounded`, and decoded working sets over 256 MiB via `canonical_archive_len_capped` with a 128-byte per-event allowance. It runs the backtest twice, drops the first result after fingerprinting it (run hash, input hash, tick count, content hashes of outcomes/fills/equity curve/halt receipts, whole final report), and exits 0 only if the fingerprint matches the second run; usage, IO, parse, bound, and quantity errors exit 2, backtest or reproducibility failures exit 1.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs` always emits a completeness entry per source. SQD is complete only when distinct parsed `ChainBlock` numbers exactly cover the `meta.json` requested range and the recorded `sqd_stream_sha256` matches the on-disk stream; otherwise expected is `None` and complete is false. DIA and CoinMarketCap each expect exactly 1 event; Pyth expects every `PYTH_FEEDS` instrument present at least once via `pyth_completeness`. Missing or unparseable payloads yield `complete: false` with zero received.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs` rejects missing flag values distinctly from a following flag, negative or non-integer snapshot IDs, unknown arguments, and malformed expected digests after trim/lowercase normalisation (exit 2). With `--expect-sha256` it calls the verified library path and prints `manifest match: true`; without it the digest line is labelled unverified.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs` refuses non-https fetch URLs and passes the URL to `curl` after `--`. `fetch_with_backoff` retries only HTTP 429 (CoinMarketCap: 4 attempts; SQD head: 2; DIA and Pyth: 1). In `run`, a feed whose recorded HTTP status is not 200 becomes `FeedState::Unavailable` with no events; an unreadable or unparseable payload becomes `FeedState::Failed`. `load_fetch_report` drops rows with unknown source or file values and keeps the last row per source. SQD enters `run` with no events regardless of its head-check status.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` resolves the genesis pin before any RPC: a recorded pin for a known endpoint wins, a conflicting explicit pin errors, and an unknown endpoint with no explicit pin errors. It rejects non-http(s) RPC URLs and places the URL after `--` in the curl argument vector. `run` returns `Ok(true)` only when memo, root, inclusion proof, payer, and genesis checks all pass; airdrop polling is bounded at 30 attempts, finalisation polling at 90, and transaction read-back at 10.

## Connections

All five depend on `trading_core` library modules: `archive` (all except `cosmo_host/native/trading_core/src/bin/paper_session.rs`), `backtest`, `money`, `event`, `source`, `iceberg_archive`, `session`, `learning`, `ledger`, and `witness`, plus `serde_json`. `cosmo_host/native/trading_core/src/bin/build_sample.rs`, `cosmo_host/native/trading_core/src/bin/paper_session.rs`, and `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` shell out to `curl` via `std::process::Command`; `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs` takes connection settings from environment variables through `IcebergReplayConfig::from_env`. Filesystem IO is via `std::fs`; timestamps via `std::time::SystemTime`.

## Review notes

Check exit-code changes per binary (they differ: `cosmo_host/native/trading_core/src/bin/build_sample.rs` exits 1 on usage errors, others use 2). In `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`, verify saturating arithmetic in the working-set cap and that any new result field is added to both the fingerprint and the comparison. In `cosmo_host/native/trading_core/src/bin/build_sample.rs`, confirm completeness stays payload-derived and the in-file regression tests (`f13`, `f15`, `f19`, `w7_pyth`) still cover their masking cases. In `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`, preserve the single-JSON-on-stdout property, genesis-pin precedence, and the `--` placement in `curl_args`.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
