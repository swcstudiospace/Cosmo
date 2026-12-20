"""Canonical, versioned Solana devnet anchor payload.

Pure module: no I/O, no network, no clock reads. Timestamps are inputs.

An anchor payload is the allowlisted field set below and nothing else.
Unknown fields are rejected, never silently dropped. The canonical form
is JSON with sorted keys and no insignificant whitespace; the anchor
hash is SHA-256 over those canonical bytes.

Devnet impermanence: Solana devnet state can reset. An anchor is
evidence of submission, not permanence.
"""

from __future__ import annotations

import hashlib
import json
import re
from typing import Any

PAYLOAD_VERSION = 1

# The complete allowlist. ``content_hash`` is the SHA-256 (lowercase hex)
# of the content being anchored; the anchor hash returned by
# :func:`anchor_hash` is a separate hash over this whole payload.
ALLOWED_FIELDS = frozenset(
    {
        "payload_version",
        "content_hash",
        "timestamp",
        "correlation_id",
        "task_id",
        "programme_id",
    }
)
REQUIRED_FIELDS = ALLOWED_FIELDS

_HEX64 = re.compile(r"^[0-9a-f]{64}$")


class AnchorPayloadError(ValueError):
    """Raised when a payload violates the allowlist or field rules."""


def validate_payload(payload: Any) -> dict:
    if not isinstance(payload, dict):
        raise AnchorPayloadError("payload must be an object")
    unknown = sorted(set(payload) - ALLOWED_FIELDS)
    if unknown:
        raise AnchorPayloadError(f"unknown field(s) rejected: {', '.join(unknown)}")
    missing = sorted(REQUIRED_FIELDS - set(payload))
    if missing:
        raise AnchorPayloadError(f"missing field(s): {', '.join(missing)}")
    if payload["payload_version"] != PAYLOAD_VERSION:
        raise AnchorPayloadError(
            f"payload_version must be {PAYLOAD_VERSION}, got {payload['payload_version']!r}"
        )
    if not isinstance(payload["content_hash"], str) or not _HEX64.match(
        payload["content_hash"]
    ):
        raise AnchorPayloadError("content_hash must be 64 lowercase hex characters")
    for field in ("timestamp", "correlation_id", "task_id", "programme_id"):
        value = payload[field]
        if not isinstance(value, str) or not value.strip():
            raise AnchorPayloadError(f"{field} must be a non-empty string")
    return payload


def build_payload(
    *,
    content_hash: str,
    timestamp: str,
    correlation_id: str,
    task_id: str,
    programme_id: str,
    payload_version: int = PAYLOAD_VERSION,
) -> dict:
    """Build and validate an anchor payload from explicit inputs only."""
    return validate_payload(
        {
            "payload_version": payload_version,
            "content_hash": content_hash,
            "timestamp": timestamp,
            "correlation_id": correlation_id,
            "task_id": task_id,
            "programme_id": programme_id,
        }
    )


def canonical_json(payload: dict) -> str:
    validate_payload(payload)
    return json.dumps(
        payload, sort_keys=True, separators=(",", ":"), ensure_ascii=False
    )


def canonical_bytes(payload: dict) -> bytes:
    return canonical_json(payload).encode("utf-8")


def anchor_hash(payload: dict) -> str:
    """SHA-256 (lowercase hex) over the canonical form of ``payload``."""
    return hashlib.sha256(canonical_bytes(payload)).hexdigest()


def content_hash_for(content: bytes) -> str:
    """SHA-256 (lowercase hex) of raw content bytes being anchored."""
    if not isinstance(content, (bytes, bytearray)):
        raise AnchorPayloadError("content must be bytes")
    return hashlib.sha256(bytes(content)).hexdigest()


def build_anchor_record(
    *,
    content_hash: str,
    timestamp: str,
    correlation_id: str,
    task_id: str,
    programme_id: str,
) -> dict:
    """Return ``{payload, canonical_json, anchor_hash}`` for the inputs."""
    payload = build_payload(
        content_hash=content_hash,
        timestamp=timestamp,
        correlation_id=correlation_id,
        task_id=task_id,
        programme_id=programme_id,
    )
    return {
        "payload": payload,
        "canonical_json": canonical_json(payload),
        "anchor_hash": anchor_hash(payload),
    }


__all__ = [
    "ALLOWED_FIELDS",
    "PAYLOAD_VERSION",
    "REQUIRED_FIELDS",
    "AnchorPayloadError",
    "anchor_hash",
    "build_anchor_record",
    "build_payload",
    "canonical_bytes",
    "canonical_json",
    "content_hash_for",
    "validate_payload",
]
