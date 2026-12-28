<!-- openwiki:v1 {"module":"cosmo_host/native/cosmo_executor/src (1/2)","sourcesHash":"63c5e4950f82a015ca7a9d44d5cfa246fc05d25425c7316489374e69126eafee","sourceSha":"b1947a4830e8d44cd68308721d55a4344c60a860","sources":["cosmo_host/native/cosmo_executor/src/cancel.rs","cosmo_host/native/cosmo_executor/src/exec.rs","cosmo_host/native/cosmo_executor/src/frame.rs","cosmo_host/native/cosmo_executor/src/fs.rs","cosmo_host/native/cosmo_executor/src/guest.rs","cosmo_host/native/cosmo_executor/src/jobs.rs","cosmo_host/native/cosmo_executor/src/lib.rs","cosmo_host/native/cosmo_executor/src/main.rs","cosmo_host/native/cosmo_executor/src/search.rs","cosmo_host/native/cosmo_executor/src/server.rs"]} -->
# cosmo_host/native/cosmo_executor/src (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a Linux executor that serves one authenticated host's file, search, and command requests for one work tree over length-prefixed JSON frames.

## Interface

In `cosmo_host/native/cosmo_executor/src/lib.rs`, the public exports are `VERSION` (1), `exec::DEFAULT_PATH`, `server::{Server, ServeError, Stopper}`, and the `guest` module. In `cosmo_host/native/cosmo_executor/src/main.rs`, `main`/`run` parse `--root`, `--hold`, `--sole`, `--wipe`, `--end`, and `--token-frame`, obtain the token from a first frame or `COSMO_EXECUTOR_TOKEN`, then call `Server::new` and `Server::serve`; `--hold`, `--sole`, `--end`, and `--wipe` dispatch to `guest::{hold, sole, end, wipe}`. In `cosmo_host/native/cosmo_executor/src/guest.rs`, other public names are `read_token` and `Signals::{catch, wait}`. In `cosmo_host/native/cosmo_executor/src/server.rs`, `Server::serve` greets the host, then dispatches ops `exec`, `read`, `write`, `stat`, `list`, `search`, `job_start`, `job_wait`, `job_kill`, and `kill` to methods in `cosmo_host/native/cosmo_executor/src/exec.rs`, `cosmo_host/native/cosmo_executor/src/fs.rs`, `cosmo_host/native/cosmo_executor/src/search.rs`, and `cosmo_host/native/cosmo_executor/src/jobs.rs`. `cosmo_host/native/cosmo_executor/src/cancel.rs` exports crate-internal `Cancel`, `Cause`, `lock`, and `Registration`; `cosmo_host/native/cosmo_executor/src/frame.rs` exports crate-internal `read_frame`, `FrameWriter`, `envelope`, and `base64_data`.

## Contracts

`Cancel::cancel` in `cosmo_host/native/cosmo_executor/src/cancel.rs` keeps only the first `Cause`, signals the lazily created event descriptor if present, and runs registered hooks outside the state lock; `on_cancel` after cancellation stores no hook, and `Registration::drop` removes its hook. `lock` recovers poisoned mutexes via `PoisonError::into_inner`. Request structs use `deny_unknown_fields`; `decode` maps JSON failures to `bad_request`. In `cosmo_host/native/cosmo_executor/src/fs.rs`, `clean_path` rejects empty, overlong, NUL-containing, and absolute paths and textually collapses `.`/`..`; `classify` maps OS errors to `not_found`, `conflict`, `permission`, `not_a_directory`, `not_a_file`, `outside_tree`, or `internal`. `write` requires a 64-hex SHA-256 `expect_hash` or `"absent"`, serializes writes with `Server.writes`, stages content before checking the old hash, and then uses link-or-rename replacement. In `cosmo_host/native/cosmo_executor/src/exec.rs`, `check_command` bounds argv/env counts and bytes and rejects NULs and invalid env names; `exec` and job paths bound timeouts and output sizes with defaults when zero. `Running::wait` polls the pidfd and cancel event, kills on cancel/deadline/poll error, reaps only after `await_exit`, and converts negative exit codes via `Cancel::cause`. Jobs in `cosmo_host/native/cosmo_executor/src/jobs.rs` cap running and remembered-ended jobs, keep only the last `JOB_BUFFER` bytes per stream in `Ring`, scope `find` by `owner`, and cap concurrent waiters. `Server` in `cosmo_host/native/cosmo_executor/src/server.rs` rejects a wrong greeting version or token, duplicate or overlong request ids, and excess held requests/bytes; unknown ops return `bad_request`.

## Connections

All shown files depend on the unseen `crate::sys` for descriptor, poll, signal, random, hex, and process operations, so this page makes no claim about that module's internals. External crates visible in imports are `serde`/`serde_json`, `base64`, `sha2`, `regex`, and `libc`. Code reads `/proc` for process membership, output draining, directory listing via `/proc/self/fd`, and guest membership, and reads `/sys/fs/cgroup/cgroup.procs` in `cosmo_host/native/cosmo_executor/src/guest.rs`. `cosmo_host/native/cosmo_executor/src/exec.rs` spawns commands with a cleared environment plus `PATH`, `HOME`, `LANG`, `TMPDIR`, and `COSMO_REQUEST`, using `setsid` and `fchdir` in `pre_exec`.

## Review notes

Check that any change to `cosmo_host/native/cosmo_executor/src/cancel.rs` preserves first-cause wins and does not run hooks while holding `State`. In `cosmo_host/native/cosmo_executor/src/exec.rs`, check pidfd use before reaping, the repeated `kill_all` scans, pipe draining after `stop`, and truncation accounting in `Frames`. In `cosmo_host/native/cosmo_executor/src/fs.rs`, check `stage`/`Staged` cleanup, `expect` ordering, mode/ownership handling in `keep`, and that directory creation still goes through `enter`/`parent`. In `cosmo_host/native/cosmo_executor/src/server.rs`, check greeting comparison, id release inside `answer`'s `first` callback, slot exemptions for `job_wait`/`job_kill`, and drain behaviour. In `cosmo_host/native/cosmo_executor/src/guest.rs`, check signal-handler restoration, cgroup membership parsing, and that `wipe` follows the `sole` precondition expressed in code flow.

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
