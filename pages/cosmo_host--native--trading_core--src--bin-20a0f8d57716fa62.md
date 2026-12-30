<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"546e7415717738669e11485a8cf71a009cc08aff93c6c8c73dcfeb6429a63f2c","sourceSha":"4c31085bdc0a2df1c4aaf1134505fca5159ba40c","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/shadow_session.rs","cosmo_host/native/trading_core/src/bin/sqd_series.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains the `trading_core` executable entry points for building market-data archives, replaying them, ingesting DIA and SQD series, and running paper, shadow, Iceberg, and witness workflows.

## Interface (exported names and what calls them)

Each file defines a binary `main` invoked from the shell; no library code in the supplied sources calls them.

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaulting to `PLUME` and `100`; prints a JSON summary containing both run hashes and `reproducible`.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `fetch <​dir>`, `build <​dir> <​out>`, and `verify <​out>` for SQD, DIA, Pyth, and CoinMarketCap payloads.
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`: `poll <​archive_dir> <​polls> <​interval_secs>`, `rebuild <​archive_dir>`, and `verify <​archive_dir>`.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`; prints snapshot, event count, digest, and manifest-match lines.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `fetch <​payload-dir>` and `run <​payload-dir> [run-id] [out-file]`; also exports the internal `lesson_key_secret_path_from` logic to its unit tests.
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`: `run <​series-dir> <​dia|sqd> <​out-dir> [run-id]`, writing `shadow-report.json` and `evaluation-ledger.jsonl`.
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`: `fetch-materialise`, `materialise`, and `health-check` subcommands.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `--rpc-url`, `--keypair`, optional `--program-id`, `--airdrop-lamports`, and `--expected-genesis`; emits one JSON receipt.

## Contracts (invariants and failure behaviour the code enforces)

`backtest_demo.rs` refuses archives over 64 MiB before replay, limits reading to 64 MiB plus one byte, parses with a 1,000,000-event bound, then applies a 256 MiB decoded working-set bound; argument, read, parse, and quantity errors exit `2`, backtest failure or hash mismatch exits `1`. It runs `run_backtest` twice, drops the first result after fingerprinting its hash, archive hash, tick count, collection contents, and final report, and compares that fingerprint with the second run.

`build_sample.rs` always emits a completeness entry for SQD, DIA, Pyth, and CoinMarketCap, including missing or unparseable payloads; SQD requires the recorded requested range, a matching `sqd_stream_sha256`, and exact deduplicated block coverage, DIA and CoinMarketCap require exactly one event, and Pyth requires each `PYTH_FEEDS` instrument at least once.

`dia_series_ingest.rs` validates `polls` as `1..=600` and `interval_secs` as `5..=300`, refuses resolved paths inside `/data/administrator/paper-run-2026-12-29`, takes an exclusive token-owned `.poll.lock`, refuses symlinked series files, and writes with `O_NOFOLLOW` on Unix. `shadow_session.rs` applies P3 refusals to both input and output, refuses output inside the resolved series directory before and after creation, refuses symlinked output leaves, and serialises both artefacts before writing either.

`paper_session.rs` provisions a lesson key from a regular, non-symlink secret file; the prepared Unix path must have no group or other permission bits, metadata errors other than `NotFound` are errors, and an armed key-file override must canonicalise to a path containing a whole `test`, `tests`, `shadow`, or `throwaway` token. `iceberg_replay.rs` requires a non-negative snapshot ID and a normalised 64-character hexadecimal expected digest. `sqd_series.rs` accepts a stream chunk only on HTTP 200 when every non-empty line is a JSON object with a `header` object and no `error` key. `witness_anchor.rs` refuses non-HTTP(S) RPC URLs, resolves a genesis pin before RPC traffic, and reports failure through a single JSON object with exit `1`.

## Connections (what it depends on)

The binaries depend on `trading_core::archive`, `backtest`, `money`, `event`, `source`, `dia_series`, `iceberg_archive`, `session`, `host`, `learning`, `shadow_session`, `sqd_series`, `ledger`, and `witness`, plus `serde_json` and the Rust standard library. Several invoke `curl` as a subprocess and use the filesystem, environment arguments, system time, threads, and process exit codes. `iceberg_replay.rs` obtains connection settings through `IcebergReplayConfig::from_env`; `paper_session.rs` reads `COSMO_TRADING_LESSON_KEY_FILE` and `COSMO_TRADING_ALLOW_KEY_FILE_OVERRIDE`.

## Review notes (what to check when it changes)

Check that bounds are enforced before or during loading rather than after materialisation, exit codes and stderr/stdout placement remain stable, and fingerprint comparisons cover content rather than lengths alone. For path changes, test lexical, canonicalised, dangling-symlink, symlink-cycle, and swapped-after-check cases, plus lock ownership on drop. For completeness changes, verify missing, duplicate, truncated, and unparseable payloads for every source. For network changes, preserve URL-behind-`--` argument placement, retry and HTTP-status handling, genesis-pin precedence, and the checks that re-read written archives and manifests before success is reported.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
