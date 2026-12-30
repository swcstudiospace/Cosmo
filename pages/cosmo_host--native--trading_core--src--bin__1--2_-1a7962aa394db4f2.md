<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin (1/2)","sourcesHash":"22f023c8e3a55937f0f0886ba666283a4bc7145347faef3b331b6d407f9652e5","sourceSha":"3f49ba15c3b6d86064d93c53468f7685dfdce37b","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/shadow_session.rs","cosmo_host/native/trading_core/src/bin/sqd_series.rs"]} -->
# cosmo_host/native/trading_core/src/bin (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory contains the executable binaries that wrap the `trading_core` library for archive construction, replay, ingestion, and paper or shadow sessions.

## Interface

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaulting to `PLUME` and `100`; prints a JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `fetch <​dir>`, `build <​dir> <​out>`, or `verify <​out>`; `build` writes `archive.jsonl` and `manifest.json`, `verify` prints manifest fields.
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`: `poll <​archive_dir> <​polls> <​interval_secs>`, `rebuild <​archive_dir>`, or `verify <​archive_dir>`; prints one JSON line per poll or per rebuild/verify.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`; prints snapshot id, event count, and digest lines.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `fetch <​payload-dir>` writes payload files and `fetch_report.json`; `run <​payload-dir> [run-id] [out-file]` prints the session report JSON and optionally writes it.
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`: `run <​series-dir> <​dia|sqd> <​out-dir> [run-id] [--spec <​strategy-spec.json>]`; writes `shadow-report.json` and `evaluation-ledger.jsonl` under the out dir.
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`: `fetch-materialise <​series-dir> [blocks-back]`, `materialise <​stream.jsonl> <​series-dir> <​from> <​to> <​ingest-ts>`, or `health-check <​payload-file> <​head|stream> [http-status]`.

## Contracts

- `backtest_demo.rs` refuses archives over 64 MiB by metadata and capped read, over 1,000,000 events during parsing, and over a 256 MiB working-set estimate; it runs `run_backtest` twice, drops the first result after fingerprinting its hash, input hash, tick count, hashed collections, and whole `final_report`, and exits 0 only if the fingerprint matches the second run, 1 on run failure or mismatch, 2 on usage/input errors.
- `build_sample.rs` always emits one `SourceCompleteness` entry per source; DIA and CoinMarketCap are complete only on exactly one parsed event, Pyth only when every `PYTH_FEEDS` instrument appears, and SQD only when a hash-bound requested range in `meta.json` matches the deduplicated parsed block span.
- `dia_series_ingest.rs` rejects archive dirs resolving into `/data/administrator/paper-run-2026-12-29`, rejects symlinked series files, bounds polls to `1..=600` and intervals to `5..=300`, and serialises access with a token-owned `.poll.lock` file removed on drop only if its content still matches.
- `iceberg_replay.rs` rejects negative or non-integer snapshot ids, missing flag values, a following flag used as a value, and expected digests that are not 64 hex characters after trimming and lowercasing.
- `paper_session.rs` treats lesson-key absence as the dev default only on `NotFound`; it refuses symlink, non-regular-file, and group/world-readable production secret files, and honours the environment override only when opted in, canonicalised, and containing a whole `test`/`tests`/`shadow`/`throwaway` path token.
- `shadow_session.rs` validates any loaded `BacktestSpec`, refuses duplicate or valueless `--spec` and unknown `--` options, refuses P3-tree paths, and refuses an out dir resolved inside the series dir, re-checking before and after creation and refusing symlinked output leaves.
- `sqd_series.rs` accepts a stream chunk only when HTTP 200 and every non-empty line is a JSON object with a `header` object and no `error` key, retrying up to 12 times, and returns exit 2 when the health-check step yields a halt.

## Connections

These binaries depend on `trading_core::archive`, `trading_core::backtest`, and `trading_core::money` throughout; on `trading_core::source` adapters in `build_sample.rs`, `dia_series_ingest.rs`, and `paper_session.rs`; on `trading_core::dia_series`, `trading_core::iceberg_archive`, `trading_core::session`, `trading_core::host`, `trading_core::learning`, `trading_core::shadow_session`, and `trading_core::sqd_series` in the respective drivers. Several spawn `curl` as a subprocess, read environment variables and the system clock, and read or write files under caller-supplied directories.

## Review notes

Check that exit codes stay distinct for usage, input, and runtime failures; that byte, event, and working-set bounds in `backtest_demo.rs` are enforced before replay; that completeness in `build_sample.rs` remains derived from parsed payloads; that path resolution, lock ownership, and symlink checks in `dia_series_ingest.rs` and `shadow_session.rs` run before writes; that lesson-key fallback branches in `paper_session.rs` cannot downgrade a present secret; and that serialisation completes before either shadow artefact is written.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/shadow_session.rs`
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`
