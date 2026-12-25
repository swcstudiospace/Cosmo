<!-- openwiki:v1 {"module":"session-provider/src","sourcesHash":"b86d036c7cf5e4a25309391a968f6e4c3e4419382545bc9f486e081052a98044","sourceSha":"7f7c3f795917e844dbc76f3e1d84ba8786350cab","sources":["session-provider/src/muse_session_provider/__init__.py","session-provider/src/muse_session_provider/auth.py","session-provider/src/muse_session_provider/config.py","session-provider/src/muse_session_provider/events.py","session-provider/src/muse_session_provider/flow.py","session-provider/src/muse_session_provider/health.py","session-provider/src/muse_session_provider/hitl.py","session-provider/src/muse_session_provider/ledger.py","session-provider/src/muse_session_provider/provider.py","session-provider/src/muse_session_provider/receipts.py","session-provider/src/muse_session_provider/runtime.py","session-provider/src/muse_session_provider/seat_contract.py","session-provider/src/muse_session_provider/server.py","session-provider/src/muse_session_provider/store.py","session-provider/src/muse_session_provider/xml_hooks.py"]} -->
# session-provider/src

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This package implements the Muse session-provider: asynchronous dispatch, claiming, steering, HITL, completion, and event streaming for Muse sessions.

## Interface

- `session-provider/src/muse_session_provider/__init__.py` exports `ProviderService`, `PROVIDER_ID`, `__version__` (from `BRIDGE_VERSION`), submodules, and `bind_host(plane, nats, link, flow_tracker, replay_events, check_write_ceiling)`. `bind_host` wraps plain clients in `ledger.PlaneLedgerAdapter`/`flow.NatsFlowAdapter` unless already adapted, assigns module globals `PLANE` on `provider`, `events`, `store`, `receipts`, `hitl`, `health` and `NATS` on `provider`, `events`, `health`, assigns `LINK`/`FLOW`/`replay_events`/`check_write_ceiling` on `provider`, returns the two adapters, and sets `hitl.transition = provider.transition`.
- `session-provider/src/muse_session_provider/provider.py`: `ProviderService(responder, ledger, flow, link, flow_tracker, replay_events_fn, check_write_ceiling_fn)` optionally rebinds the same module globals. `handle_post(path, principal, body)` dispatches `/dispatch`, `/dispatch/<​id>/{claim,events,steer,hitl,complete,cancel,release,replay}`, `/dispatch/<​id>/hitl/<​hid>/answer`, `/dispatch/claim-next`, `/flow/{pause,resume}`, and `/sync/conflict`, returning `(status, obj)` or raising `runtime.Refusal`. Module functions include `transition`, `session_context`, `dispatch_stats`, `in_flight_count`, and `hourly_count`; `_get_dispatch`, `_get_events`, `_provider`, and `_scopes` write through a responder's `_send_json`/`_send_xml`.
- `session-provider/src/muse_session_provider/events.py`: `emit_event`, `emit_events`, `flush_outbox`, and `dead_letter`. `session-provider/src/muse_session_provider/store.py`: `CACHE`, `STORE_LOCK`, `persist_dispatch`, `load_cache`, `sync_payload`, `delete_rows`, and `kill_switch_engaged`. `session-provider/src/muse_session_provider/receipts.py`: `write_receipt`, `write_refusal`, `write_audit`. `session-provider/src/muse_session_provider/health.py`: `PLANE_STATE` and `plane_check`. `session-provider/src/muse_session_provider/hitl.py`: `render_hitl_template`, `sweep_hitl_expiry`, `sweep_hitl_reminders`, and `hitl_summary`. `session-provider/src/muse_session_provider/auth.py`: `load_tokens`, `load_host_exec_secret`, and `principal_for(handler)`. `session-provider/src/muse_session_provider/xml_hooks.py`: `structure_prompt`, `xml_event_envelope`, `validate_prompt_xml`, `validate_event_xml`, `canonical_prompt_hash`, `scan_quarantine`, and `PromptStructureError`. `session-provider/src/muse_session_provider/seat_contract.py`: `seat_contract_check` and `require_seat_contract`. `session-provider/src/muse_session_provider/server.py`: `main()` execs `KBRIDGE_LAUNCHER` if that path exists, otherwise prints to stderr and returns 78.

## Contracts

- `runtime.Refusal(code, detail, http=403)` is the raised failure type; route validation uses codes such as `GATE_REFUSAL`, `UPSTREAM_ERROR`, `VERSION_MISMATCH`, `PAYLOAD_TOO_LARGE`, `CAPABILITY_MISMATCH`, and `WRITE_CEILING`.
- Most dispatch mutations run under `store.STORE_LOCK`. `store.persist_dispatch` inserts the new row, then calls `emit`; on exception it deletes that version, re-raises, and only updates `CACHE` after both succeed. `events.emit_events` allocates `seq` as `max(seq)+1` under the same lock and inserts all records in one `INSERT` before publishing.
- Creation enforces principal, `contract_version` major `1.`, `tool == "session.dispatch"`, prompt size `config.MAX_PROMPT_BYTES`, roster tier, `wonder` reason, kill-switch file, link lag, `MAX_IN_FLIGHT`, `MAX_PER_HOUR`, and idempotency-key duplicate suppression. Claims require seat principal, `require_seat_contract()`, `QUEUED` status, readable `dispatch.intent` gates, non-`kanbanos-session` fulfilment, and server-attested capabilities intersected with claimed capabilities. Claiming mints a token whose SHA-256 hash is stored; claimant writes compare `hmac.compare_digest` on the supplied token's hash. `tool_call` events additionally require the `host_exec` shape and an HMAC using `auth.load_host_exec_secret`, which returns `""` if the secret file is group/other-accessible or unreadable.
- `auth.principal_for` accepts only a non-empty `Bearer` credential, reloads `TOKENS` via `load_tokens()` on each such request, and returns `None` otherwise; empty token files add no principal.
- `xml_hooks.structure_prompt` raises `PromptStructureError` for empty or XML-unrepresentable text, parse-back mismatch where `<​raw>` differs from input, and schema failure when `config.XML_VALIDATE` is enabled; callers convert these to `Refusal` with HTTP 400. `events.emit_events` stamps `xml_event_envelope` before persisting and lets envelope failures propagate.
- Publish failures do not fail `emit_events` after the ledger insert: messages enter the on-disk outbox in `events._outbox_put` (dropping payloads over `MAX_PUBLISH_BYTES` with a `publish_dropped` log event), `flush_outbox` publishes oldest-first and stops at the first failure, and `_evict_overflow` drops oldest entries from the largest-backlog dispatch beyond `MAX_PENDING`.

## Connections

- `session-provider/src/muse_session_provider/config.py` derives paths, port, limits, roster, state names, DB settings, and timeouts from `KBRIDGE_*` environment variables with fixed defaults; `BASE`, `RUN`, and `LOGS` anchor token files, receipts, the kill-switch file, outbox files, seat-claim tokens, and logs.
- Ledger access goes through `ledger.Ledger` (`query`/`rows`/`ensure`) and flow access through `flow.FlowPublisher` (`js_publish`/`request`/`stream_state`); the concrete Databend and NATS clients remain outside this package and arrive via `bind_host` or the `ProviderService` constructor.
- `xml_hooks` loads XSDs from package `schemas/` or the component `schemas/` directory and imports `lxml` lazily for schema validation, safe parsing, and C14N hashing. `seat_contract` resolves contract files from `MSEAT_CONTRACT_HOME`, this component checkout, package data, or `config.BASE`, in that order.

## Review notes

- Check both binding paths when adding module-global dependencies: `bind_host` in `__init__.py` and the constructor rebinding in `provider.ProviderService` list target modules separately.
- Check every new write route for principal gating, `_enforce_write_ceiling` coverage in `handle_post`, `STORE_LOCK` scope, claim-token checks via `_require_claimant`, and matching entries in the hard-coded route lists in `_scopes`.
- Check SQL construction: queries interpolate values with `ledger.sql_escape`, so new fields need the same treatment or a different query mechanism.
- Check ordering between ledger writes, `persist_dispatch`, `emit_event`/`emit_events`, and any compensating deletes, especially in HITL raise/answer and completion paths.
- Check `flow.redact_payload` coverage for new payload fields before `emit_events`, since the ledger copy and flow copy diverge there.

<!-- openwiki:generated -->

## Files

- `session-provider/src/muse_session_provider/__init__.py`
- `session-provider/src/muse_session_provider/auth.py`
- `session-provider/src/muse_session_provider/config.py`
- `session-provider/src/muse_session_provider/events.py`
- `session-provider/src/muse_session_provider/flow.py`
- `session-provider/src/muse_session_provider/health.py`
- `session-provider/src/muse_session_provider/hitl.py`
- `session-provider/src/muse_session_provider/ledger.py`
- `session-provider/src/muse_session_provider/provider.py`
- `session-provider/src/muse_session_provider/receipts.py`
- `session-provider/src/muse_session_provider/runtime.py`
- `session-provider/src/muse_session_provider/seat_contract.py`
- `session-provider/src/muse_session_provider/server.py`
- `session-provider/src/muse_session_provider/store.py`
- `session-provider/src/muse_session_provider/xml_hooks.py`
