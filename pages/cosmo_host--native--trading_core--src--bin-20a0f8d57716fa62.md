<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"845bb2b983492fb5d20bd2ebdd4e16f43b0be8b9abd70f79ed55c29f37be847f","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains four standalone `trading_core` binaries for backtest reproducibility, sample-archive construction, Iceberg replay, and witness anchoring.

## Interface

No library symbols are exported; the operating system invokes each binary's `main`, and all other functions are private helpers called from that entry point.

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: invoked as `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaulting instrument to `PLUME` and quantity to `100`. On success it prints one pretty-printed JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: invoked as `build_sample fetch <​dir>`, `build_sample build <​dir> <​out>`, or `build_sample verify <​out>`. `build` writes `archive.jsonl` and `manifest.json` under `<​out>` and prints per-source counts, completeness lines, notes, and data-quality counters.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: invoked as `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`, with connection settings read from the environment. It prints `snapshot_id:`, `events:`, a `sha256:` or `sha256 (unverified):` line, and a `manifest match:` line.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `main` calls `run`; invoked as `witness_anchor --rpc-url <​url> --keypair <​file> [--program-id <​id>] [--airdrop-lamports <​n>] [--expected-genesis <​hash>]`. It prints one JSON object to stdout on both the success/verification path and the hard-error path.

## Contracts

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs` refuses archives before replay when metadata or the capped read exceeds 64 MiB, when `read_archive_bounded` exceeds 1,000,000 events, or when `canonical_archive_len_capped` under a 256 MiB working-set budget (canonical length plus 128 bytes per event) returns `None`. It runs `run_backtest` twice with fixed spec values (`sma-crossover-demo`, windows 2/3, initial cash `100000`, fee 10 bps, slippage 5 bps, tolerance 5 bps, latency 1), drops the first result after fingerprinting it (run hash, input hash, tick count, content hashes of `outcomes`/`fills`/`equity_curve`/`halt_receipts`, and the whole `final_report`), and exits 0 only if every fingerprint component equals the second run. Exit 2 covers usage, file, parse, bound, and quantity errors; exit 1 covers backtest failure and non-reproducibility.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs` always pushes a completeness entry for each of SQD, DIA, Pyth, and CoinMarketCap, including missing or unparseable payloads. SQD is complete only when deduplicated parsed block numbers exactly cover the `meta.json` `sqd.from_block..to_block` range and the recorded `sqd_stream_sha256` matches the on-disk stream; otherwise that range is treated as unattestable. DIA and CoinMarketCap are complete only on a clean parse yielding exactly 1 event; Pyth is complete only when every instrument in `PYTH_FEEDS` appears at least once in the parsed events, via `pyth_completeness`.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs` rejects a flag value that is missing or itself starts with `--`, requires `--snapshot-id` to be a non-negative integer, and requires `--expect-sha256` (trimmed, lowercased) to be 64 ASCII hex characters, all with exit 2. With an expected hash it calls the verified replay function; without one it calls the unverified function and labels the printed digest unverified.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` places the RPC URL after `--` in the `curl` argument vector and refuses non-`http(s)` endpoints before spawning `curl`. `resolve_genesis_pin` returns the recorded pin for a known endpoint, errors when an explicit pin conflicts with it, uses the explicit pin only for unknown endpoints, and errors when neither exists; a genesis mismatch from `getGenesisHash` aborts before sending. It polls signature status up to 90 times for finalized confirmation, retries `getTransaction` up to 10 times, and reports `ok` in the receipt only when memo, root, payer, genesis, and the middle-leaf inclusion proof all match.

## Connections

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs` depends on `trading_core::archive` (`read_archive_bounded`, `canonical_archive_len_capped`, `sha256_hex`), `trading_core::backtest` (`run_backtest`, `BacktestSpec`), `trading_core::money::Decimal`, `serde_json`, and `std::env`/`std::io`/`std::process`.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs` depends on `trading_core::archive` (`build_archive_with_completeness`, `sha256_hex`, `verify_archive`, `Manifest`, `SourceCompleteness`), `trading_core::event::EventKind`, `trading_core::source` (the four adapters and `PYTH_FEEDS`), `serde_json`, and `curl` subprocesses for fetching.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs` depends on `trading_core::archive::sha256_hex` and `trading_core::iceberg_archive` (`IcebergReplayConfig`, `replay_bytes_at_snapshot`, `replay_bytes_at_snapshot_verified`).
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs` depends on `trading_core::ledger` (`Ledger`, `Account`, `Posting`), `trading_core::money::Decimal`, many `trading_core::witness` helpers (signing, memo parsing, genesis pins, inclusion proofs, `rpc_origin`), `serde_json`, and `curl` subprocesses for JSON-RPC.

## Review notes

- When changing `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`, check that all three size bounds still run before any replay, that the fingerprint still covers every result field compared for reproducibility, and that exit codes 2 versus 1 are preserved.
- When changing `cosmo_host/native/trading_core/src/bin/build_sample.rs`, check the embedded tests for payload-derived completeness, SQD requested-range measurement, distinct-block counting, and distinct Pyth feed instruments; any new source needs a completeness entry on its missing and unparseable paths too.
- When changing `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`, check that the verified path is still taken whenever `--expect-sha256` is present and that unverified output remains labelled as such.
- When changing `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`, check the embedded tests for `curl` argument ordering, genesis-pin precedence, and the rounded-up airdrop threshold, and that new output or error paths still emit exactly one JSON object and use `rpc_origin` rather than the full RPC URL.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
