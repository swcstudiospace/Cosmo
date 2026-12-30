"""Outbound HTTPS webhook delivery with HMAC-SHA256 signing and backoff."""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.request
from typing import Any, Callable

from . import (
    CONTRACT_VERSION,
    DELIVERY_ID_HEADER,
    PROVIDER_ID,
    PROVIDER_NAME,
    SIGNATURE_HEADER,
    TIMESTAMP_HEADER,
    WEBHOOK_SIGNATURE_HEADER,
    VERSION,
)
from .config import Config
from .signing import sign_payload, sign_webhook_payload
from .store import DispatchStore, utc_now_iso

HttpPostFn = Callable[[str, bytes, dict[str, str], float], tuple[int, str]]
SleepFn = Callable[[float], None]


def default_http_post(
    url: str, raw_body: bytes, headers: dict[str, str], timeout_s: float
) -> tuple[int, str]:
    req = urllib.request.Request(url, data=raw_body, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            status = getattr(resp, "status", resp.getcode())
            return int(status), ""
    except urllib.error.HTTPError as exc:
        return int(exc.code), f"HTTP {exc.code}"


def excerpt_prompt(prompt: str, max_bytes: int) -> tuple[str, bool, int]:
    """Return (excerpt, truncated, original_utf8_bytes)."""
    raw = prompt.encode("utf-8")
    original = len(raw)
    if original <= max_bytes:
        return prompt, False, original
    cut = raw[:max_bytes]
    while cut:
        try:
            return cut.decode("utf-8"), True, original
        except UnicodeDecodeError:
            cut = cut[:-1]
    return "", True, original


def build_outbound_payload(
    dispatch: dict[str, Any],
    arguments: dict[str, Any],
    *,
    excerpt_bytes: int = 4096,
) -> dict[str, Any]:
    """Compact webhook body: routing fields first, prompt excerpted.

    The full prompt stays in the store and is fetched with GET /dispatch/<id>.
    Field order is insertion order; the body is not key-sorted, so a truncated
    delivery still starts with dispatch_id.
    """
    prompt = arguments.get("prompt") if isinstance(arguments.get("prompt"), str) else ""
    excerpt, truncated, prompt_bytes = excerpt_prompt(prompt, excerpt_bytes)
    compact_args = {
        "title": arguments.get("title") or dispatch.get("title") or "",
        "tier": arguments.get("tier") or dispatch.get("tier") or "",
        "reason": arguments.get("reason") or dispatch.get("reason") or "",
        "prompt": excerpt,
        "prompt_truncated": truncated,
        "prompt_bytes": prompt_bytes,
    }
    return {
        "dispatch_id": dispatch["dispatch_id"],
        "provider": PROVIDER_NAME,
        "plugin_id": PROVIDER_ID,
        "correlation_id": dispatch["correlation_id"],
        "idempotency_key": dispatch["idempotency_key"],
        "tool": "session.dispatch",
        "contract_version": CONTRACT_VERSION,
        "created_at": dispatch["created_at"],
        "caller": dispatch["caller"],
        "arguments": compact_args,
    }


def encode_outbound_body(payload: dict[str, Any]) -> bytes:
    return json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")


def _is_transient_status(status: int) -> bool:
    return status == 429 or status >= 500


def deliver_dispatch(
    config: Config,
    store: DispatchStore,
    dispatch: dict[str, Any],
    arguments: dict[str, Any],
    *,
    http_post: HttpPostFn = default_http_post,
    sleep_fn: SleepFn = time.sleep,
) -> dict[str, Any]:
    """Deliver one dispatch to the configured Grok Bot webhook with retry/backoff.

    Never logs or stores the webhook URL or HMAC secret.
    """
    dispatch_id = dispatch["dispatch_id"]
    current = store.get_by_id(dispatch_id) or dispatch
    if current.get("status") in ("completed", "failed", "cancelled"):
        return current
    if current.get("webhook_delivered_at"):
        return current

    url, secret, err_reason = config.resolve_webhook()
    if err_reason or not url or not secret:
        updated = store.update_dispatch(
            dispatch_id,
            status="failed",
            stage="webhook_unconfigured",
            error_code="WEBHOOK_UNCONFIGURED",
            error_detail=f"Grok Bot webhook is not configured ({err_reason or 'missing'})",
            transient=False,
            event_class="webhook.unconfigured",
            event_payload={"error_code": "WEBHOOK_UNCONFIGURED", "reason": err_reason},
            only_if_non_terminal=True,
        )
        return updated or dispatch

    payload = build_outbound_payload(
        current, arguments, excerpt_bytes=config.webhook_prompt_excerpt_bytes
    )
    raw_body = encode_outbound_body(payload)
    signature = sign_payload(secret, raw_body)

    last_error = "transport error"
    max_attempts = config.retry_max_attempts

    for attempt in range(1, max_attempts + 1):
        current = store.get_by_id(dispatch_id) or current
        if current.get("status") in ("completed", "failed", "cancelled"):
            return current

        ts = str(int(time.time()))
        webhook_signature = sign_webhook_payload(secret, raw_body, ts)
        headers = {
            "Content-Type": "application/json",
            "User-Agent": f"cosmo-grokbot-session-provider/{VERSION}",
            SIGNATURE_HEADER: signature,
            WEBHOOK_SIGNATURE_HEADER: webhook_signature,
            DELIVERY_ID_HEADER: dispatch_id,
            TIMESTAMP_HEADER: ts,
        }

        status: int | None = None
        try:
            status, detail = http_post(url, raw_body, headers, config.webhook_timeout_s)
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_error = f"transport error: {type(exc).__name__}"
        else:
            if 200 <= status < 300:
                updated = store.update_dispatch(
                    dispatch_id,
                    stage="webhook_delivered",
                    webhook_attempts=attempt,
                    webhook_delivered_at=utc_now_iso(),
                    event_class="webhook.delivered",
                    event_payload={"attempt": attempt, "http_status": status},
                    only_if_non_terminal=True,
                )
                return updated or dispatch

            if not _is_transient_status(status):
                updated = store.update_dispatch(
                    dispatch_id,
                    status="failed",
                    stage="webhook_rejected",
                    error_code="WEBHOOK_REJECTED",
                    error_detail=f"Grok Bot webhook rejected dispatch (HTTP {status})",
                    transient=False,
                    webhook_attempts=attempt,
                    event_class="webhook.rejected",
                    event_payload={"attempt": attempt, "http_status": status},
                    only_if_non_terminal=True,
                )
                return updated or dispatch

            last_error = detail or f"HTTP {status}"

        store.update_dispatch(
            dispatch_id,
            stage="webhook_retry",
            webhook_attempts=attempt,
            event_class="webhook.retry",
            event_payload={
                "attempt": attempt,
                "max_attempts": max_attempts,
                "http_status": status,
                "reason": last_error,
            },
            only_if_non_terminal=True,
        )

        if attempt < max_attempts:
            delay = min(config.retry_max_delay_s, config.retry_base_delay_s * (2 ** (attempt - 1)))
            if delay > 0:
                sleep_fn(delay)

    updated = store.update_dispatch(
        dispatch_id,
        status="failed",
        stage="webhook_delivery_failed",
        error_code="WEBHOOK_DELIVERY_FAILED",
        error_detail=f"Grok Bot webhook delivery failed after {max_attempts} attempts ({last_error})",
        transient=True,
        webhook_attempts=max_attempts,
        event_class="webhook.failed",
        event_payload={"attempts": max_attempts, "reason": last_error, "transient": True},
        only_if_non_terminal=True,
    )
    return updated or dispatch
