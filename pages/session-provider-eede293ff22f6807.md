<!-- openwiki:v1 {"module":"session-provider","sourcesHash":"3865f497691eb35d7cef53e019bbda73b283dfb4ebdf41e761968625b7025613","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["session-provider/deploy/install-and-start.sh","session-provider/tools/bridge_client.py","session-provider/tools/generate_seat.py","session-provider/tools/host.py","session-provider/tools/host_exec.py","session-provider/tools/seat.py"]} -->
# session-provider

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module installs and operates the Muse side of the KanbanOS peer bridge, generating and running seat sessions against its dispatch queue.

## Interface

- `session-provider/deploy/install-and-start.sh` runs with no argument to install or restore the bridge, `--check` to run diagnostics without restarting, `--canary PORT` to test on an alternate port before promotion, and `--rollback` to restore the newest backup.
- `session-provider/tools/bridge_client.py` exports `token_for`, `claim_token_path`, `save_claim_token`, `delete_claim_token`, `load_claim_token`, `provider_run_dirs`, `host_exec_secret_path`, `host_exec_secret`, and `call`. `generate_seat.py`, `host.py`, `host_exec.py`, and `seat.py` import from it.
- `session-provider/tools/generate_seat.py` accepts `--dispatch <​dispatch_id>` or `--next`, writes `run/seats/<​dispatch_id>.seat.md`, and prints a JSON object containing the dispatch ID, seat ID, path, byte count, and SHA-256 values.
- `session-provider/tools/host.py` provides `dispatch`, `status`, `events`, `steer`, `answer`, `cancel`, `conflict`, `sync`, and `provider` commands over the bridge HTTP API.
- `session-provider/tools/seat.py` provides `claim-next`, `claim`, `intent`, `event`, `heartbeat`, `events`, `hitl`, `wait-answer`, `steer`, and `complete`.
- `session-provider/tools/host_exec.py` accepts only `run --dispatch <​id> --seat <​seat_id> -- <​argv...>`, writes the wrapped command’s stdout and stderr to its own streams, and returns the command’s exit code or a refusal code.

## Contracts

- `session-provider/deploy/install-and-start.sh` sets `umask 077`, creates missing token files under `run/`, forces mode `600` on them, regenerates `run/bridge.env` through a temporary file at mode `600`, and carries forward only recorded `KBRIDGE_...` keys other than the freshly detected `KBRIDGE_TAILNET_IP`.
- A `KBRIDGE_HOST_EXEC_SECRET_FILE` value other than `$BASE/run/host-exec-token` makes the installer exit before token generation. The script also exits `1` when systemd is unusable or when the final health check fails.
- Health promotion and rollback in `session-provider/deploy/install-and-start.sh` require the response from `[link removed]` to contain `"health": "READY"`; failed canary promotion invokes rollback.
- `session-provider/tools/generate_seat.py` returns exit `4` when the dispatch is missing, is not `QUEUED`, lacks a `dispatch.intent` event, requests `kanbanos-session` fulfilment, has a stale external assembly, or fails the vendored SHA-256 check. It escapes every `<​` in the JSON dispatch block as `\u003c`.
- `session-provider/tools/bridge_client.py` writes claim tokens through a PID-specific temporary file opened at mode `600`, then replaces the destination and attempts `chmod 0600`. `load_claim_token` returns an empty string on `OSError`.
- `session-provider/tools/seat.py` strips `claim_token` from printed claim responses after saving it, refuses a manually posted `tool_call` event with exit `2`, returns `3` for an empty queue, missing intent, or `wait-answer` timeout, and returns `1` for HTTP statuses of `400` or above.
- `session-provider/tools/host_exec.py` returns `70` before execution when the tool is outside its allowlist, an argument matches its denylist or points into a run directory, the binary cannot be resolved on its fixed path, a run-directory file has multiple hard links, `bwrap` is missing, the working directory would expose a home directory, the HMAC secret is empty, or the signed `started` event does not return a 2xx status. It returns `124` after a child timeout and `70` if the signed `finished` event fails.

## Connections

- All tools in `session-provider/tools/bridge_client.py` call the bridge at `KBRIDGE_URL`, defaulting to `[link removed]`, and read role tokens and claim tokens below the bridge `run/` directory.
- `session-provider/deploy/install-and-start.sh` depends on `systemctl`, `curl`, `python3`, `/opt/hatch/bin/tailscale`, `bwrap`, the NATS monitor at port `18222`, and the Databend tunnel leg at port `18000`.
- `session-provider/tools/generate_seat.py` reads the vendored `contracts/assembled-logic/COSMO.xml` by default, or an external assembled prompt and assembly script when `KSEAT_OMEGA_ROOT` is set, and obtains dispatch state through `bridge_client.call`.
- `session-provider/tools/host_exec.py` depends on `bwrap` at its fixed lookup path, HMAC-SHA256 from the Python standard library, and the host-exec token discovered through `provider_run_dirs`.

## Review notes

- Check any change to token discovery in `session-provider/tools/bridge_client.py` against every caller, because `provider_run_dirs` combines the install location, the passwd home, and values parsed from `bridge.env`.
- Check changes to `session-provider/tools/host_exec.py` for allowlist, argument-filter, sandbox-mount, and event-ordering regressions; the `started` event must remain a precondition for execution.
- Check changes to `session-provider/deploy/install-and-start.sh` for backup selection, canary cleanup, environment carry-forward, and token-mode behaviour on re-runs.
- Check changes to `session-provider/tools/generate_seat.py` for the pinned vendored hash, `QUEUED`-only generation, and dispatch-block escaping.

<!-- openwiki:generated -->

## Files

- `session-provider/deploy/install-and-start.sh`
- `session-provider/tools/bridge_client.py`
- `session-provider/tools/generate_seat.py`
- `session-provider/tools/host.py`
- `session-provider/tools/host_exec.py`
- `session-provider/tools/seat.py`
