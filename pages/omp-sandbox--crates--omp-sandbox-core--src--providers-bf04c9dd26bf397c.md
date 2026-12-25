<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src/providers","sourcesHash":"bf7588b0039fdffc8028cd525b8abc52bdcce393eae370fed3e997381075e3d4","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src/providers

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module implements selectable sandbox execution tiers and the host-to-broker relay used by the OpenShell tiers.

## Interface

- `omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs` exports `SandboxTier`, `ExecOptsTier`, `SpawnOptsTier`, `TierOptions`, `TierErr`, `TierName`, and `TierUnavailable`. `SandboxTier` requires `name`, `id`, `workdir`, `sandbox_root`, `isolation`, `start`, `sandbox_agent`, `spawn_stdio`, `exec`, `owned`, and `dispose`; `workspace_host_path`, `workspace_host_dir`, `host_root`, `settled`, `upload`, `download`, and `has_upload` have defaults.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs` exports `MOUNT_TIERS`, `TIER_NAMES`, `validate_tiers`, `default_order`, and `start_tier`. In the shown code, `start_tier` constructs tiers through its private `make_tier`, calls `start`, and calls `dispose` after a failed start. External callers are not shown.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs` exports `BWRAP_ENV_FILE`, `env_file_text`, `toolchain_binds`, and `BwrapTier` with `new`, `argv`, `write_env_file`, and `pin_workspace`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs` exports `LocalTier` with `new` and `workdir_path`; `Default` delegates to `new`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs` exports `os_env`, `set_env`, `is_secret_key`, `GUEST_PATH`, `guest_base`, `openshell_availability`, `OpenShellTier`, and `parse_host_port`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs` exports, among others, `mount_driver_config`, `podman_policy_yaml`, `gateway_toml`, `ensure_endpoint_registration`, `gw_state`, `leases_dir`, `services_file`, `other_leases`, `ServiceRec`, `SharedServices`, `proc_start_ticks`, `same_service`, `read_services`, `lock_holder_alive`, `services_lock_dir`, `services_lock_holder`, `with_services_lock`, `record_service`, `stop_shared_services`, `kill_session_script`, `listed_sandboxes`, `gateway_sandbox_users`, `podman_rootless`, and `OpenShellPodmanTier`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs` exports `SANDBOX_RELAY_JS`, `RelayStats`, and `BrokerRelay` with `new`, `start`, and `stop`. Both OpenShell tiers construct `BrokerRelay` and call `start` when a broker target is parsed.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs` declares `broker_relay`, `bwrap`, `local`, `openshell`, `openshell_podman`, `tiers`, and `types` as public modules.

## Contracts

- `validate_tiers` returns `Err` for an empty order or any name outside `TIER_NAMES`. `default_order` uses comma-split `OMP_SANDBOX_TIERS` when set, otherwise `TIER_NAMES`. `start_tier` skips `openshell` and `agentos-local` when `workspace_host_path` is present, records each skip or start failure, and returns `Err` containing the recorded reasons if no tier starts.
- `BwrapTier::host` rejects paths containing `..` or not starting with `/sbx/`. `host_checked` additionally requires the deepest existing ancestor to canonicalize inside the tier base and rejects a final component that is a symlink. `LocalTier::inside` rejects paths containing `..` or not starting with `<​host_root>/`.
- `env_file_text` in `bwrap.rs` rejects environment names not matching `^[A-Za-z_][A-Za-z0-9_]*$` and emits single-quoted `export` lines with embedded single quotes escaped. `BwrapTier::write_env_file` opens the target with mode `0o600` and then sets mode `0o600` again.
- In `openshell.rs` and `openshell_podman.rs`, `raw` omits `--env` entries whose keys match `(?i)TOKEN|KEY|SECRET|PASSWORD`; `exec_args` applies the same filter to per-call environment before building the command. `parse_host_port` accepts only `http:​//` or `https:​//` prefixes and requires a parseable `:port`.
- `BrokerRelay::start` returns `Err` if the process has no stdout receiver, if stdout closes before `READY`, if the process exits before the deadline, or if the deadline passes; error strings include the last 300 characters of captured stderr. `stop` shuts down all tracked sockets, clears the map, ends stdin, and calls `kill(false)`.
- `podman_policy_yaml` panics if `sandbox/policy-podman.yaml` cannot be read and asserts that it is non-empty. `with_services_lock` returns `Err` on lock-directory creation failure, hard-link failure other than `AlreadyExists`, or timeout naming the recorded holder pid. `stop_shared_services` only stops recorded services for which `same_service` still matches pid and start ticks.

## Connections

- All tiers depend on `crate::util` for `StdioProc`, `exec_capture`, `ExecOpts`, `SpawnCfg`, `launched_wait`, `wait_http`, `pid_alive`, and related helpers.
- `bwrap.rs`, `local.rs`, `openshell.rs`, and `openshell_podman.rs` depend on `crate::config` for paths, binaries, ports, and state locations; `bwrap.rs` and `openshell_podman.rs` also use `crate::paths` pinning functions. `bwrap.rs`, `local.rs`, and `openshell.rs` use `crate::auth::free_port`.
- `broker_relay.rs` uses `crate::vm::{base64_decode, base64_encode}`. Several files use `serde_json`, `regex`, and `libc` directly.

## Review notes

- Check any change to `is_secret_key`, `exec_args`, `raw`, `BwrapTier::argv`, or `LocalTier::full_env` against every path that builds `--env`, `--setenv`, process environment, or env-file contents; the filtering differs per tier in the shown code.
- Check changes to `pin_workspace`, `pin_dir` use, `verify_mount`, and `workspace_host_dir` together, since `BwrapTier::fds` panics when a workspace is configured but not pinned.
- Check `dispose` and `owned` together: both filter or report liveness through `pid_alive`, process-group ownership, sandbox listing, or container listing, and `dispose` returns leftover descriptions rather than an error.
- Check `settled` implementations for repeated calls on the same process: `openshell_podman.rs` reads the stored result without consuming it, while `local.rs` waits on a condition variable set by its watcher thread.
- Check relay changes for the split between the stored `TcpStream` mutex and the cloned reader handle in `broker_relay.rs`, and for `bytes_in`, `bytes_out`, and `connections` updates under `stats`.
- Check shared-service changes in `openshell_podman.rs` for the generation lock in `with_services_lock`, the pid-plus-start-ticks comparison in `same_service`, and lease checks in `other_leases` before any service is stopped.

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
