<!-- openwiki:v1 {"module":"session-provider","sourcesHash":"8ccdc476511509423eff65abfdc932bcaec537c30cfbb2ee412e415a9f659f61","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":["session-provider/deploy/install-and-start.sh","session-provider/tools/bridge_client.py","session-provider/tools/generate_seat.py","session-provider/tools/grokbot_return.py","session-provider/tools/host.py","session-provider/tools/host_exec.py","session-provider/tools/seat.py"]} -->
# session-provider

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module installs and operates the Muse session-provider bridge and the seat-side tools that claim, execute, and report dispatches.

## Interface

`session-provider/deploy/install-and-start.sh` with no argument performs install/restart, `--check` runs `doctor`, `--canary PORT` runs a health-gated canary then promotion or rollback, and `--rollback` restores the newest `muse_session_provider.bak-*` backup. `session-provider/tools/bridge_client.py` exports `token_for`, `claim_token_path`, `save_claim_token`, `delete_claim_token`, `load_claim_token`, `provider_run_dirs`, `host_exec_secret_path`, `host_exec_secret`, and `call`; `seat.py`, `host.py`, `generate_seat.py`, and `host_exec.py` import from it. `session-provider/tools/host.py` provides `dispatch`, `status`, `events`, `steer`, `answer`, `cancel`, `conflict`, `sync`, and `provider` commands over the bridge HTTP API. `session-provider/tools/seat.py` provides `claim-next`, `claim`, `intent`, `event`, `heartbeat`, `events`, `hitl`, `wait-answer`, `steer`, and `complete`. `session-provider/tools/host_exec.py` accepts only `run --dispatch <​id> --seat <​seat_id> -- <​argv...>`. `session-provider/tools/generate_seat.py` accepts `--dispatch <​dispatch_id>` or `--next` and writes `run/seats/<​dispatch_id>.seat.md` plus a JSON line with `dispatch_id`, `seat_id`, `path`, `sha256`, `bytes`, and `assembled_logic_sha256`. `session-provider/tools/grokbot_return.py` inserts the sibling `src` directory into `sys.path` and delegates to `grokbot_session_provider.cli.main`.

## Contracts

`install-and-start.sh` runs with `set -euo pipefail` and `umask 077`, creates token files only when missing or empty, and forces mode `600` on tokens and the regenerated `bridge.env`. `secret_override_ok` returns failure when `KBRIDGE_HOST_EXEC_SECRET_FILE` is set to any path other than `$BASE/run/host-exec-token`. `doctor` counts gaps for missing `bwrap`, uncompilable `src/muse_session_provider/provider.py`, missing schemas, missing `bridge.env` keys, missing or non-`600` token files, and unresponsive monitor endpoints, returning `1` when the count is positive. The canary path kills the canary process and returns `1` without restarting the live service when its health gate fails, and invokes `--rollback` when promotion fails its health gate. In `bridge_client.py`, `save_claim_token` writes via a per-process temporary file opened with mode `0o600`, then `os.replace`, then attempts `chmod 0o600`; `load_claim_token` returns `""` on `OSError`. In `generate_seat.py`, `main` returns JSON `{"ok": false, ...}` with exit code `4` when the dispatch is missing, not `QUEUED`, lacks a `dispatch.intent` event, requests `kanbanos-session`/`kanbanos` fulfilment, fails the Omega assembly check, or fails the vendored COSMO.xml SHA-256 comparison. In `seat.py`, posting class `tool_call` via `event` is refused locally with exit code `2`, and `wait-answer` polls events until a matching `hitl.answer` arrives or the timeout expires. In `host_exec.py`, commands outside `ALLOWLIST`, arguments matching `DENY_SUBSTRINGS` or exec-style flags, arguments resolving into masked run directories, missing `bwrap`, missing passwd entry, missing wrapper secret, a hard-linked file under a masked run directory, a home-exposing working directory, or a non-2xx `started` event all return `70` before execution; a timeout maps to exit code `124`, and a failed `finished` event also returns `70`.

## Connections

The tools depend on the bridge HTTP service at `KBRIDGE_URL` defaulting to `[link removed]`, token files under `run/`, and `run/bridge.env`. `install-and-start.sh` additionally depends on `curl`, `systemctl`, `python3`, `/opt/hatch/bin/tailscale ip`, the NATS monitor at `127.0.0.1:18222/healthz`, the Databend tunnel check at `127.0.0.1:18000/`, `schemas/prompt-1.0.xsd`, `schemas/event-1.0.xsd`, and the `harness-kanbanos-bridge.service` unit. `generate_seat.py` reads either the vendored `contracts/assembled-logic/COSMO.xml` or, when `KSEAT_OMEGA_ROOT` is set, the external assembled prompt and its `assemble-prompts.sh --check`. `host_exec.py` depends on `bwrap` resolved only from `/usr/bin:/bin`, fixed tool lookup via `/usr/local/bin:/usr/bin:/bin`, and HMAC-SHA256 signing with the secret returned by `host_exec_secret`.

## Review notes

Check changes to token file names, modes, and the run-directory resolution in `provider_run_dirs`, since `host_exec.py` masks exactly the directories that function returns plus `_run_dir()` and `BASE / "run"`. Check `ALLOWLIST`, `EXEC_FLAGS`, and `DENY_SUBSTRINGS` together, since refusal depends on both the tool name and every argument. Check the canonical string formats in `host_exec.py` against whatever verifies `host_exec_signature`, and the `started`-before-execution ordering. Check `generate_seat.py` for the `QUEUED`-only gate, the SHA-256 pin, and the `<​`-escaping of the dispatch JSON. Check `install-and-start.sh` for `bridge.env` carry-forward rules, dropped non-`KBRIDGE_` keys, and health-gate ports `18743`, `18222`, and `18000`.

<!-- openwiki:generated -->

## Files

- `session-provider/deploy/install-and-start.sh`
- `session-provider/tools/bridge_client.py`
- `session-provider/tools/generate_seat.py`
- `session-provider/tools/grokbot_return.py`
- `session-provider/tools/host.py`
- `session-provider/tools/host_exec.py`
- `session-provider/tools/seat.py`
