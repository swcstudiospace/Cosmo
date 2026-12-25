<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src (1/2)","sourcesHash":"18f86346ff1ef767dfb54cf283bf111c7649e2c8bcf875d6b1a8795119724438","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["omp-sandbox/crates/omp-sandbox-core/src/attest.rs","omp-sandbox/crates/omp-sandbox-core/src/auth.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs","omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs","omp-sandbox/crates/omp-sandbox-core/src/config.rs","omp-sandbox/crates/omp-sandbox-core/src/core.rs","omp-sandbox/crates/omp-sandbox-core/src/gsd.rs","omp-sandbox/crates/omp-sandbox-core/src/lib.rs","omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs","omp-sandbox/crates/omp-sandbox-core/src/paths.rs","omp-sandbox/crates/omp-sandbox-core/src/repo.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src (1/2)

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This crate implements the host-side sandbox core that boots an auth broker, sandbox tier, agentOS VM and GSD tooling, then drives omp RPC stages and records receipts.

## Interface

- `omp-sandbox/crates/omp-sandbox-core/src/lib.rs` declares modules `attest`, `auth`, `config`, `core`, `gsd`, `omp_rpc`, `paths`, `providers`, `repo`, `server`, `util` and `vm`.
- `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox-core.rs`: `main()` calls `server::run_server()`. `omp-sandbox/crates/omp-sandbox-core/src/bin/omp-sandbox.rs`: `main()`/`run()` call `Core::shared()`, `Core::up()`, `Core::run_stage()`, `Core::answer()`, `Core::status()`, `Core::down_core()` and `EventBus::on()`; `run` auto-answers `question` events with a default `AnswerInput` and polls `status()` for a terminal stage state.
- `omp-sandbox/crates/omp-sandbox-core/src/attest.rs`: `mock_attestation(tier, extra)` returns a JSON document. `omp-sandbox/crates/omp-sandbox-core/src/auth.rs`: `AuthBroker::{new, env, start, stop, is_running}`, `free_port()` and `read_to_string_limited()`.
- `omp-sandbox/crates/omp-sandbox-core/src/config.rs`: path and binary resolvers including `root()`, `state()`, `home()`, `omp_bin()`, `bun_exe()`, `openshell_bin()`, `podman_bin()`, `node_bin()`; version constants `OMP_VERSION`, `GSD_CORE_VERSION`, `AGENTOS_CORE_VERSION`, `OPENSHELL_VERSION`; routing via `plan_models()`, `stage_models()`, `stage_route()`, `PLANS`, `PLAN_PREFERENCE`; time and ID helpers `aedt()`, `aedt_at()`, `now_ms()`, `base36()`, `random_hex()` and `MAGIC`.
- `omp-sandbox/crates/omp-sandbox-core/src/core.rs`: `Core::{new, shared, up, attach_tier_for_tests, run_check, export_commits, run_stage, answer, abort_stage, down_core, status}`, `UpOpts::from_json()`, `EventBus::{new, on, set_secrets, emit}`, `pass_env()`, `pass_env_process()`, plus `StageRec`, `QuestionRec`, `DownReport` and `TERMINAL`.
- `omp-sandbox/crates/omp-sandbox-core/src/gsd.rs`: `ensure_gsd()`, `fill_cache()`, `fill_cache_at()`, `clear_stale_lock()`, `cache_dir()`, `host_work_dir()`, `write_omp_agents()`, `gsd_commands_on_host()`, `in_sandbox_copy()`, `tail()` and constants `STALE_LOCK_MS`, `GENERATED_MARK`, `IN_SANDBOX_CONVERT`.
- `omp-sandbox/crates/omp-sandbox-core/src/omp_rpc.rs`: `OmpRpcClient::{new, closed, exit_code, input_error, models, pending_questions, on_question, on_frame, on_question_cancelled, send, command, prompt, answer, answer_recommended, abort, close}`, `AnswerInput::{from_json, to_json}`, `PendingQuestion`, `StaleAnswerError` and `text_of()`.
- `omp-sandbox/crates/omp-sandbox-core/src/paths.rs`: `allowed_dir()`, `pin_dir()`, `pin_still_named()`, `pinned_path()`, `unpin_dir()`, `seed_roots()`, `workspace_roots()`, `seed_skip()`, `seed_files()`, `read_seed_file()`, `copy_seed()`, `components()`, `PinnedDir`, `PathRefused` and the `SeedFs` trait.
- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`: `SeedRepo::from_json()`, `seed_ref()`, `sandbox_home()`, `sandbox_path()` and constants `LOGICAL_HOME`, `CHECK_BINS`, `CHECK_TIMEOUT_MS`, `REPO_SEED_SCRIPT`.

## Contracts

- `mock_attestation` merges `extra` object keys into `{tier, versions}`, serialises that object, and sets `measurement` to its SHA-256 hex digest prefixed `sha256:`; the returned `attestation` and `kind` are `mock`, `hardware` is `false`, and `nonce` is `random_hex(16)`.
- `AuthBroker::start` requires the token command output to match `^\S{16,}$`, binds via `free_port()`, waits up to 30 seconds for an `auth-broker listening` line, and kills the process on timeout; `stop` escalates from `kill(false)` after 5 seconds to `kill(true)` after 2 more seconds.
- `Core::up` rejects `UpOpts.invalid`, rejects more than one of `seed`/`seed_repo`/`workspace_host_path`, and returns the cached `up_` value when `ready`. A failed `do_up` runs `teardown()` and appends leftovers to the error. `run_stage` and `run_check` reject work while `stopping`, and `run_stage` also requires `ready`, no `unsettled` value, and every existing `StageRec.settled` to be true.
- `stage_route` rejects unknown stages and plans; `run_stage` rejects a `fallbackPlan` that is neither null nor the route's `fallback_plan`, and a `fallbackModel` without an approved fallback plan or outside that plan's provider prefix. In `drive_with`, fallback runs once, only when the prompt did not complete, `models()` is empty, `fallback_from` is unset, and status is not `aborted`.
- `UpOpts::from_json` records `invalid` for non-string `tiers` entries, malformed `stage` entries, and non-string `seed`, `workspace_host_path` or `py_deps`. `allowed_dir` requires a non-empty, NUL-free, absolute, `..`-free path that canonicalises to a directory strictly under a canonicalised root. `seed_ref` rejects empty, overlong, `refs/`-prefixed, `HEAD`, `-`/`/`-leading, `/`/`.`/`.lock`-trailing, `..`, `//` and dot-component branch names.
- `run_check_inner` requires a non-empty string `argv`, `argv[0]` in `CHECK_BINS`, and a `cwd` without `..` after joining to the tier workdir. Receipts are written under a `0700` directory with file mode `0600`, with `access`, `attestation: "mock"`, `tee` and `writtenAt` inserted. `random_hex` panics if `/dev/urandom` cannot be opened or read exactly.
- `OmpRpcClient::answer` returns `StaleAnswerError` when the request is absent from `pending`, distinguishing already-answered/cancelled, closed and unknown cases in the message. `on_exit` and `input_failed` clear `pending` and settle all waiters with an error. `EventBus::emit` scrubs exact secret strings recursively before invoking callbacks snapshotted after dropping the callback lock.

## Connections

- `core.rs` depends on `attest::mock_attestation`, `auth::AuthBroker`, `config`, `gsd::{ensure_gsd, tail}`, `omp_rpc`, `paths::{allowed_dir, copy_seed, PathRefused}`, `providers::{tiers::start_tier, types}`, `repo`, `util::{exec_capture, redact_secrets, rid}` and `vm::{boot_vm, vm_round_trip, Vm, SANDBOX_MOUNT}`; the contents of `providers`, `server`, `util` and `vm` are not shown here.
- `auth.rs` uses `config::omp_bin` and `util::{exec_capture, ExecOpts, SpawnCfg, StdioProc}` to run `omp auth-broker token` and `omp auth-broker serve`. `core.rs` spawns omp through a tier's `spawn_stdio` with `--mode rpc-ui`, and `gsd.rs` runs `npx -y @​opengsd/gsd-core@​<​version>` and `node -e` through a tier's `exec`.
- External programs invoked in the shown code include `git`, `tar`, `sh`, `base64`, `npx` and `node`. Crates used include `serde_json`, `sha2`, `regex` and `libc`.

## Review notes

- Check lock ordering around `Arc<​Mutex<​Core>>`, `EventBus` and per-stage `Arc<​Mutex<​StageRec>>`: `abort_stage`, `down_core`, `settle_with_tier` and `note_unsettled` are structured to wait or settle without holding the Core lock, while `drive_stage` takes it to publish `settled`, write the receipt and emit `stage_done`.
- Check secret handling whenever outputs change: `Core::set_secrets` stores tier environment values of length at least 8, `scrub` applies exact replacement then `redact_secrets`, receipts persist scrubbed text only, and `stage_receipt` omits answer payloads while recording `answered` and `answeredAt`.
- Check symlink and race handling in `paths.rs` and `gsd.rs`: `pin_dir` opens with `O_NOFOLLOW|O_DIRECTORY` and compares `/proc/self/fd` or inode/device, `read_seed_file` re-checks parents and opens with `O_NOFOLLOW`, `cp_sync` unplants symlink destinations, and `fill_cache_at`/`clear_stale_lock` publish and clear only while the lock token still matches.
- Check waiter lifecycle in `omp_rpc.rs`: `command` and `prompt` register waiter slots before `send`, settle them on send failure, remove them on timeout, and cap `transcript` at 500 entries by dropping the oldest.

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
- `omp-sandbox/crates/omp-sandbox-core/src/repo.rs`
