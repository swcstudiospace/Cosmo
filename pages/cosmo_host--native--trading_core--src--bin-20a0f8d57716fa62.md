<!-- openwiki:v1 {"module":"cosmo_host/native/trading_core/src/bin","sourcesHash":"b533cb1b7bbd4a4625b2c044b76cea2bb12a50316dd1dfb5dbbf9f854c7f1a09","sourceSha":"31d85db51d05e57e782d31f8ca83a397b37d41c3","sources":["cosmo_host/native/trading_core/src/bin/backtest_demo.rs","cosmo_host/native/trading_core/src/bin/build_sample.rs","cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs","cosmo_host/native/trading_core/src/bin/iceberg_replay.rs","cosmo_host/native/trading_core/src/bin/paper_session.rs","cosmo_host/native/trading_core/src/bin/sqd_series.rs","cosmo_host/native/trading_core/src/bin/witness_anchor.rs"]} -->
# cosmo_host/native/trading_core/src/bin

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This directory holds the `trading_core` crate's executable entry points for building market-data archives, replaying and backtesting them, running governed paper sessions, and anchoring witness batches.

## Interface

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`: `backtest_demo <​archive.jsonl> [instrument] [quantity]` (defaults `PLUME`, `100`); prints a pretty-JSON summary to stdout.
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`: `build_sample fetch <​dir>` | `build <​dir> <​out>` | `verify <​out>`; prints per-source counts, completeness, and data-quality tallies.
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`: `dia_series_ingest poll <​archive_dir> <​polls> <​interval_secs>` | `rebuild <​archive_dir>` | `verify <​archive_dir>`; prints one JSON object per poll or per rebuild/verify.
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`: `iceberg_replay --snapshot-id <​ID> [--expect-sha256 <​HEX>]`; prints snapshot id, event count, and digest lines.
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`: `paper_session fetch <​payload-dir>` | `run <​payload-dir> [run-id] [out-file]`; `run` prints the session report JSON and optionally writes it to the out-file.
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`: `sqd_series fetch-materialise <​series-dir> [blocks-back]` | `materialise <​stream.jsonl> <​series-dir> <​from> <​to> <​ingest-ts>` | `health-check <​payload-file> <​head|stream> [http-status]`.
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`: `witness_anchor --rpc-url <​url> --keypair <​file> [--program-id <​id>] [--airdrop-lamports <​n>] [--expected-genesis <​hash>]`; prints exactly one JSON receipt object to stdout.

## Contracts

- `backtest_demo.rs` refuses archives over 64 MiB (metadata pre-check plus a reader capped at bound+1), over 1,000,000 events (enforced during parse via `read_archive_bounded`), or decoding to over a 256 MiB working set; it runs the backtest twice, drops the first result, and compares run hash, input hash, tick count, per-collection content hashes, and the whole final report. Exit `2` covers usage, read, parse, bound, and quantity errors; exit `1` covers backtest failure or a non-reproducible pair.
- `build_sample.rs` always emits one completeness entry per source, with missing or unparseable payloads marked incomplete. SQD completeness requires the recorded stream SHA-256 to match the on-disk stream, a recorded requested range, and deduplicated parsed blocks exactly covering that range; DIA and CMC require exactly one parsed event; Pyth requires every `PYTH_FEEDS` instrument present at least once. All other completeness counts come from parsed payloads, not `meta.json` claims.
- `dia_series_ingest.rs` rejects archive directories resolving (symlinks included, bounded at 40 hops) into the hard-coded P3 artefact tree, rejects symlinked series files, and serialises poll/rebuild through a `create_new` `.poll.lock` carrying a pid:nanosecond token that `Drop` removes only if the token still matches. Writes use `O_NOFOLLOW` on Unix; `verify` refuses to run while a lock exists and compares full manifest equality plus archive bytes against a fresh rebuild.
- `iceberg_replay.rs` requires a non-negative integer snapshot id, normalises `--expect-sha256` to lowercase and requires 64 hex characters before use; with an expected hash it calls the library's verified replay, otherwise it labels the printed digest unverified. Usage/config errors exit `2`, replay failures exit `1`.
- `paper_session.rs` provisions the lesson keyring from the secret file only when that path is a regular non-symlink file (and, for the prepared owner path on Unix, has no group/world permission bits); a genuine `NotFound` yields the dev-default keyring, any other stat error propagates. The environment override governs only when opted in with value `1`, canonicalises successfully, and contains a whole `test`/`tests`/`shadow`/`throwaway` path token; an armed override that does not govern, or that vanishes before provisioning, is a hard error rather than a fallback.
- `sqd_series.rs` accepts a stream chunk only on HTTP 200 with every non-empty line a JSON object carrying a `header` object and no `error` key, retrying up to 12 times; `fetch-materialise` runs the health check before building the series and writes `portal-halt.json` on halt. `health-check` exits `2` on halt, unreadable payload, or unknown shape; usage errors exit `64`.
- `witness_anchor.rs` resolves the genesis pin before any RPC: a recorded pin for a known endpoint wins and a conflicting explicit pin errors; an unknown endpoint without `--expected-genesis` errors. It dials only `http(s)` URLs, polls for finalized status (90 polls) and transaction read-back (10 attempts), and sets receipt `ok` only when memo, root, inclusion proof, payer (equal to the signer), and genesis all match.

## Connections

These binaries depend on the `trading_core` library modules `archive`, `backtest`, `money`, `event`, `source` (SQD/DIA/Pyth/CMC adapters), `dia_series`, `iceberg_archive`, `host`, `learning`, `session`, `sqd_series`, `ledger`, and `witness`, plus `serde_json`. External interaction is via `curl` subprocesses (`build_sample.rs`, `dia_series_ingest.rs`, `paper_session.rs`, `sqd_series.rs`, `witness_anchor.rs`), the filesystem, environment variables (`ICEBERG_*` through `IcebergReplayConfig::from_env`, the `COSMO_TRADING_*` lesson-key variables), and the system clock.

## Review notes

- Check exit-code and stdout/stderr separation per binary: several paths print receipts to stdout even on failure (`witness_anchor.rs`, `sqd_series.rs` health-check), while `backtest_demo.rs` and `paper_session.rs` keep errors on stderr; changing a print target breaks scripted callers.
- Check argument parsing edge cases: only `iceberg_replay.rs` explicitly distinguishes a missing flag value from a following flag; the others index or default differently (e.g. `sqd_series.rs` silently defaults an unparseable `blocks-back` to 1000, `witness_anchor.rs` consumes the next argument unconditionally).
- Check bound arithmetic for overflow and early-exit behaviour: the working-set cap in `backtest_demo.rs` uses saturating multiplication/subtraction, and the symlink resolver in `dia_series_ingest.rs` degrades to the lexical path past depth 40 — verify neither weakens the stated refusals.
- Check `expect(...)` serialisation sites and `unwrap_or(0)` clock reads: a panic or a zero timestamp changes output shape rather than producing the documented error exit.
- Check that any new source or feed is added to every completeness path, the fetch-report allowlists in `paper_session.rs` (unknown source/file strings are dropped), and the manifest comparisons in `dia_series_ingest.rs`, so a partial update cannot pass verification by matching only counts or hashes.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/trading_core/src/bin/backtest_demo.rs`
- `cosmo_host/native/trading_core/src/bin/build_sample.rs`
- `cosmo_host/native/trading_core/src/bin/dia_series_ingest.rs`
- `cosmo_host/native/trading_core/src/bin/iceberg_replay.rs`
- `cosmo_host/native/trading_core/src/bin/paper_session.rs`
- `cosmo_host/native/trading_core/src/bin/sqd_series.rs`
- `cosmo_host/native/trading_core/src/bin/witness_anchor.rs`
