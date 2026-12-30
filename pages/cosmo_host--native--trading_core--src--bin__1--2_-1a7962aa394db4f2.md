<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin (1/2)","sourcesHash":"3b212ae9061ec7e36bd3d2f091a8ba40b998ea034404ad146c211bf593e54def","sourceSha":"9a3a07cb8cd2c79d48c112a192df15d56e13b662","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/shadow_session.rs","cosmo_host/native/trading_core/src/bin/sqd_series.rs"]} -->
# cosmo_host/native/trading_core/src/bin (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains the executable drivers that exercise the `trading_core` library for backtesting, sample building, series ingestion, replay, and paper or shadow sessions.

## Interface

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaults `PLUME`/`100`. Runs `run_backtest` twice and prints a JSON summary with event, outcome and fill counts, equity, PnL, fees, both run hashes and `reproducible`. Exit `2` for usage, read, parse or quantity errors; `1` for backtest failure or mismatch.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `fetch <​dir>`, `build <​dir> <​out>`, `verify <​out>`. `fetch` writes SQD, DIA, Pyth and CMC payloads plus `meta.json`; `build` writes `archive.jsonl` and `manifest.json`; `verify` checks them. Exit `1` on error.
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`: `poll <​archive_dir> <​polls> <​interval_secs>`, `rebuild <​archive_dir>`, `verify <​archive_dir>`. Poll appends to `polls.jsonl`; rebuild rewrites the archive and manifest; verify compares against a fresh rebuild.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> (--expect-sha256 <​HEX> | --allow-unverified)`. Prints snapshot id, event count and SHA-256, labelled verified or unverified. Exit `2` for usage or config errors, `1` for replay failure.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `fetch <​payload-dir>`, `run <​payload-dir> [run-id] [out-file]`. Fetch writes payloads and `fetch_report.json`; run prints the session report as JSON and optionally writes it.
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`: `run <​series-dir> <​dia|sqd> <​out-dir> [run-id] [--spec <​strategy-spec.json>]`. Writes `shadow-report.json` and `evaluation-ledger.jsonl` under the out dir.
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`: `fetch-materialise <​series-dir> [blocks-back]`, `materialise <​stream.jsonl> <​series-dir> <​from> <​to> <​ingest-ts>`, `health-check <​payload-file> <​head|stream> [http-status]`. Exit `64` for usage, `2` for fetch, materialise or health-check halts.

## Contracts

`backtest_demo` refuses input over 64 MiB, over 1,000,000 events, or over a 256 MiB decoded working-set bound, checked during read and parse. It fingerprints the first result, drops it, re-runs, and compares run hash, input hash, tick count, hashed `outcomes`, `fills`, `equity_curve` and `halt_receipts`, and the whole `final_report`.

`build_sample` emits a completeness entry for every source, including missing or unparseable payloads. SQD completeness requires the recorded requested range, a matching `sqd_stream_sha256` for the on-disk stream, and distinct parsed blocks covering exactly that range. DIA and CMC require exactly one parsed event; Pyth requires every instrument in `PYTH_FEEDS` present at least once.

`dia_series_ingest` requires `polls` in `1..=600` and interval in `5..=300`. It refuses resolved paths inside `/data/administrator/paper-run-2026-12-29`, refuses symlinked series files, and serialises poll, rebuild and verify through a token-owned `.poll.lock`. Verify compares the full on-disk manifest, not only count and hash.

`iceberg_replay` requires a non-negative snapshot id and exactly one of `--expect-sha256` or `--allow-unverified`; the expected digest is trimmed, lowercased and must be 64 hex characters before the verified library call.

`paper_session` treats a present lesson-key secret differently from an absent one: absence yields the dev-default keyring, while a symlink, non-regular file, malformed file, or a non-`0600` owner secret errors. An environment override governs only when opted in with value `1`, canonicalises, and contains a whole `test`, `tests`, `shadow` or `throwaway` token; an armed override that does not govern errors.

`shadow_session` validates any loaded `BacktestSpec`, accepts a bare spec or an envelope's `backtest` member, refuses duplicate or valueless `--spec` and any other `--` option, and refuses P3 paths and an out dir inside the series dir, rechecked before and after creation. `sqd_series` accepts a stream chunk only when HTTP is `200` and every non-empty line is a JSON object with a `header` object and no `error` key, retrying up to 12 times.

## Connections

All binaries depend on `trading_core` modules: `archive`, `backtest`, `money`, `event`, `source`, `dia_series`, `sqd_series`, `shadow_session`, `iceberg_archive`, `host`, `learning` and `session`. External inputs are `curl` subprocesses, environment variables for Iceberg configuration and lesson-key overrides, `meta.json`, `fetch_report.json`, poll logs, strategy-spec JSON, and the fixed paths `/data/administrator/paper-run-2026-12-29` and `/data/administrator/cosmo-trading/lesson-key.secret`.

## Review notes

Check exit-code changes, bound constants and fingerprint fields in `backtest_demo`, and that dropping the first result is preserved. In `build_sample`, check completeness for missing, duplicate and truncated payloads. In `dia_series_ingest` and `shadow_session`, check symlink, lock and P3-guard ordering around writes. In `paper_session`, check every keyring branch: absent, present, malformed, symlinked, wrong-mode and override paths. In `iceberg_replay` and `sqd_series`, check argument parsing, digest normalisation, curl argument order and retry validation.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`
