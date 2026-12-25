<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (2/2)","sourcesHash":"cde63fa57f397bdff5a99e182432b1be661ed36b35e83a6c3f4e9fa4fc4d924e","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["omp-sandbox/crates/omp-sandbox-core/src/server.rs","omp-sandbox/crates/omp-sandbox-core/src/util.rs","omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs","omp-sandbox/crates/omp-sandbox-core/src/vm.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (2/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This part of the codebase implements the core's newline-JSON stdio server, shared process and OS helpers, and the Rust-to-Node boundary for the agentOS VM.

## Interface

- `omp-sandbox/crates/omp-sandbox-core/src/server.rs` exports `error_reply`, `error_reply_str`, `error_reply_boxed`, and `run_server`. `run_server` reads requests from stdin, dispatches through its private `handle`, writes replies to stdout, and registers an event callback on `Core` that forwards event values through the same locked writer.
- `handle` dispatches ops `up`, `run_gsd_stage`, `answer_question`, `sandbox_status`, `abort`, `run_check`, `export_commits`, and `down` to `Core` methods, converting snake-case request fields such as `gsd_command`, `fallback_plan`, and `include_dirty` to the names expected downstream.
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs` exports `rid`, `redact_secrets`, `ExecResult`, `ExecOpts`, `build_command`, `exec_capture`, `wait_http`, `http_get_status`, `pid_alive`, `kill_tree`, `group_alive`, `owns_group`, `launched_wait`, `SpawnCfg`, and `StdioProc` with methods `spawn`, `spawn_with_stdout_file`, `spawn_redirect`, `write_line`, `write_raw`, `end_stdin`, `kill`, `wait_exit`, `close`, `take_stdout_rx`, `take_stderr_rx`, `exited`, `exit_code`, and `signal_code`.
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs` exports `SANDBOX_MOUNT`, `Vm` with `dispose`, `boot_vm`, `vm_round_trip`, `truncate_str`, `base64_encode`, and `base64_decode`. `Vm` implements `SeedFs` via `mkdir` and `write_file`; `boot_vm` is the only constructor shown.
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs` exports `SANDBOX_MOUNT` and handles ops `boot`, `write_file_text`, `write_file`, `mkdir`, `readdir`, `exec`, and `dispose` over stdin lines.

## Contracts

- `error_reply` maps a `PathRefused` downcast to code `path_refused`, a `StaleAnswerError` downcast to `stale_answer`, and any other error to `error`, always rendering the error's `Display` text.
- `handle` defaults missing `args` to `{}`, missing `op` to the empty string, and unknown ops to an `Err`; missing `stage_id`/`request_id` default to empty strings in several branches. It preserves the absent-vs-null distinction for `fallback_plan` and `fallback_model` by deleting those keys when absent.
- `run_server` skips blank lines, replies `{"ok": false, "error": "invalid json"}` without an id for unparseable lines, attaches the request `id` to both success and error replies, and on `down` flushes the reply, sleeps 200 ms, and exits. On stdin close it calls `Core::down_core`; a watchdog thread polls a signal-set flag every 200 ms and does the same before exiting.
- `build_command` always pipes stdin/stdout/stderr, clears the environment only when `env_full` is set, and on Unix calls `setsid` in `pre_exec` when `kill_group` or `detached` is set, and `dup2`s extra fds onto fds 3, 4, ….
- `exec_capture` returns code `None` with the spawn error in `stderr` when spawn fails. It truncates captured stdout past 4,000,000 bytes to its last 2,000,000 and stderr past 1,000,000 to its last 500,000, advancing to a char boundary. An overflowing timeout deadline is treated as no deadline; on deadline expiry it appends a timeout note to stderr and kills the process group with `SIGKILL` when `kill_group` is set, otherwise the child alone.
- `redact_secrets` applies six regex replacements in fixed order covering prefixed keys, JWTs, bearer tokens, `token`/`secret`/`password`/`api_key`-style assignments, 40+ hex runs, and 48+ base64-like runs.
- `http_get_status` rejects non-`http:​//` URLs and parses the status from the second whitespace token; `wait_http` retries every 250 ms until a status below 500 or timeout.
- `owns_group` scans numeric `/proc` entries, matches a process's group from its `stat` fields, and requires an exact NUL-separated environ segment equal to the marker; it falls back to `group_alive` only when the proc directory cannot be read.
- `StdioProc::close` ends stdin, waits the grace period, sends `SIGTERM`, waits again, then `SIGKILL` and a final 2 s wait. `write_line` records only the first stdin write error in `input_error`.
- `Vm::call` assigns monotonically increasing ids, removes pending slots on write failure, on a 300 s timeout, or 500 ms after the shim has exited, and resolves slots from stdout lines matching ids. `dispose` sends `dispose` then closes the process with a 1000 ms grace.
- `base64_encode` emits `=` padding for short final chunks; `base64_decode` skips bytes outside the alphabet, including `=`.
- In `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`, unparseable lines are dropped silently, unknown ops throw, `readdir` caps results at 20 entries, and the process exits after replying to `dispose`.

## Connections

- `omp-sandbox/crates/omp-sandbox-core/src/server.rs` depends on `crate::core::{Core, UpOpts}`, `crate::omp_rpc::{AnswerInput, StaleAnswerError}`, `crate::paths::PathRefused`, `serde_json`, and `libc` signal registration.
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs` depends on `crate::config::{base36, now_ms, random_hex}`, `regex`, and `libc` for signals, `setsid`, `dup2`, and `/proc` inspection.
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs` depends on `crate::config::{node_bin, root}`, `crate::paths::SeedFs`, `crate::providers::types::SandboxTier`, and `util::{SpawnCfg, StdioProc}`; it locates the shim under the crate's `src` directory and spawns it with the configured Node binary.
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs` depends on `@​rivet-dev/agentos-core` (`AgentOs`, `createSandboxHostFunctions`) and `sandbox-agent` (`SandboxAgent`).

## Review notes

- Check any change to op names or field casing in `handle` against both request producers and `Core` consumers, since translation is manual per op.
- Preserve the `PathRefused`/`StaleAnswerError` downcast distinction through boxed errors; changing error wrapping breaks the `code` contract.
- Verify output interleaving when adding writers: server replies and `Core` events share one mutex-guarded stdout writer.
- Re-test `exec_capture` truncation, deadline overflow, and process-group killing after touching `build_command`, `kill_tree`, or timeout logic.
- Keep the Rust and shim sides of the VM protocol in sync: op names, `data_b64` vs `data`, id types, and the `dispose`-then-exit sequence.
- Confirm `owns_group`'s `stat` field indexing and environ matching still identify only matching process groups when procfs parsing changes.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-core/src/server.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/util.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm-shim.mjs`
- `omp-sandbox/crates/omp-sandbox-core/src/vm.rs`
