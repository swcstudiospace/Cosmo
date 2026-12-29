"""HMAC-SHA256 request signing and verification for outbound webhooks."""

from __future__ import annotations

import hashlib
import hmac

SIGNATURE_PREFIX = "sha256="


def sign_payload(secret: str, raw_body: bytes) -> str:
    """Return 'sha256=<hex>' HMAC-SHA256 over the exact raw request body."""
    if not secret:
        raise ValueError("webhook secret must be non-empty")
    digest = hmac.new(secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()
    return SIGNATURE_PREFIX + digest


def verify_signature(secret: str, raw_body: bytes, header_value: str) -> bool:
    """Constant-time verification of X-Cosmo-Signature-256."""
    if not secret or not header_value or not header_value.startswith(SIGNATURE_PREFIX):
        return False
    expected = sign_payload(secret, raw_body)
    return hmac.compare_digest(expected, header_value.strip())


def sign_webhook_payload(secret: str, raw_body: bytes, timestamp: int | str) -> str:
    """Return Stripe-style 't=<unix seconds>,v1=<hex>' HMAC-SHA256 over '<t>.<raw_body>'."""
    if not secret:
        raise ValueError("webhook secret must be non-empty")
    ts = str(timestamp).strip()
    if not ts or not ts.isdigit():
        raise ValueError("timestamp must be a non-negative integer in unix seconds")
    signed_bytes = f"{ts}.".encode("utf-8") + raw_body
    digest = hmac.new(secret.encode("utf-8"), signed_bytes, hashlib.sha256).hexdigest()
    return f"t={ts},v1={digest}"


def verify_webhook_signature(secret: str, raw_body: bytes, header_value: str) -> bool:
    """Constant-time verification of Stripe-style X-Cosmo-Webhook-Signature."""
    if not secret or not header_value:
        return False
    parts: dict[str, str] = {}
    for item in header_value.split(","):
        if "=" not in item:
            continue
        k, v = item.split("=", 1)
        parts[k.strip()] = v.strip()
    ts = parts.get("t", "")
    v1 = parts.get("v1", "")
    if not ts or not ts.isdigit() or not v1:
        return False
    expected = sign_webhook_payload(secret, raw_body, ts)
    expected_v1 = expected.split(",v1=", 1)[1]
    return hmac.compare_digest(expected_v1, v1)
