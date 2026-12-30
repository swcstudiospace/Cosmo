<!-- openwiki:v1 {"module":"session-provider/src/grokbot_session_provider","sourcesHash":"7afb08d5c403ed2638297ee480fed960d5e3d1f1d6d0436ea33a65c7cb8b4604","sourceSha":"1b0e5c468fef95d0c5cc7edf0c0c96dc30ed26b3","sources":["session-provider/src/grokbot_session_provider/__init__.py","session-provider/src/grokbot_session_provider/cli.py","session-provider/src/grokbot_session_provider/config.py","session-provider/src/grokbot_session_provider/delivery.py","session-provider/src/grokbot_session_provider/server.py","session-provider/src/grokbot_session_provider/service.py","session-provider/src/grokbot_session_provider/signing.py","session-provider/src/grokbot_session_provider/store.py"]} -->
# session-provider/src/grokbot_session_provider

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module is a loopback HTTP provider that persists dispatch work orders, forwards them to a webhook, and accepts authenticated progress, completion, failure, and question updates for those dispatches.

## Interface

- `session-provider/src/grokbot_session_provider/__init__.py` exports `CONTRACT_VERSION`, `PROVIDER_ID`, `PROVIDER_NAME`, `VERSION`, `SIGNATURE_HEADER`, `WEBHOOK_SIGNATURE_HEADER`, `DELIVERY_ID_HEADER`, and `TIMESTAMP_HEADER`.
- `session-provider/src/grokbot_session_provider/server.py` provides `GrokBotHTTPServer`, `GrokBotRequestHandler`, `create_server()`, and `main()`. `GrokBotRequestHandler` authenticates every request, then routes `GET /health`, `GET /provider`, `GET /dispatch/<​id>`, `GET /dispatch/<​id>/events`, and `POST /dispatch` plus `/progress`, `/complete`, `/fail`, `/question`, `/hitl/<​hid>/answer`, and `/cancel` suffixes to `GrokBotProviderService`.
- `session-provider/src/grokbot_session_provider/service.py` provides `GrokBotProviderService`, whose `handle_*` methods return `(status, dict)` pairs. `server.py` calls them; `handle_create_dispatch` is bridge-only, `handle_return_*` are return-only, and `handle_answer_hitl` is bridge-only.
- `session-provider/src/grokbot_session_provider/cli.py` provides `main()` for `grokbot-return`, with `progress`, `complete`, `fail`, `question`, `status`, `get`, and `cancel` subcommands that issue HTTP requests to the corresponding `/dispatch/<​id>` endpoints.
- `session-provider/src/grokbot_session_provider/store.py` provides `DispatchStore`, `utc_now_iso()`, `IN_FLIGHT_STATES`, `TERMINAL_STATES`, and `UNDELIVERED_STAGES`, used by `service.py` and `delivery.py` for persistence, events, and HITL questions.
- `session-provider/src/grokbot_session_provider/delivery.py` provides `deliver_dispatch()`, `build_outbound_payload()`, `encode_outbound_body()`, `excerpt_prompt()`, and `default_http_post()`, called from `GrokBotProviderService._start_delivery`.
- `session-provider/src/grokbot_session_provider/signing.py` provides `sign_payload()`, `verify_signature()`, `sign_webhook_payload()`, and `verify_webhook_signature()`. `delivery.py` uses the two signing functions when building webhook headers.
- `session-provider/src/grokbot_session_provider/config.py` provides `Config.from_env()`, `Config.resolve_webhook()`, `Config.load_tokens()`, `read_secret_file()`, and `is_loopback_host()`, used by `server.py`, `service.py`, `delivery.py`, and `cli.py`.

## Contracts

- `Config.from_env()` and `GrokBotHTTPServer` reject non-loopback bind hosts; `cli.py` `_resolve_base_url()` rejects non-`http` or non-loopback base URLs.
- `read_secret_file()` returns `(None, error_code)` for missing, symlinked, non-regular, group/other-accessible, unreadable, or empty files, re-checks the opened descriptor, and returns only error codes such as `missing`, `symlink`, `insecure_permissions`, or `empty`.
- `Config.load_tokens()` returns an empty mapping when bridge and return tokens are identical; otherwise it maps each successfully read token to its principal. `GrokBotProviderService.authenticate()` returns `None` for missing or unmapped tokens, and `server.py` then returns `401 UNAUTHORIZED`.
- `Config.resolve_webhook()` accepts `https` URLs, and accepts `http` only when `allow_loopback_http` is set and the host is loopback; otherwise it returns `webhook_url_must_be_https`.
- `handle_create_dispatch` rejects wrong providers with `400 WRONG_PROVIDER`, non-dict arguments with `400 INVALID_ARGUMENTS`, empty prompts with `400 INVALID_PROMPT`, and prompts over `max_prompt_bytes` with `400 PROMPT_TOO_LARGE`. It checks idempotency before capacity, returns `200 duplicate: True` for an existing key, returns `422 WEBHOOK_UNCONFIGURED` when webhook resolution fails, and returns `429 CAPACITY_BOUND` when in-flight or hourly limits are reached.
- `store.py` defines terminal states as `completed`, `failed`, and `cancelled`. Return-path handlers and cancel return `409 ALREADY_TERMINAL` for those states; `update_dispatch(only_if_non_terminal=True)` returns the current row unchanged when terminal.
- `server.py` rejects bodies over `262_144` bytes with `413 BODY_TOO_LARGE`, malformed JSON with `400 INVALID_JSON`, and non-object JSON with `400 INVALID_BODY`.
- `delivery.py` returns the current dispatch unchanged when it is terminal or already has `webhook_delivered_at`. It treats HTTP `429` and `>=500` as transient, fails non-transient statuses as `WEBHOOK_REJECTED`, retries with exponential backoff capped by `retry_max_delay_s`, and after exhaustion marks the dispatch `WEBHOOK_DELIVERY_FAILED` with `transient=True`.
- `excerpt_prompt()` truncates on UTF-8 byte boundaries and reports `truncated` and original byte length. `sign_payload()` and `sign_webhook_payload()` raise `ValueError` for empty secrets; the latter also raises for non-digit timestamps. Both verify functions return `False` for missing or malformed inputs and use `hmac.compare_digest`.

## Connections

- `server.py` depends on `config.py` for `Config` and `is_loopback_host`, on `service.py` for route logic, and on `store.py` for the `DispatchStore` passed through `create_server()`.
- `service.py` depends on `config.py`, `delivery.py`, and `store.py`; it starts delivery threads and an expiry sweeper, and resumes undelivered dispatches from `store.list_undelivered()`.
- `delivery.py` depends on `config.py`, `signing.py`, and `store.py`; it reads webhook configuration at delivery time and writes stage, attempt, and error updates through `store.update_dispatch()`.
- `store.py` uses `sqlite3` with WAL mode, a single connection guarded by a `threading.RLock`, and tables for dispatches, events, and HITL questions. `config.py` and `cli.py` read environment variables and token/webhook files under the configured run directory; all listed imports are from the Python standard library.

## Review notes

- Check principal separation in `service.py`: bridge-only creation and HITL answering, return-only progress/completion/failure/question, and shared read/cancel access.
- Check any change to `TERMINAL_STATES`, `only_if_non_terminal`, or the `409` paths, since delivery, expiry, cancel, and return handlers all rely on terminal rows not being overwritten.
- Check ordering in `handle_create_dispatch`: idempotency lookup precedes webhook and capacity checks, and `store.create_dispatch` also returns an existing row for a duplicate idempotency key.
- Check secret handling in `config.py`: file precedence over env only on success, `missing` as the sole env fallback in `_resolve_one`, and no file contents in returned error strings.
- Check delivery deduplication via `_delivering` in `service.py` and `webhook_delivered_at` in `delivery.py`, plus the sweeper loop in `service.py`, which catches and discards exceptions from `expire_stale_dispatches()`.

<!-- openwiki:generated -->

## Files

- `session-provider/src/grokbot_session_provider/__init__.py`
- `session-provider/src/grokbot_session_provider/cli.py`
- `session-provider/src/grokbot_session_provider/config.py`
- `session-provider/src/grokbot_session_provider/delivery.py`
- `session-provider/src/grokbot_session_provider/server.py`
- `session-provider/src/grokbot_session_provider/service.py`
- `session-provider/src/grokbot_session_provider/signing.py`
- `session-provider/src/grokbot_session_provider/store.py`
