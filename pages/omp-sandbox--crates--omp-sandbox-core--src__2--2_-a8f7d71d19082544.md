<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (2/2)","sourcesHash":"32b3b6835f1d06c777057543150f903e4e74bdbba1e3713a4b2cecf7060814d9","sourceSha":"934bb5da22865a7afa2fb105b98f73e707d766d5","sources":["omp-sandbox/crates/omp-sandbox-core/src/repo.rs","omp-sandbox/crates/omp-sandbox-core/src/server.rs","omp-sandbox/crates/omp-sandbox-core/src/util.rs","omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs","omp-sandbox/crates/omp-sandbox-core/src/vm.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase provides repo seeding helpers, the newline-JSON stdio server, shared process utilities, and the agentOS VM boundary for the sandbox core.

## Interface

- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`: exports `SeedRepo` with `from_json`, `LOGICAL_HOME`, `CHECK_BINS`, `CHECK_TIMEOUT_MS`, `sandbox_home`, `sandbox_path`, `seed_ref`, and `REPO_SEED_SCRIPT`.
- `omp-sandbox/crates/omp-sandbox-core/src/server.rs`: exports `error_reply`, `error_reply_str`, `error_reply_boxed`, and `run_server`. `run_server` reads newline-delimited JSON requests from stdin, writes replies and unsolicited events to stdout, and dispatches `up`, `run_gsd_stage`, `answer_question`, `sandbox_status`, `abort`, `run_check`, `export_commits`, and `down` to `Core`.
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs`: exports `rid`, `redact_secrets`, `ExecResult`, `ExecOpts`, `build_command`, `exec_capture`, `wait_http`, `http_get_status`, `pid_alive`, `proc_start_ticks`, `OwnedPid`, `kill_tree`, `group_alive`, `owns_group`, `launched_wait`, `SpawnCfg`, and `StdioProc` with `spawn`, `spawn_with_stdout_file`, `spawn_redirect`, `write_line`, `end_stdin`, `kill`, `wait_exit`, `close`, `take_stdout_rx`, `take_stderr_rx`, `exited`, and `exit_code`.
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs`: exports `SANDBOX_MOUNT`, `Vm`, `boot_vm`, `vm_round_trip`, `truncate_str`, `base64_encode`, and `base64_decode`. `Vm` implements `SeedFs` via `mkdir` and `write_file`, and exposes `dispose`.
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`: exports `SANDBOX_MOUNT` and handles `boot`, `write_file_text`, `write_file`, `mkdir`, `readdir`, `exec`, and `dispose` ops over newline JSON.

## Contracts

- `sandbox_path` rejects any logical path that is not exactly `LOGICAL_HOME` or prefixed by `LOGICAL_HOME/`, and maps accepted paths onto `sandbox_home(sandbox_root)`.
- `seed_ref` strips a `refs/heads/` prefix, then rejects empty or over-200-character names, non-allowlisted characters, `refs/` prefixes, leading `-` or `/`, trailing `/` or `.`, trailing `.lock`, `..`, `//`, dot-leading components, and `HEAD`.
- `REPO_SEED_SCRIPT` runs `git init`, verifies the bundle, configures author and disables GPG signing, fetches and force-checks out the branch, exits 3 if `HEAD` is not the expected symbolic ref, appends exclude entries, deletes the bundle, then prints `git rev-parse HEAD` and the porcelain status line count.
- `error_reply` maps `PathRefused` to code `path_refused`, `StaleAnswerError` to `stale_answer`, and all other errors to `error`. Unknown ops fail with `unknown op`. Invalid JSON lines produce `{"ok": false, "error": "invalid json"}` and processing continues.
- In `run_gsd_stage`, absent `fallback_plan` and `fallback_model` are removed from the forwarded args so they stay distinguishable from explicit null.
- `exec_capture` forces detached mode, caps retained stdout at the last 2M bytes after 4M and stderr at the last 500k after 1M, kills the child's process group with `SIGKILL` after exit or timeout, waits up to 2s to drain pipes, and appends a timeout note to stderr. A spawn failure returns `code: None` with the error in stderr. A timeout too large for `Instant` arithmetic becomes no deadline.
- `redact_secrets` applies six regex replacements in order, using the paired entries of `REDACT_REPL`.
- `StdioProc` discards whole lines longer than 32 MiB, keeps draining pipes after a receiver is dropped, records only the first stdin write error in `input_error`, and `close` ends stdin, waits the grace period, sends `SIGTERM`, waits again, then `SIGKILL`.
- `OwnedPid::alive` requires the stored `/proc` start ticks to still match; `signal` only signals when `alive` holds.
- `Vm::call` times out after 300s, removes its pending entry on write failure, timeout, or shim exit after a 500ms grace, and `boot_vm` closes the shim process when the boot call fails. `base64_decode` skips bytes outside the base64 alphabet.

## Connections

- `server.rs` depends on `crate::core::{Core, UpOpts}`, `crate::omp_rpc::{AnswerInput, StaleAnswerError}`, and `crate::paths::PathRefused`, and uses `libc` signals on Unix.
- `util.rs` depends on `crate::config::{base36, now_ms, random_hex}`, the `regex` crate, `std::process`, and Unix-only `libc` facilities behind `#[cfg(unix)]` for `setsid`, `dup2`, `waitid`, and fd handling.
- `vm.rs` depends on `crate::config::{node_bin, root}`, `crate::paths::SeedFs`, `crate::providers::types::{SandboxTier, ExecOptsTier}`, and `crate::util::{SpawnCfg, StdioProc}`, and spawns `vm-shim.mjs` as a child process.
- `vm-shim.mjs` depends on `@​rivet-dev/agentos-core` and `sandbox-agent`, keeps a single module-level `vm`, and exits after `dispose`.

## Review notes

- When changing `server.rs`, check the snake_case-to-camelCase argument renaming per op, the absent-versus-null handling for fallback fields, the dedicated thread used for `up` versus per-request threads for other ops, the 5s `flush` on `down` and stdin close, and the `TERM_FLAG` watchdog path that runs `Core::shutdown` before exit.
- When changing `repo.rs`, verify `seed_ref` still refuses tag-like and detached forms and that `CHECK_BINS` and `CHECK_TIMEOUT_MS` stay consistent with callers outside this slice.
- When changing `util.rs`, check that `REDACT_RES` and `REDACT_REPL` stay index-aligned, that `exec_capture` still reaps the leader only after `kill_tree`, that `capture` does not split a UTF-8 character at the kept-tail boundary, and that duplicated exit-watcher logic in `StdioProc::spawn` and `spawn_redirect` stays in sync.
- When changing `vm.rs` or `vm-shim.mjs`, confirm both sides agree on op names, field spellings such as `data_b64`, and the id-correlated reply format, and that pending slots are cleaned up on every failure path.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/server.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs`
