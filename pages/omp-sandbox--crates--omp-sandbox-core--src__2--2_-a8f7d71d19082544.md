<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (2/2)","sourcesHash":"058d7c33bc4a9c08f4a8dca4b319a2730963003627a63776c546e8f740e92733","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["omp-sandbox/crates/omp-sandbox-core/src/paths.rs","omp-sandbox/crates/omp-sandbox-core/src/repo.rs","omp-sandbox/crates/omp-sandbox-core/src/server.rs","omp-sandbox/crates/omp-sandbox-core/src/util.rs","omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs","omp-sandbox/crates/omp-sandbox-core/src/vm.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of `omp-sandbox/crates/omp-sandbox-core/src` validates host paths and seed data, defines repository-seeding rules, serves the newline-JSON stdio protocol, provides process helpers, and bridges to the agentOS VM.

Interface (exported names and what calls them)

- `omp-sandbox/crates/omp-sandbox-core/src/paths.rs`: `workspace_roots`, `seed_roots`, `seed_skip`, `allowed_dir`, `PinnedDir`/`pin_dir`/`pin_still_named`/`pinned_path`/`unpin_dir`, `seed_files`, `read_seed_file`, `SeedFs`, `copy_seed`, and `PathRefused`. `copy_seed` calls `seed_files` and `read_seed_file`; `Vm` in `vm.rs` implements `SeedFs`.
- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`: `SeedRepo::from_json`, `LOGICAL_HOME`, `CHECK_BINS`, `CHECK_TIMEOUT_MS`, `sandbox_home`, `sandbox_path`, `seed_ref`, and `REPO_SEED_SCRIPT`. No call sites for these are shown in the given source.
- `omp-sandbox/crates/omp-sandbox-core/src/server.rs`: `error_reply`, `error_reply_str`, `error_reply_boxed`, and `run_server`. Internally `handle` dispatches ops to `Core` methods and `AnswerInput::from_json`; `serve` wraps `handle`.
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs`: `rid`, `redact_secrets`, `ExecResult`, `ExecOpts`/`build_command`, `exec_capture`, `wait_http`, `http_get_status`, `pid_alive`, `proc_start_ticks`, `OwnedPid`, `kill_tree`, `group_alive`, `owns_group`, `launched_wait`, `SpawnCfg`, and `StdioProc` with `spawn`, `spawn_redirect`, `spawn_with_stdout_file`, `write_line`, `end_stdin`, `kill`, `wait_exit`, `close`, `take_stdout_rx`, and `take_stderr_rx`.
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs` and `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`: `SANDBOX_MOUNT`, `Vm::dispose`, `boot_vm`, `vm_round_trip`, `truncate_str`, `base64_encode`, and `base64_decode`. `boot_vm` spawns the shim; `Vm::call` sends `boot`, `mkdir`, `write_file`, `write_file_text`, `readdir`, `exec`, and `dispose` ops matched by `handle` in the shim.

Contracts (invariants and failure behaviour the code enforces)

- `allowed_dir` refuses non-string, empty, NUL-containing, non-absolute, or `..`-containing input, nonexistent paths, non-directories, and canonical paths not strictly under a canonicalized allowlisted root, returning `PathRefused`.
- `pin_dir` opens with `O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC` and refuses if the descriptor metadata is not a directory or its `/proc/self/fd` target, or fallback canonical path plus dev/ino, does not equal the checked path. `pinned_path` returns the fd path only on matching dev/ino, else the name only if `pin_still_named` passes, else `PathRefused`.
- `seed_files` errors above depth 64 or on unreadable directories or entries other than `NotFound`; it records skips for `.git`, `.venv`, `node_modules`, symlinks, non-regular entries, non-UTF-8 names, and vanished entries. `read_seed_file` rejects empty, `.` or `..` components, rechecks parent directories, opens with `O_NOFOLLOW|O_NONBLOCK`, requires a regular file whose fd path matches, and refuses content over 64 MiB at stat or after reading one byte past the cap.
- `seed_ref` accepts only a branch name, shortening `refs/heads/`, with length at most 200, restricted characters, and no leading `refs/`, `-` or `/`, no trailing `/`, `.` or `.lock`, no `..`, `//`, dot-leading component, or `HEAD`. `sandbox_path` refuses paths outside `/sandbox/home`.
- `server.rs` replies `{"ok":false,"error":...,"code":...}` with `path_refused` for `PathRefused`, `stale_answer` for `StaleAnswerError`, otherwise `error`; `serve` converts panics to an error reply for the same `id`. Unknown ops and invalid JSON produce error replies.
- `util.rs` `exec_capture` forces detached execution, kills the process group with `SIGKILL` after exit or deadline, keeps only tail bytes of stdout and stderr past fixed caps, and treats an unrepresentable deadline as no deadline. `StdioProc::close` closes stdin, waits, sends `SIGTERM`, waits, then `SIGKILL`.
- `vm.rs` bounds each shim call at 300 seconds, fails calls after the shim exits beyond a 500 ms drain grace, and removes pending entries on write failure, timeout, or exit.

Connections (what it depends on)

- `paths.rs` depends on `crate::config::root`, `libc`, `serde_json`, and Unix filesystem metadata. `server.rs` depends on `crate::core::Core`, `crate::omp_rpc`, and `crate::paths::PathRefused`. `util.rs` depends on `crate::config` helpers, `libc`, and `regex`. `vm.rs` depends on `crate::config::{node_bin, root}`, `crate::paths::SeedFs`, `crate::providers::types::SandboxTier`, and `crate::util::StdioProc`.
- `vm-shim.mjs` depends on Node `readline`, `@​rivet-dev/agentos-core`, and `sandbox-agent`; `vm.rs` locates it under `crates/omp-sandbox-core/src/vm-shim.mjs` relative to `root()`.

Review notes (what to check when it changes)

- Check changes to canonicalization, relative-path computation, fd/dev/ino comparisons, and parent rechecks in `paths.rs` for races between check and use, and keep seed limits and skip behaviour in sync between walk and read.
- Check `server.rs` op argument renaming, especially absent versus null `fallback_plan` and `fallback_model`, thread routing for `up` versus other ops, and exit and flush behaviour on `down`, stdin close, and signals.
- Check `util.rs` redaction patterns and replacements together, process-group signalling and reaping order, timeout arithmetic, pipe-drain caps, and `OwnedPid` start-time verification before any signal.
- Check `repo.rs` ref rules against `REPO_SEED_SCRIPT` positional arguments, and `vm.rs`/`vm-shim.mjs` op names, id correlation, base64 handling, and mount paths together.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-core/src/paths.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/server.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs`
