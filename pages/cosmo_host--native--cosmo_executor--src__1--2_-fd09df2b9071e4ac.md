<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_executor/src (1/2)","sourcesHash":"d5570d9f2f43e40e14f1f93f5be1a50f241286407113ddb7dccd1530373ba7b1","sourceSha":"3ae1fa0ccd2d24d314d10f3df7900edb2ecda76e","sources":["cosmo_host/native/cosmo_executor/src/cancel.rs","cosmo_host/native/cosmo_executor/src/exec.rs","cosmo_host/native/cosmo_executor/src/frame.rs","cosmo_host/native/cosmo_executor/src/fs.rs","cosmo_host/native/cosmo_executor/src/guest.rs","cosmo_host/native/cosmo_executor/src/jobs.rs","cosmo_host/native/cosmo_executor/src/lib.rs","cosmo_host/native/cosmo_executor/src/main.rs","cosmo_host/native/cosmo_executor/src/search.rs","cosmo_host/native/cosmo_executor/src/server.rs"]} -->
# cosmo_host/native/cosmo_executor/src (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a Linux-only native executor that serves one host's framed requests against one work tree, performing file operations, searches, and commands in `cosmo_host/native/cosmo_executor/src/lib.rs`.

## Interface

- `cosmo_host/native/cosmo_executor/src/lib.rs` exports `VERSION` (`1`), `exec::DEFAULT_PATH`, and `server::{Server, ServeError, Stopper}`; it also exposes `pub mod guest`. Compilation fails on non-Linux targets.
- `cosmo_host/native/cosmo_executor/src/server.rs`: `Server::new(dir, token)` opens the tree and sweeps staging files; `Server::serve(input, output)` consumes `self` and returns `Result<​(), ServeError>`; `Server::stopper()` returns a cloneable `Stopper` whose `stop()` requests shutdown. `cosmo_host/native/cosmo_executor/src/main.rs` calls these from its binary `run()`.
- `cosmo_host/native/cosmo_executor/src/guest.rs` exports `read_token`, `hold`, `sole`, `end`, `wipe`, and `Signals::{catch, wait}`; `main.rs` selects `hold`/`sole`/`wipe`/`end` modes or normal serving from parsed flags.
- Internally, `Server::in_turn` in `server.rs` dispatches ops `exec`, `read`, `write`, `stat`, `list`, `search`, `job_start`, `job_wait`, `job_kill`, plus `kill` handled in `Server::accept`. Implementations are `Server::{exec, prepare}` in `exec.rs`, `Server::{read, write, stat, list, sweep, parent}` in `fs.rs`, `Server::search` in `search.rs`, and `Server::{job_start, job_wait, job_kill}` in `jobs.rs`.
- `cosmo_host/native/cosmo_executor/src/cancel.rs` provides crate-internal `Cancel::{new, cancel, cause, is_cancelled, event, on_cancel}`, `Cause::{Killed, TimedOut}`, `lock`, and the `Registration` guard; `frame.rs` provides `read_frame`, `envelope`, and `FrameWriter::{new, send, send_after}` used by server, exec, and jobs code.

## Contracts

- Framing in `frame.rs` is a 4-byte big-endian length plus one JSON object; `read_frame` returns `None` only at a clean frame boundary, `CutShort` on partial header/payload, and `TooLarge` above the caller's bound (`MAX_REQUEST_FRAME` is 8 MiB in `server.rs`). `FrameWriter` serializes under one mutex, keeps its first write failure, invokes `on_error` once at that failure, and returns `BrokenPipe` thereafter.
- `server.rs` requires the first frame to be a `hello` with `v == VERSION` and a token equal by `same`; otherwise it sends an `error` greeting and returns `ServeError::Protocol`. Duplicate request ids, missing/oversize ids, and non-exact field-name casing are rejected; held requests are bounded by `MAX_HELD`, `MAX_HELD_BYTES`, and `MAX_RUNNING` slots, with `kill` and refused requests bypassing slot acquisition.
- `cancel.rs`: the first `cancel(cause)` wins, later calls return without changing `cause`; hooks registered before cancellation run outside the lock after it is recorded, hooks registered after are stored only if not yet cancelled—actually not stored when `cause.is_some()`—and `Registration::drop` removes by id. `event()` lazily creates one descriptor via `sys::event`, signalling it immediately if already cancelled.
- `fs.rs::clean_path` rejects empty, over-4096, NUL-containing, and absolute paths, and textually collapses `.`/`..`; opens go through `sys::open_beneath` on `Server.root`. `read`/`write`/`list`/`search` enforce byte, line, entry, and depth limits shown in their constants, check `cancel.is_cancelled()` during scans, and map OS errors through `classify` to `Failure{code, message}` values such as `not_found`, `conflict`, `permission`, `outside_tree`, and `bad_request`.
- `fs.rs::write` requires `expect_hash` to be `"absent"` or 64 lower-case hex digits, stages content in a `.cosmo-*.tmp` file, holds `Server.writes` for the whole operation, rechecks the expected hash after staging, then uses link for absent targets or rename otherwise; `Staged::drop` unlinks any unrenamed staging file.
- `exec.rs::check_command` and `Server::prepare` bound argv/env counts and bytes, reject NULs and invalid env names, clear the inherited environment, and set only `PATH`, `HOME`, `LANG`, `TMPDIR`, caller env, and `COSMO_REQUEST=<​mark>`. `Running::wait` polls the pidfd descriptor and cancel event until exit, deadline, or error, then calls `kill_all`, which kills the leader's process group and rescans `/proc` for session members or mark carriers up to `KILL_ROUNDS` rounds.
- `jobs.rs` keeps at most `MAX_RUNNING_JOBS` running and `MAX_ENDED_JOBS` ended jobs; each stream retains only the last `JOB_BUFFER` bytes in `Ring`, with `after` reporting `lost` bytes. `Jobs::find` returns `not_found` for another owner's job, and `Jobs::close` cancels all jobs and prevents new starts.

## Connections

- Callers inside the crate depend on `crate::sys` for descriptor, polling, process, and randomness operations; that module's implementation is not in the given source, so only its call sites are described here.
- External crates visible in the given files are `serde`/`serde_json`, `base64`, `sha2`, `regex`, and `libc`, alongside `std` threads, mutexes/condvars, `/proc`, and `/sys/fs/cgroup/cgroup.procs` in `guest.rs`.
- `main.rs` reads the token from `COSMO_EXECUTOR_TOKEN` or, with `--token-frame`, from `guest::read_token` on unbuffered stdin, and installs `Signals` for `SIGINT`/`SIGTERM`/`SIGHUP` whose watcher thread calls `Stopper::stop`.

## Review notes

- Check any change to `envelope` in `frame.rs` against the single later full parse per op: it must still reject trailing data, non-object frames, and non-string ids, while preserving the `exact` lower-case field-name rule enforced in `accept`.
- Check cancellation changes for the ordering in `Cancel::cancel`, `Job::wake`, and `Running::wait`: wakeups are taken under the job lock, and `job_wait`/`job_kill` recheck `cancel.is_cancelled()` inside their condvar predicates.
- Check exec changes for reaping order: `kill_all` is documented in code to run before `child.wait()` reaps the leader, and `abandon` is the only path that defers reaping to a spawned thread.
- Check write-path changes for the pre-check `look`, post-staging `expect`, the single-writer lock, and the directory-sync failure being logged without converting a completed replacement into an error.
- Check guest changes for `members` requiring cgroup root `0::/`, the holder being the lowest pid whose cmdline is exactly `cosmo-executor --hold`, and `wipe` requiring prior `sole` only by caller discipline in `main.rs`, not by a check inside `wipe` itself.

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
