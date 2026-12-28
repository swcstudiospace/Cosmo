<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (1/2)","sourcesHash":"b9bbb2307ce3de691c033da9d215f8f94c56f25b93ab4798288e087555e69cab","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["omp-sandbox/crates/omp-sandbox-core/src/attest.rs","omp-sandbox/crates/omp-sandbox-core/src/auth.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs","omp-sandbox/crates/omp-sandbox-core/src/config.rs","omp-sandbox/crates/omp-sandbox-core/src/core.rs","omp-sandbox/crates/omp-sandbox-core/src/gsd.rs","omp-sandbox/crates/omp-sandbox-core/src/lib.rs","omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is the Rust core that boots an auth broker, sandbox tier and VM, installs GSD, and drives omp RPC stages with receipts and event reporting.

## Interface

`omp-sandbox/crates/omp-sandbox-core/src/lib.rs` exports `attest`, `auth`, `config`, `core`, `gsd`, `omp_rpc`, `paths`, `providers`, `repo`, `server`, `util` and `vm`; only the first six plus binaries are shown here. `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs` calls `server::run_server()`. `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs` always calls `Core::up_shared`, optionally `Core::run_stage`, `Core::answer` and `Core::status`, then `Core::down_core`. In `omp-sandbox/crates/omp-sandbox-core/src/core.rs`, `Core` provides `up_shared`, `run_stage`, `answer`, `abort_stage`, `down_core`, `shutdown`, `status`, `run_check`, `export_commits` and test-only `attach_tier_for_tests`; its `EventBus::emit` scrubs values before invoking callbacks. `omp-sandbox/crates/omp-sandbox-core/src/attest.rs` provides `mock_attestation`, called by `Core` during bring-up. `omp-sandbox/crates/omp-sandbox-core/src/auth.rs` provides `AuthBroker::{new,env,start,stop,is_running}` and `free_port`, used by `Core`. `omp-sandbox/crates/omp-sandbox-core/src/config.rs` provides path, binary, version, model-routing and time helpers including `root`, `state`, `versions_json`, `omp_bin`, `bun_exe`, `stage_route`, `aedt`, `now_ms`, `base36` and `random_hex`. `omp-sandbox/crates/omp-sandbox-core/src/gsd.rs` provides `ensure_gsd`, `fill_cache`, `clear_stale_lock`, `host_work_dir`, `in_sandbox_copy`, `gsd_commands_on_host`, `write_omp_agents` and `tail`. `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs` provides `OmpRpcClient::{command,prompt,answer,abort,close,models,pending_questions}`, `AnswerInput`, `PendingQuestion`, `StaleAnswerError` and `text_of`.

## Contracts

`mock_attestation` returns `attestation="mock"`, `kind="mock"`, `hardware=false`, a `sha256:` hash of JSON containing `tier`, `versions_json()` and merged object fields from `extra`, plus `random_hex(16)` nonce and `aedt()` timestamp. `AuthBroker::start` requires the token command output to match `^\S{16,}$`, binds the broker to `127.0.0.1:<​free port>`, and errors if the process exits early or no listening line arrives within 30s; timeout paths kill the process. `UpOpts::from_json` records `invalid` for non-string `tiers`, `stage`, `seed`, `workspace_host_path` or `py_deps`, and `up_shared` returns that error before starting work. `Core::do_up` rejects more than one of `seed`, `seed_repo` and `workspace_host_path`, requires the VM round-trip to report `match=true` and `hostFnExit=0`, and tears down acquired resources on failure. `stage_route` errors on unknown stage or plan; `run_stage` also validates fallback plan/model shape. `run_check` rejects empty or non-string `argv`, binaries outside `CHECK_BINS`, and `cwd` containing `..`, and caps timeout at `CHECK_TIMEOUT_MS`. `export_commits` and `run_check` refuse work while shutting down, while a stage is unsettled, or while the workdir is already in use. `OmpRpcClient::answer` raises `StaleAnswerError` for unknown, answered, cancelled or closed questions, and plain error for a `confirm` without explicit yes/no values. `random_hex` panics if `/dev/urandom` cannot be opened or read.

## Connections

Code shown depends on `serde_json`, `sha2` and `regex`, and on sibling modules `crate::config`, `crate::util`, `crate::paths`, `crate::providers::{tiers,types}`, `crate::repo`, `crate::vm` and `crate::gsd`, whose internals are not shown here. It invokes external `omp`, `git`, `tar` and `npx -y @​opengsd/gsd-core@​<​GSD_CORE_VERSION>` processes, and reads environment variables such as `OMP_SANDBOX_ROOT`, `OMP_SANDBOX_STATE`, `OMP_SANDBOX_OMP`, `OMP_SANDBOX_BUN`, `OMP_SANDBOX_OPENSHELL`, `OMP_SANDBOX_PODMAN_IMAGE` and `OMP_SANDBOX_PASS_ENV`.

## Review notes

Check lock ordering around `Core`, `StageRec`, `EventBus` and `OmpRpcClient` state, especially callbacks invoked after snapshot-and-drop in `EventBus::emit` and lock-free waits in `abort_stage`/`down_core`. Check that secret values passed to the tier are registered before any event, receipt, status or log path can emit them, and that receipts remain `0600` in a `0700` directory. Check path handling in `allowed_dir`, `pin_dir`, `host_work_dir`, `stage_dir` and the symlink refusal in `gsd.rs` when changing seed, workspace or staging flows. Check fallback logic in `drive_with` only retries once and only when the prompt did not complete and no model was seen. Check waiter registration, timeout, exit and input-failure settlement in `omp_rpc.rs` so no `command` or `prompt` caller can wait indefinitely except the intentional unbounded `prompt_result` wait.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-core/src/attest.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/auth.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/config.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/core.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/gsd.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/lib.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs`
