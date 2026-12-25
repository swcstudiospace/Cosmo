<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-anda","sourcesHash":"d5b410359d5ae03337e5ca6f6fc6fd66d2023c93c4c42831e1be67e8ae8c9711","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["omp-sandbox/crates/omp-sandbox-anda/src/attestation.rs","omp-sandbox/crates/omp-sandbox-anda/src/client.rs","omp-sandbox/crates/omp-sandbox-anda/src/core_child.rs","omp-sandbox/crates/omp-sandbox-anda/src/keys.rs","omp-sandbox/crates/omp-sandbox-anda/src/main.rs","omp-sandbox/crates/omp-sandbox-anda/src/serve.rs","omp-sandbox/crates/omp-sandbox-anda/src/tools.rs"]} -->
# omp-sandbox/crates/omp-sandbox-anda

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This crate provides a locally authenticated bridge between a stdio wrapper client, an Anda engine server, and a separate sandbox core process.

## Interface

- `omp-sandbox/crates/omp-sandbox-anda/src/main.rs` dispatches `--list-tools`, `keygen`, `serve`, and `client`; `client` is the default when no command is given, and unknown commands return an error.
- `omp-sandbox/crates/omp-sandbox-anda/src/attestation.rs` exports `mode()`, which returns `"mock"`, and `stamp(Value)`, which inserts `attestation: "mock"` when the value is a JSON object. `stamp` is called by the client output path and by `main.rs` for `--list-tools` and fatal errors.
- `omp-sandbox/crates/omp-sandbox-anda/src/client.rs` exports `Conn`, `body_for`, `fresh_nonce`, `post`, `call`, `auth_probe`, and `run`. `run` is called by `main.rs`; `call`, `post`, and `auth_probe` are also used by the integration test in `omp-sandbox/crates/omp-sandbox-anda/src/serve.rs`.
- `omp-sandbox/crates/omp-sandbox-anda/src/serve.rs` exports `build_engine`, `run`, and `PARENT_ENV`; `run` is called by `main.rs`, and `PARENT_ENV` is set by the spawning client in `client.rs`.
- `omp-sandbox/crates/omp-sandbox-anda/src/tools.rs` exports `TOOLS`, `is_tool`, `now_ms`, `MAX_SKEW_MS`, `ReplayGuard`, and `SandboxTool`. `TOOLS` contains `up`, `run_gsd_stage`, `answer_question`, `sandbox_status`, `abort`, `run_check`, `export_commits`, `down`, and `poll_events`; `serve.rs` registers each entry as a `SandboxTool`.
- `omp-sandbox/crates/omp-sandbox-anda/src/core_child.rs` exports `Core::spawn`, `Core::call`, and `Core::poll`; they are used by `serve.rs` and by `SandboxTool::call`.
- `omp-sandbox/crates/omp-sandbox-anda/src/keys.rs` exports `state_dir`, `load_or_create_secret`, `load_or_create_secret_in`, `web3_from_secret`, `publish_atomic`, `client`, `client_principal`, `engine`, and `ephemeral`.

## Contracts

- In `client.rs`, `body_for` serializes an `RPCRequest` with method `tool_call`; meta carries the optional engine principal, `user: None`, and `nonce`/`ts_ms` only when supplied. `post` signs the SHA3-256 digest of `sign_body` or the request body when a signer is supplied, returns `(0, Err(...))` for signing or transport failures, returns the HTTP status with a truncated body for non-200 responses, and otherwise decodes `RPCResponse` then `ToolOutput<​Value>`.
- In `tools.rs`, `ReplayGuard::check` requires a nonce of length 16–128 and a timestamp, rejects timestamps more than `MAX_SKEW_MS` (120,000 ms) from `now` in either direction, prunes stored nonces older than twice that window, and rejects a nonce already stored. `SandboxTool::call` runs this check before dispatching, handles `poll_events` locally with `wait_ms` defaulting to 5,000 and capped at 30,000, and otherwise forwards the tool name and arguments to `Core::call`, converting null arguments to `{}`.
- In `client.rs`, stdin requests for `poll_events` or names failing `is_tool` produce `unknown_tool`, while `anda_auth_probe` is handled locally; other tools are forwarded through `call`. The event pump separately calls `poll_events` with `wait_ms: 5000`, returns after `core_exit`, and emits `anda_unreachable` after 20 consecutive transport failures with status 0.
- In `core_child.rs`, `Core::call` returns a `core_exit` error object immediately if the core has exited, matches responses to callers by generated ids `a<​seq>`, removes the pending entry on stdin write failure, and resolves pending requests with a `core_exit` error when core stdout ends. Lines without a matching pending id are queued as events; unparseable lines become `core_noise` events.
- In `keys.rs`, secret files must be exactly 32 bytes and have no group/world permission bits (`mode & 0o077 == 0`), or loading returns an error. New secrets are written to a per-process temporary file with mode `0600`, synced, and published by hard link; `AlreadyExists` from the link is not an error. `publish_atomic` writes a temporary file with mode `0644`, syncs, and renames it over the destination.
- In `serve.rs`, `build_engine` registers one shared `ReplayGuard` across all tools, sets engine visibility to `Visibility::Private` with an empty managers set, and builds the engine under the name `omp_sandbox`. `run` binds the requested address and then returns an error if the bound address is not loopback.

## Connections

- `client.rs` depends on `anda_core`, `anda_web3_client`, `candid`, `ic_cose_types`, `reqwest`, and `tokio`; it POSTs JSON to `{url}/default` and, when not spawning, GETs `{url}/.well-known/information` to discover the engine id.
- `serve.rs` depends on `anda_engine`, `anda_engine_server`, `axum`, and `tokio`; it serves the built engine on a loopback TCP listener.
- `core_child.rs` launches an external `omp-sandbox-core` executable, located via `OMP_SANDBOX_CORE_BIN`, a sibling of the current executable, `target/release` or `target/debug` under the supplied root, or the bare program name, and speaks newline-delimited JSON over its stdio.
- `keys.rs` reads and writes identity files under `OMP_SANDBOX_ANDA_STATE` or `$HOME/.local/state/omp-sandbox-anda`, setting the directory mode to `0700` when ensuring it.

## Review notes

- Check that any new tool is added consistently to `TOOLS` in `tools.rs`, `is_tool` coverage, and the stdin handling in `client.rs`, noting that `poll_events` and `anda_auth_probe` receive special treatment.
- Check changes to `ReplayGuard::check` for the ordering of nonce, timestamp, skew, pruning, and insertion, and for effects shared across tools because `serve.rs` shares one guard.
- Check `Core::call` and `Core::poll` changes against pending-map cleanup, event queue draining, and exit notification, including the absence of a timeout in `Core::call`.
- Check `keys.rs` changes for file modes, the 32-byte length check, temporary-file cleanup, and hard-link/rename publication behaviour; the crate includes unit tests for creation mode, permission refusal, wrong length, concurrent creation, and repeated atomic publication.
- Check process-lifecycle changes in `client.rs` and `serve.rs` together: spawned-server readiness parsing, `PARENT_ENV` parent-death polling, signal handling, in-flight drain waiting, and timed waits for the pump, server, and core child.
- Check output-shape changes in `attestation.rs`, `tools.rs`, and `client.rs` together, since `attestation`, `access`, `tee`, `id`, `ok`, `error`, and `code` fields are inserted at more than one layer.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-anda/src/attestation.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/client.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/core_child.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/keys.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/main.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/serve.rs`
- `omp-sandbox/crates/omp-sandbox-anda/src/tools.rs`
