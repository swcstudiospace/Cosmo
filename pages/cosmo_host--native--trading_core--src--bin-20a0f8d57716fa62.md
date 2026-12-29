<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"f8641164f47ca37f3c4a1aae050a1d4ccf383b8be3b3e4e1f8cc73639552cd36","sourceSha":"fdca2545048c28cae95c11bfc1f4f3ca87a40323","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/sqd_series.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides the `trading_core` crate's executable entry points for archive replay, sample construction, paper sessions, SQD series materialisation, Iceberg replay, and witness anchoring.

## Interface

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `main() -> ExitCode`; usage `backtest_demo <​archive.jsonl> [instrument] [quantity]`, defaults `PLUME` and `100`. Prints a pretty-printed JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `main()` dispatches `fetch <​dir>`, `build <​dir> <​out>`, and `verify <​out>`. `build` writes `archive.jsonl` and `manifest.json`; `verify` prints manifest fields after `verify_archive` succeeds.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `main()` requires `--snapshot-id <​ID>`, accepts optional `--expect-sha256 <​HEX>`. Prints `snapshot_id`, `events`, and either `sha256:` with `manifest match: true` or `sha256 (unverified):` with a not-checked line.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `main() -> ExitCode` dispatches `fetch <​payload-dir>` and `run <​payload-dir> [run-id] [out-file]`; `run` defaults the run id to `paper-run-unset`, prints the session report JSON, and also writes it when an out-file is given.
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`: `main() -> ExitCode` dispatches `fetch-materialise <​series-dir> [blocks-back]`, `materialise <​stream.jsonl> <​series-dir> <​from> <​to> <​ingest-ts>`, and `health-check <​payload-file> <​head|stream> [http-status]`.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `main()` calls `run() -> Result<​bool, String>`; requires `--rpc-url` and `--keypair`, accepts `--program-id`, `--airdrop-lamports`, and `--expected-genesis`. Stdout receives one JSON receipt object on the paths shown in `main` and `run`.

## Contracts

In `backtest_demo.rs`, archives over `64 * 1024 * 1024` bytes, over `1_000_000` events via `read_archive_bounded`, or over a `256 * 1024 * 1024`-byte decoded working-set bound computed with `canonical_archive_len_capped` return exit code `2` before replay; the backtest runs twice, the first result is dropped after a fingerprint tuple is built, and exit is `SUCCESS` only when that fingerprint matches the second result, otherwise `1`.

In `build_sample.rs`, `build` appends a `SourceCompleteness` entry for each of SQD, DIA, Pyth, and CoinMarketCap even when a payload is missing or unparseable, with `complete: false` in those branches. SQD completeness requires the deduplicated parsed block count and first/last block numbers to match the `sqd.from_block`/`sqd.to_block` range from `meta.json`, and that range is discarded when `sqd_stream_sha256` does not equal `sha256_hex` of `sqd_stream.jsonl`. DIA and CoinMarketCap are complete only when parsing yields exactly one event; Pyth is complete only when `pyth_completeness` finds every `PYTH_FEEDS` instrument present at least once.

In `iceberg_replay.rs`, a flag value that is missing or begins with `--` exits `2` via `flag_value`/`usage_exit`, `--snapshot-id` must parse as a non-negative `i64`, and `--expect-sha256` is trimmed, lowercased, and must be 64 ASCII hex characters. With an expected hash it calls `replay_bytes_at_snapshot_verified`; without one it calls `replay_bytes_at_snapshot`.

In `paper_session.rs`, `curl_to_file` rejects non-`https:​//` URLs, `feed_input` returns `FeedState::Unavailable` with no events when the recorded HTTP status is not `Some(200)`, and returns `FeedState::Failed` with no events on payload read or parse errors. `load_fetch_report` drops rows whose source or file string is not one of the recognised literals and keeps the last row per source. `runner_keyring` uses `symlink_metadata`: `NotFound` yields `LessonKeyring::dev_default()`, a symlink or non-regular file returns an error, other metadata errors propagate, and a present regular file goes through `provision_keyring`.

In `sqd_series.rs`, `fetch_chunk` retries up to 12 attempts and accepts a chunk only when the captured HTTP status is `200` and `chunk_body_valid` passes, meaning every non-empty line parses as a JSON object with an object `header` and no `error` key. In `fetch_materialise`, a halted `portal_health_check_step` writes `portal-halt.json` and returns an error before `build_series` is called; those errors exit `2`.

In `witness_anchor.rs`, `resolve_genesis_pin` returns an error when an explicit pin differs from `expected_genesis_for_rpc`, uses the recorded pin when present, otherwise requires the explicit pin, and `run` returns an error when the RPC genesis differs from the resolved pin. `run` also errors when the sent signature differs from the locally computed signature, when confirmation reports an error via `confirmation_error`, when finalisation via `confirmation_finalized` does not occur within 90 polls, or when the fetched transaction is still null after 10 attempts.

## Connections

These binaries depend on `trading_core::archive`, `trading_core::backtest`, `trading_core::money`, `trading_core::event`, and `trading_core::source` (`build_sample.rs`, `paper_session.rs`); additionally `trading_core::iceberg_archive` (`iceberg_replay.rs`), `trading_core::host`, `trading_core::learning`, and `trading_core::session` (`paper_session.rs`), `trading_core::sqd_series` (`sqd_series.rs`), and `trading_core::ledger` and `trading_core::witness` (`witness_anchor.rs`). Network and subprocess access is through `std::process::Command` invoking `curl` in `build_sample.rs`, `paper_session.rs`, `sqd_series.rs`, and `witness_anchor.rs`; configuration also comes from `std::env::args`, environment variables read in `paper_session.rs` and via `IcebergReplayConfig::from_env` in `iceberg_replay.rs`, and the filesystem throughout.

## Review notes

Check CLI parsing and exit codes per binary, since they differ: `2` for usage and several input failures, `1` for backtest, replay, fetch, and session failures, `64` for `sqd_series` usage, and `1` with a single `{"ok": false, "error": ...}` object for `witness_anchor` errors. Check that any new bound in `backtest_demo.rs` is enforced before `run_backtest`, that completeness changes in `build_sample.rs` still emit an entry for missing and unparseable payloads, and that `paper_session.rs` changes preserve the last-row-wins handling in `load_fetch_report` and the non-200 to `Unavailable` mapping in `feed_input`. The files contain `#[cfg(test)]` modules in `build_sample.rs`, `paper_session.rs`, and `witness_anchor.rs` covering, among other cases shown, meta-independent completeness, requested-range SQD completeness, distinct-feed Pyth completeness, keyring fallback and override behaviour, `curl_args` argument placement, genesis-pin precedence, and `airdrop_needed` thresholds.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
