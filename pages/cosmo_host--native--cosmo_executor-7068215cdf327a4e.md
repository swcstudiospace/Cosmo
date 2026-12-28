<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_executor","sourcesHash":"b953a493427f30ba86922074a6e863eb8a4dbb1f7d8a555e44713239ae2e280b","sourceSha":"2e6478a9129aba4cf024adb2a00bb64845e59780","sources":["cosmo_host/native/cosmo_executor/src/cancel.rs","cosmo_host/native/cosmo_executor/src/exec.rs","cosmo_host/native/cosmo_executor/src/frame.rs","cosmo_host/native/cosmo_executor/src/fs.rs","cosmo_host/native/cosmo_executor/src/guest.rs","cosmo_host/native/cosmo_executor/src/jobs.rs","cosmo_host/native/cosmo_executor/src/lib.rs","cosmo_host/native/cosmo_executor/src/main.rs","cosmo_host/native/cosmo_executor/src/search.rs","cosmo_host/native/cosmo_executor/src/server.rs","cosmo_host/native/cosmo_executor/src/sys.rs"]} -->
# cosmo_host/native/cosmo_executor

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This crate runs one session's tool calls inside one work tree over framed JSON on its standard streams.

## Interface

`cosmo_host/native/cosmo_executor/src/lib.rs` exports `VERSION` (`1`), `DEFAULT_PATH` from `cosmo_host/native/cosmo_executor/src/exec.rs`, `Server`, `Stopper`, and `ServeError` from `cosmo_host/native/cosmo_executor/src/server.rs`, and the public `guest` module; all other modules are crate-private. `cosmo_host/native/cosmo_executor/src/main.rs` parses `--root`, `--hold`, `--sole`, `--wipe`, `--end`, and `--token-frame`, then calls `Server::new`, `Server::stopper`, and `Server::serve`, or the `guest` entry points `hold`, `sole`, `end`, `wipe`, and `read_token`. `Server::serve` in `cosmo_host/native/cosmo_executor/src/server.rs` accepts the ops `exec`, `read`, `write`, `stat`, `list`, `search`, `job_start`, `job_wait`, `job_kill`, and `kill`, dispatching to handlers in `cosmo_host/native/cosmo_executor/src/exec.rs`, `cosmo_host/native/cosmo_executor/src/fs.rs`, `cosmo_host/native/cosmo_executor/src/search.rs`, and `cosmo_host/native/cosmo_executor/src/jobs.rs`. `exec` and `job_start` share `check_command`, `start`, and `Running::wait` through the `Sink` trait, implemented by `Frames` and `JobSink`.

## Contracts

Frames in `cosmo_host/native/cosmo_executor/src/frame.rs` are a 4-byte big-endian length plus one JSON object; requests are capped by `MAX_REQUEST_FRAME`, and `FrameWriter` serialises writes under a mutex, latching its first write failure. `Server::new` rejects an empty token and an unusable `/proc`; `greet` requires a `hello` with matching `v` and token before any request, otherwise it returns `ServeError::Protocol`. Duplicate live request ids, malformed envelopes, and non-lowercase field names are rejected; unknown ops and strict `deny_unknown_fields` decoding produce `Failure` with code `bad_request`. Concurrency is bounded by `MAX_RUNNING`, `MAX_HELD`, and `MAX_HELD_BYTES` in `cosmo_host/native/cosmo_executor/src/server.rs`, with `job_wait` and `job_kill` bypassing the run slots. In `cosmo_host/native/cosmo_executor/src/cancel.rs`, the first cancellation cause wins, later `cancel` calls are no-ops, hooks registered after cancellation are stored nowhere and never run, and `lock` recovers poisoned mutexes via `PoisonError::into_inner`. Paths pass `clean_path` and `sys::open_beneath`; `write` stages `.cosmo-*.tmp` files with `O_EXCL`, checks `expect_hash` or `"absent"` under the `writes` lock, then uses `link_in` for new files and `rename_in` for replacements. `exec` enforces argv/env/timeout/output caps, scrubs the child environment, and `kill_all` repeatedly scans `/proc` for the leader's session or the `COSMO_REQUEST` mark; `jobs` caps running/ended jobs and each stream's ring buffer.

## Connections

`cosmo_host/native/cosmo_executor/src/sys.rs` wraps `libc` calls the standard library lacks: `openat2` with `RESOLVE_BENEATH`, `pidfd_open`, `eventfd`, `poll`, and `getrandom`. `exec` and `jobs` depend on `Cancel` for timeouts and kills, on `FrameWriter` for streamed output, and on `/proc` for process discovery. `fs` and `search` depend on `sys::open_beneath`, `lstat_at`, and `names`, plus `sha2`, `base64`, and the `regex` bytes API. `cosmo_host/native/cosmo_executor/src/guest.rs` depends on `/proc/self/cgroup` and `/sys/fs/cgroup/cgroup.procs` and installs signal handlers via `Signals`. `main.rs` wires stdin/stdout files, the token from the environment or a first frame, and `SIGINT`/`SIGTERM`/`SIGHUP` to `Stopper::stop`.

## Review notes

Check any change to `cancel.rs` keeps hooks outside the state lock and signals the eventfd exactly on the first transition. In `exec.rs`, verify the leader is never reaped before `kill_all` finishes, since a reused pid would be signalled. In `fs.rs`, confirm new opens still go through `open_beneath` or `O_NOFOLLOW` and that `keep` still masks modes to `0o777 | S_ISVTX`. In `server.rs`, check that `answer` removes the id from `held` before the final frame becomes visible, and that `kill` and `job_kill` still bypass full queues.

<!-- openwiki:generated -->

## Files

- `cosmo_host/native/cosmo_executor/src/cancel.rs`
- `cosmo_host/native/cosmo_executor/src/exec.rs`
- `cosmo_host/native/cosmo_executor/src/frame.rs`
- `cosmo_host/native/cosmo_executor/src/fs.rs`
- `cosmo_host/native/cosmo_executor/src/guest.rs`
- `cosmo_host/native/cosmo_executor/src/jobs.rs`
- `cosmo_host/native/cosmo_executor/src/lib.rs`
- `cosmo_host/native/cosmo_executor/src/main.rs`
- `cosmo_host/native/cosmo_executor/src/search.rs`
- `cosmo_host/native/cosmo_executor/src/server.rs`
- `cosmo_host/native/cosmo_executor/src/sys.rs`
