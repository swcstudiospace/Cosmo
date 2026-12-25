<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (1/2)","sourcesHash":"1acb42f820cd6bc60f1e1ca2fd6bc2c5c77448820bb59f213147b1d5ead50193","sourceSha":"934bb5da22865a7afa2fb105b98f73e707d766d5","sources":["omp-sandbox/crates/omp-sandbox-core/src/attest.rs","omp-sandbox/crates/omp-sandbox-core/src/auth.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs","omp-sandbox/crates/omp-sandbox-core/src/config.rs","omp-sandbox/crates/omp-sandbox-core/src/core.rs","omp-sandbox/crates/omp-sandbox-core/src/gsd.rs","omp-sandbox/crates/omp-sandbox-core/src/lib.rs","omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs","omp-sandbox/crates/omp-sandbox-core/src/paths.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This crate implements the host-side core that starts an auth broker, sandbox tier, agentOS VM, and GSD tooling, then drives omp RPC stages and records receipts.

## Interface

`omp-sandbox/crates/omp-sandbox-core/src/lib.rs` declares modules `attest`, `auth`, `config`, `core`, `gsd`, `omp_rpc`, `paths`, `providers`, `repo`, `server`, `util`, and `vm`; only the first seven listed here plus the binaries are shown in this excerpt.

`omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs` exposes `main`, which calls `omp_sandbox_core::server::run_server`. `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs` exposes a CLI `main` and `run`; `run` calls `Core::up_shared`, optionally `Core::run_stage`, `Core::status`, and `Core::answer` through event callbacks, and `main` always calls `Core::down_core` before exiting. `omp-sandbox/crates/omp-sandbox-core/src/attest.rs` exports `mock_attestation`. `omp-sandbox/crates/omp-sandbox-core/src/auth.rs` exports `free_port` and `AuthBroker` with `new`, `env`, `start`, `stop`, and `is_running`.

`omp-sandbox/crates/omp-sandbox-core/src/config.rs` exports path, version, binary-resolution, model-routing, time, and randomness helpers including `root`, `state`, `versions_json`, `omp_bin`, `bun_exe`, `toolchain_root`, `stage_route`, `aedt`, `now_ms`, `base36`, and `random_hex`, plus constants such as `OMP_VERSION` and `MAGIC`. `omp-sandbox/crates/omp-sandbox-core/src/core.rs` exports `Core`, `UpOpts`, `DownReport`, `EventBus`, `StageRec`, `QuestionRec`, `TierArc`, `TERMINAL`, `pass_env`, and `pass_env_process`; `Core` provides `shared`, `up_shared`, `run_stage`, `run_check`, `export_commits`, `answer`, `abort_stage`, `down_core`, `shutdown`, `status`, and `attach_tier_for_tests`.

`omp-sandbox/crates/omp-sandbox-core/src/gsd.rs` exports `cache_dir`, `clear_stale_lock`, `fill_cache`, `fill_cache_at`, `host_work_dir`, `in_sandbox_copy`, `ensure_gsd`, `gsd_commands_on_host`, `write_omp_agents`, `IN_SANDBOX_CONVERT`, and `tail`. `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs` exports `OmpRpcClient`, `PendingQuestion`, `AnswerInput`, `StaleAnswerError`, `RpcFrame`, and `text_of`. `omp-sandbox/crates/omp-sandbox-core/src/paths.rs` exports `PathRefused`, `PinnedDir`, `SeedFs`, `workspace_roots`, `seed_roots`, `seed_skip`, `allowed_dir`, `pin_dir`, `pin_still_named`, `pinned_path`, `unpin_dir`, `seed_files`, `read_seed_file`, and `copy_seed`.

## Contracts

`mock_attestation` always returns `attestation: "mock"`, `kind: "mock"`, and `hardware: false`; its `measurement` is `sha256:` plus the hex SHA-256 of the JSON object built from `tier`, `versions_json()`, and merged top-level fields from `extra`, and it adds `nonce` from `random_hex(16)` and `issuedAt` from `aedt()`.

`UpOpts::from_json` records `invalid` for non-string `tiers` entries, non-array `tiers`, malformed `stage` entries, and present-but-non-string `seed`, `workspace_host_path`, or `py_deps`; `Core::up_shared` returns that error before starting. `up_shared` also returns the cached `up_` value when `ready` is set, and rejects calls while `stopping` or `closed` is set. `Core::do_up` rejects more than one of `seed`, `seed_repo`, and `workspace_host_path`, runs startup inside `catch_unwind`, and on error calls `teardown`, appending leftover descriptions to the returned error when any exist. Startup requires the VM round-trip result to have `match == true` and `hostFnExit == 0`, and rejects seeding when `gitExit` is present and not `0`.

`AuthBroker::start` requires the token from `omp auth-broker token` to match `^\S{16,}$`, binds through `free_port`, spawns `auth-broker serve --bind=127.0.0.1:<​port>`, waits up to 30 seconds for a line containing `auth-broker listening`, kills the process on timeout paths, and errors if the process exits early. `stop` takes the process, kills gracefully, waits 5 seconds, then force-kills and waits 2 seconds. `Core` receipts are written under a `0700` receipts directory with file mode `0600`, gain `access`, `attestation: "mock"`, `tee`, and `writtenAt` fields, and write failures are returned to callers of `receipt`.

`EventBus::emit` replaces exact secret strings recursively in strings, arrays, and object values, snapshots callbacks before invoking them, and does not hold its callback lock while calling them. `run_stage`, `run_check`, and `export_commits` reject work while another stage is unsettled, while `workdir_user` is set, or while `unsettled` blocks new work; `run_stage` also validates fallback plan and model against `stage_route`. `abort_rec` does not overwrite a terminal status, waits at most 30 seconds for the stage `done` flag, and closes the client when present.

`allowed_dir` rejects empty, NUL-containing, relative, `..`-containing, nonexistent, and non-directory paths, and only accepts a canonical directory strictly inside one of the supplied roots. `seed_files` skips `.git`, `.venv`, `node_modules`, and symlinks, sorts names, and errors above depth 64 or on unreadable directories. `read_seed_file` rechecks parent directories, opens with `O_NOFOLLOW`, requires a regular file, and rejects files over 64 MiB. `OmpRpcClient::answer` returns `StaleAnswerError` for unknown, answered, cancelled, or closed request ids, and for `confirm` returns a plain error without removing the pending question when the answer is not an explicit yes/no value.

## Connections

`omp-sandbox/crates/omp-sandbox-core/src/core.rs` depends on `crate::attest`, `crate::auth`, `crate::config`, `crate::gsd`, `crate::omp_rpc`, `crate::paths`, `crate::providers`, `crate::repo`, `crate::util`, and `crate::vm`; the implementations of `providers`, `repo`, `util`, and `vm` are not shown in this excerpt. It calls `SandboxTier` methods including `exec`, `spawn_stdio`, `upload`, `download`, `settled`, `owned`, and `dispose` through `TierArc`.

`omp-sandbox/crates/omp-sandbox-core/src/gsd.rs` depends on `crate::config` and `crate::providers::types`, and invokes `npx`, `node`, and `sh` through the tier. `omp-sandbox/crates/omp-sandbox-core/src/paths.rs` depends on `crate::config::root` and on Unix `libc` calls for descriptor-based directory and file checks. `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs` depends on `crate::config::random_hex` and `crate::util::StdioProc`. `omp-sandbox/crates/omp-sandbox-core/src/config.rs` reads environment variables including `OMP_SANDBOX_ROOT`, `OMP_SANDBOX_STATE`, `HOME`, `PATH`, and multiple `OMP_SANDBOX_*` overrides, and locates the package root by looking for `sandbox/policy-podman.yaml`.

## Review notes

Check changes to `omp-sandbox/crates/omp-sandbox-core/src/core.rs` for lock ordering between the `Core` mutex, `EventBus` callback and secret locks, per-stage `StageRec` locks, and the `lifecycle` mutex, especially around `up_shared`, `down_core`, `abort_stage`, `drive_stage`, and event emission. Check that `settled`, `unsettled`, `workdir_user`, `stopping`, `closed`, and `ready` transitions still gate `run_stage`, `run_check`, and `export_commits` together.

Check changes to secret handling in `receipt`, `stage_receipt`, `status`, `run_check_inner`, `EventBus`, and `AuthBroker::env`, including which values are added by `set_secrets` and which outputs pass through `scrub`, `scrub_exact`, or neither. Check path changes in `allowed_dir`, `pin_dir`, `read_seed_file`, `copy_seed`, `stage_dir`, `stage_py_deps`, and `seed_repo_impl` for canonicalization, symlink, descriptor, and size-limit behaviour.

Check changes to `omp-sandbox/crates/omp-sandbox-core/src/gsd.rs` for the cache lock token comparison, stale-lock rename race, symlink handling in `cp_sync`, `write_omp_agents`, and `in_sandbox_copy`, and for the case where agent conversion returns zero. Check changes to `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs` for waiter registration before send, prompt acceptance versus `prompt_result` waiting, pending-question removal, and exit or input-failure settlement.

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
- `omp-sandbox/crates/omp-sandbox-core/src/paths.rs`
