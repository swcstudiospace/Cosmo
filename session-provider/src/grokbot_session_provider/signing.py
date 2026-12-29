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
