<!-- openwiki:v1 {"module":"session-provider","sourcesHash":"c7bfba07b400b6eba35d29b894dd9c96794a2f24385aa44062e6cc353e3e0bb3","sourceSha":"d07b16251246089e8074fd8cd4f1ab02886ee927","sources":["session-provider/deploy/install-and-start.sh","session-provider/tools/bridge_client.py","session-provider/tools/generate_seat.py","session-provider/tools/host.py","session-provider/tools/host_exec.py","session-provider/tools/seat.py"]} -->
# session-provider

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module provides the operator, seat, and host-side tooling plus deployment script for the KanbanOS peer bridge's Muse session provider.

## Interface

- `session-provider/deploy/install-and-start.sh` exposes no-argument install/restore, `--check` (`doctor`), `--canary PORT` (`canary`), and `--rollback` (`rollback`), with internal helpers `health_gate`, `secret_override_ok`, and `newest_backup`.
- `session-provider/tools/bridge_client.py` exports `token_for`, `claim_token_path`, `save_claim_token`, `delete_claim_token`, `load_claim_token`, `provider_run_dirs`, `host_exec_secret_path`, `host_exec_secret`, and `call`; it is imported by `session-provider/tools/generate_seat.py`, `session-provider/tools/host.py`, `session-provider/tools/seat.py`, and `session-provider/tools/host_exec.py`.
- `session-provider/tools/generate_seat.py` is invoked as `--dispatch <​dispatch_id>` or `--next`, and writes `run/seats/<​dispatch_id>.seat.md` while printing a JSON line with `dispatch_id`, `seat_id`, `path`, `sha256`, `bytes`, and `assembled_logic_sha256`.
- `session-provider/tools/host.py` dispatches CLI commands `dispatch`, `status`, `events`, `steer`, `answer`, `cancel`, `conflict`, `sync`, and `provider` to bridge HTTP calls via `call`.
- `session-provider/tools/seat.py` dispatches `claim-next`, `claim`, `intent`, `event`, `heartbeat`, `events`, `hitl`, `wait-answer`, `steer`, and `complete`.
- `session-provider/tools/host_exec.py` accepts only `run --dispatch <​id> --seat <​seat_id> -- <​argv...>`.

## Contracts

- `session-provider/deploy/install-and-start.sh` runs with `set -euo pipefail` and `umask 077`, generates missing token files with `secrets.token_urlsafe(32)`, and applies `chmod 600` to token files and the regenerated `bridge.env`.
- `doctor` in the same file increments a gap counter for missing `bwrap`, failed `py_compile` of `src/muse_session_provider/provider.py`, missing schemas, missing `bridge.env` keys, missing or non-`600` token files, and unresponsive monitor/tunnel endpoints, returning `1` when the counter is positive.
- `health_gate` polls `/health` and returns success only when the response contains `"health": "READY"`; the install path separately requires `"service": "kanbanos-bridge"` on port `18743`.
- `canary` copies `src/muse_session_provider` to a timestamped `muse_session_provider.bak-*` directory before starting an alternate-port server; `rollback` removes `src/muse_session_provider`, copies the newest backup into place, restarts `harness-kanbanos-bridge.service`, and returns `1` if the health gate fails.
- `session-provider/tools/generate_seat.py` returns exit code `4` with `{"ok": false, "reason": ...}` for a missing dispatch, a non-`QUEUED` dispatch, a missing `dispatch.intent` event, a `kanbanos-session`/`kanbanos` fulfilment, a stale external assembly, or a vendored-logic SHA-256 mismatch against `VENDORED_SHA256`; it replaces `<​` with `\u003c` in the serialized dispatch block.
- `session-provider/tools/bridge_client.py` writes claim tokens via a PID-suffixed temporary file opened with mode `0o600` followed by `os.replace`, returns `""` from `load_claim_token` on `OSError`, and ignores `OSError` in `delete_claim_token`.
- `session-provider/tools/host_exec.py` returns `70` before execution when the tool is outside `ALLOWLIST`, any argument matches `DENY_SUBSTRINGS` or execution-flag checks, the tool or `bwrap` is unresolvable, a file under a masked run directory has `st_nlink > 1`, the sandbox working directory would expose a home directory, the secret is empty, or the `started` event does not return a 2xx status; it returns `124` on subprocess timeout and returns `70` if the `finished` event fails after execution.
- `session-provider/tools/seat.py` strips `claim_token` from printed claim output after saving it, refuses `event` with class `tool_call` with exit code `2`, and returns exit code `3` for queue-empty and `wait-answer` timeout outcomes.

## Connections

- `session-provider/deploy/install-and-start.sh` depends on `curl`, `systemctl`, `python3`, `/opt/hatch/bin/tailscale`, `$BASE/run/bridge.env`, token files under `$BASE/run`, schemas under `$BASE/schemas`, and HTTP endpoints on ports `18222`, `18000`, and `18743`.
- `session-provider/tools/bridge_client.py` reads token files under `$BASE/run`, claim tokens under `seat-claims/`, and `bridge.env` via `_env_file`, and derives run directories from the install location and the passwd home directory.
- `session-provider/tools/host_exec.py` depends on `bwrap` resolved from `/usr/bin:/bin`, allowlisted tools resolved from `/usr/local/bin:/usr/bin:/bin`, and bridge event posting through `bridge_client.call`.

## Review notes

- Check any change to token handling in `session-provider/deploy/install-and-start.sh` and `session-provider/tools/bridge_client.py` for file modes, temporary-file creation, and whether token values reach printed output.
- Check changes to `ALLOWLIST`, `DENY_SUBSTRINGS`, `EXEC_FLAGS`, `SYSTEM_PATHS`, and `sandbox_argv` in `session-provider/tools/host_exec.py` together, since argument filtering, binary resolution, and mount masking are separate checks in the same file.
- Check changes to health-gate grep strings and ports in `session-provider/deploy/install-and-start.sh` against both the canary gate (`"health": "READY"`) and the install gate (`"service": "kanbanos-bridge"`).
- Check changes to `VENDORED_SHA256` and `ASSEMBLED` selection in `session-provider/tools/generate_seat.py` against the vendored and `KSEAT_OMEGA_ROOT` branches, which use different verification paths.
- Check changes to `bridge.env` carry-forward logic in `session-provider/deploy/install-and-start.sh` for the `KBRIDGE_[A-Z0-9_]+` key filter, the `KBRIDGE_TAILNET_IP` exclusion, and the dropped-key warning.

<!-- openwiki:generated -->

## Files

- `session-provider/deploy/install-and-start.sh`
- `session-provider/tools/bridge_client.py`
- `session-provider/tools/generate_seat.py`
- `session-provider/tools/host.py`
- `session-provider/tools/host_exec.py`
- `session-provider/tools/seat.py`
