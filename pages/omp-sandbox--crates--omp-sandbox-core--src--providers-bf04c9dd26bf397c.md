<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src/providers","sourcesHash":"14d181e29311630d5d31ae2639ebc473bcd3cf13f43eff1dc925817fa87ac72c","sourceSha":"934bb5da22865a7afa2fb105b98f73e707d766d5","sources":["omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src/providers

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides interchangeable sandbox execution tiers that run commands and long-lived processes in isolated or labelled non-isolated environments.

## Interface

`omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs` exposes `broker_relay`, `bwrap`, `local`, `openshell`, `openshell_podman`, `tiers`, and `types`. `omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs` defines `SandboxTier`, implemented by `BwrapTier`, `LocalTier`, `OpenShellTier`, and `OpenShellPodmanTier`, plus `ExecOptsTier`, `SpawnOptsTier`, `TierOptions`, `TierErr`, and `TierUnavailable`; required trait methods include `name`, `id`, `workdir`, `sandbox_root`, `isolation`, `start` (`&​mut self`), `sandbox_agent`, `spawn_stdio`, `exec`, `owned`, and `dispose` (all other methods `&​self`), with default `settled` returning `Ok(())`, `upload`/`download` returning `None`, and `has_upload` returning `false`. `omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs` exports `TIER_NAMES`, `MOUNT_TIERS`, `validate_tiers`, `default_order`, and `start_tier`, which constructs tiers via its private `make_tier`, calls `start`, and calls `dispose` on failures. `omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs` exports `SANDBOX_RELAY_JS`, `RelayStats`, and `BrokerRelay::{new,start,stop}`; both OpenShell tiers spawn the JS via `node -e` over their exec channel and call `BrokerRelay::new`, `start(60_000)`, and `stop`. Tier-specific helpers include `env_file_text` and `toolchain_binds` in `omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs`, `os_env`, `guest_base`, `openshell_availability`, and `parse_host_port` in `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs`, and `mount_driver_config`, `podman_policy_yaml`, `gateway_toml`, `with_services_lock`, `record_service`, `stop_shared_services`, `kill_session_script`, and `podman_rootless` in `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs`.

## Contracts

`validate_tiers` rejects an empty order or any name outside `TIER_NAMES`. `start_tier` skips non-`MOUNT_TIERS` tiers when `workspace_host_path` is set, records each `TierUnavailable` detail or error string plus `dispose` leftovers, and returns an error containing the JSON-encoded skip list if no tier starts; `default_order` uses comma-split `OMP_SANDBOX_TIERS` if present, otherwise all names except `agentos-local`. In `openshell.rs` and `openshell_podman.rs`, `raw`/`exec_args` filter keys matching `TOKEN|KEY|SECRET|PASSWORD` (case-insensitive) out of `--env` arguments; full env is staged by piping `export K='v'` lines (single quotes escaped as `'\''`) to `cat > ENV_FILE` under `umask 077`. `bwrap.rs` `env_file_text` rejects names not matching `^[A-Za-z_][A-Za-z0-9_]*$`, and `write_env_file` opens the env file with mode `0o600` and then sets `0o600` again. `BrokerRelay::start` errors if the process has no stdout, if stdout closes before `READY`, if the process exits, or on timeout, appending the last 300 characters of captured stderr (buffer capped at 2000); the host caps concurrent relay connections at `MAX_CONNECTIONS` (64), checking map length before connecting, and sends `C <​id>` to the sandbox side when the broker connection fails. `bwrap.rs` `open_beneath` rejects paths containing `..` or not starting with `/sbx/`, opens with `openat2` using `RESOLVE_BENEATH|RESOLVE_NO_MAGICLINKS`, `O_NOFOLLOW`, `O_CLOEXEC`, `O_NONBLOCK`, and rejects non-regular files; `local.rs` `inside` rejects `..` and paths outside `<​host_root>/`. `podman_policy_yaml` errors on unreadable or empty policy files rather than substituting an empty string. `same_service` and `lock_holder_alive` treat a recorded pid as live only when `/proc` start ticks match, falling back to pid liveness or a 2000 ms freshness window when fields are absent.

## Connections

All tiers depend on `crate::util` (`StdioProc`, `exec_capture`, `ExecOpts`, `SpawnCfg`, `OwnedPid`, `wait_http`, `launched_wait`, `rid`), `crate::config` for binary paths, state directories, ports and TLS locations, `crate::auth::free_port`, and `serde_json`. `bwrap.rs` and `openshell_podman.rs` also use `crate::paths::{pin_dir,pinned_path,pin_still_named}`; `broker_relay.rs` uses `crate::vm::{base64_encode,base64_decode}`; several files use `crate::gsd::tail`, `regex`, and `libc` directly. Externally they invoke `/usr/bin/bwrap`, the configured `openshell` CLI and gateway binary, rootless `podman`, `node`, and `sandbox-agent`, communicating with the agent over `[link removed]`.

## Review notes

Check that the duplicated `is_secret_key` regexes and env-file quoting in `openshell.rs` and `openshell_podman.rs` stay consistent, and that new secret-bearing keys are filtered on every argv path. Check `bwrap.rs` `fds()` panics when a workspace is set but unpinned, and that `pin_workspace`/`dispose` ordering keeps that unreachable. Check `BrokerRelay` connection accounting: the length check and later map insertion are not atomic, and `D` writes hold the per-stream mutex during `write_all`. Check `settled` implementations remain safe to call twice — `openshell_podman.rs` peeks rather than takes its slot, `local.rs` blocks on its condvar — and that `dispose` in each tier reports every surviving pid, sandbox, container, volume, or directory in its returned leftovers. Check shared-service teardown in `openshell_podman.rs`: leases, `other_sandboxes`, and `stop_shared_services` must agree before gateway or Podman service pids are signalled.

<!-- openwiki:generated -->

## Files

- `omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs`
- `omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs`
