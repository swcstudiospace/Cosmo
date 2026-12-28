<!-- openwiki:v1 {"module":"omp-sandbox/crates/omp-sandbox-core/src/providers","sourcesHash":"e0d3f719e128e7912cdceb48594a00de7a79d369077a47a1819950e433b6b229","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs","omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs"]} -->
# omp-sandbox/crates/omp-sandbox-core/src/providers

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module implements the sandbox execution tiers that run omp and its agent server in isolated or labelled fallback environments.

## Interface

- `omp-sandbox/crates/omp-sandbox-core/src/providers/mod.rs` declares `broker_relay`, `bwrap`, `local`, `openshell`, `openshell_podman`, `tiers`, and `types`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/types.rs` defines `SandboxTier`, implemented by all tiers, with `name`, `id`, `workdir`, `sandbox_root`, `isolation`, `start`, `sandbox_agent`, `spawn_stdio`, `settled`, `exec`, `upload`, `download`, `owned`, and `dispose`; also `ExecOptsTier`, `SpawnOptsTier`, `TierOptions`, `TierErr`, and `TierUnavailable`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/tiers.rs` exports `TIER_NAMES`, `MOUNT_TIERS`, `validate_tiers`, `default_order`, and `start_tier`; `start_tier` constructs tiers via its internal `make_tier`, calls `start`, and on failure calls `dispose` and records the refusal.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/broker_relay.rs` exports `SANDBOX_RELAY_JS`, `RelayStats`, and `BrokerRelay` with `new`, `start`, and `stop`; both OpenShell tiers spawn it and call `start` and `stop`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/bwrap.rs` exports `BWRAP_ENV_FILE`, `env_file_text`, `toolchain_binds`, and `BwrapTier`; `omp-sandbox/crates/omp-sandbox-core/src/providers/local.rs` exports `LocalTier`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell.rs` exports `os_env`, `set_env`, `is_secret_key`, `GUEST_PATH`, `guest_base`, `openshell_availability`, `OpenShellTier`, and `parse_host_port`.
- `omp-sandbox/crates/omp-sandbox-core/src/providers/openshell_podman.rs` exports `OpenShellPodmanTier` plus helpers including `mount_driver_config`, `podman_policy_yaml`, `gateway_toml`, `ensure_endpoint_registration`, `gw_state`, `leases_dir`, `services_file`, `other_leases`, `same_service`, `read_services`, `lock_holder_alive`, `services_lock_dir`, `services_lock_holder`, `with_services_lock`, `record_service`, `stop_shared_services`, `kill_session_script`, `listed_sandboxes`, `gateway_sandbox_users`, and `podman_rootless`, and re-exports `proc_start_ticks`.

## Contracts

- `SandboxTier::start` takes `&​mut self`; the other trait methods shown take `&​self`. Default `settled`, `upload`, and `download` return `Ok(())` or `None`; default `has_upload` returns `false`.
- `validate_tiers` rejects an empty order and any name outside `TIER_NAMES`. `start_tier` skips non-mount tiers when `workspace_host_path` is set, returns the first tier whose `start` succeeds, and otherwise returns an error containing every recorded refusal.
- `BrokerRelay::start` returns `Err` if the process has no stdout receiver, exits early, closes stdout before `READY`, or misses the deadline; included stderr is truncated by `tail`. It caps tracked connections at `MAX_CONNECTIONS` (64), writes `C <​id>` when the host target cannot be connected, and updates `RelayStats` counters on open and data frames.
- `env_file_text` in `bwrap.rs` rejects names not matching `^[A-Za-z_][A-Za-z0-9_]*$` and single-quote-escapes values. `BwrapTier::write_env_file` opens the env file with mode `0o600` and resets permissions to `0o600` after writing.
- In both OpenShell tiers, `raw`/`exec_args` omit `--env` entries whose keys match the `TOKEN|KEY|SECRET|PASSWORD` regex and source `/sandbox/home/.omp-sandbox.env` inside the guest instead. `openshell_availability` requires the binary to exist, `OMP_SANDBOX_OPENSHELL_OK=1`, and `openshell status` output containing `Connected`.
- `BwrapTier::open_beneath` rejects paths containing `..` or not starting `/sbx/`, opens with `openat2` using `RESOLVE_BENEATH|RESOLVE_NO_MAGICLINKS`, `O_NOFOLLOW`, `O_NONBLOCK`, and `O_CLOEXEC`, and rejects non-regular files. `LocalTier::inside` rejects paths outside the tier root prefix or containing `..`.
- `podman_policy_yaml` returns `Err` on unreadable or empty `policy-podman.yaml` rather than producing output. `podman_rootless` returns `Err` unless podman exists, reports rootless `true`, cgroups `v2`, and a `5.*` version.
- `dispose` implementations return leftover descriptions (pids, sandbox names, containers, volumes, host roots, or process groups) instead of only signalling processes.

## Connections

- All tiers depend on `crate::util` (`StdioProc`, `exec_capture`, `OwnedPid`, `launched_wait`, `wait_http`, `rid`, `ExecResult`, `ExecOpts`, `SpawnCfg`, `kill_tree`, `owns_group`, `pid_alive`) and `crate::config` for binary paths, state directories, ports, and TLS locations.
- `bwrap.rs` and `openshell_podman.rs` depend on `crate::paths` (`pin_dir`, `pinned_path`, `pin_still_named`, `PinnedDir`) for workspace pinning; `bwrap.rs` shells out to `/usr/bin/bwrap` by default.
- `openshell.rs` and `openshell_podman.rs` drive the OpenShell CLI and gateway binaries, forward the in-sandbox agent port to a host loopback port, and use `BrokerRelay` over an `openshell sandbox exec` stdio channel to reach the host broker at `127.0.0.1:18990` inside the guest.
- `broker_relay.rs` depends on `crate::vm` `base64_encode`/`base64_decode` and embeds a Node.js relay script using `net` and `readline`.
- `openshell_podman.rs` also uses Podman via `pm` (`podman` CLI), Unix-socket HTTP ping of the Podman API, and filesystem state under `gw_state()` for leases, `services.json`, and generation-based lock files.

## Review notes

- Check secret routing on any argv change: what enters `--env`/`--setenv` and argv versus what is written only to the guest env file, and whether new keys match the secret regex in both OpenShell files.
- Check workspace pinning paths: `pin_dir` at start, `pin_still_named` before create, `verify_mount` dev:ino comparison, and the `PIN_FD`/`--bind-fd` wiring in `bwrap.rs`.
- Check `settled` semantics per tier: `local.rs` waits on a condvar set by a watcher that stops the process group; `openshell_podman.rs` peeks rather than consumes the slot and kills the remote `setsid` session; the trait default returns immediately.
- Check shared-service teardown in `openshell_podman.rs`: lease files, `other_leases`, `same_service` pid/start-ticks matching, and `with_services_lock` generation handling before stopping gateway or Podman service records.
- Check `dispose` completeness and its leftover reporting after partial `start` failure, since `start_tier` calls `dispose` on every refused tier.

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
