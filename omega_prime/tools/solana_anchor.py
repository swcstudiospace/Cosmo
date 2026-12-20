"""Solana devnet anchor tool (substrate-solana-devnet).

Devnet impermanence: Solana devnet state can reset at any time. An
anchor is evidence of submission, not permanence, and must never be
presented as a permanent record.

Two honest halves, per docs/substrate-leverage/architecture.md:

- CONSTRUCT + VERIFY (real, working now, local and pure): build an
  anchor payload via ``omega_prime.agent.anchor_payload`` and verify an
  anchor record by re-deriving its canonical form and hash.
- SUBMIT (stub, by design): always returns the architecture envelope
  with ``status: not_configured``. Activation is an owner switch
  (owner-held Solana devnet keypair, item W64; switch spec
  ``docs/substrate-leverage/switches/solana-activation.md``). The
  submit path takes an opaque signer reference (an identifier string)
  only. This module contains no keypair generation, no seed handling,
  and no signing code paths, and it performs no network calls on any
  path: it is impossible for this code to hold, generate, derive, or
  persist key material.

Every result is the architecture envelope
``{status, data, error, degraded, provenance}`` with resource
``substrate-solana-devnet``. Provenance freshness for anything read
from the ``wh_anchors`` warehouse mirror is ``mirror``/``stale``,
never ``live``.
"""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Any

from omega_prime.agent.anchor_payload import (
    AnchorPayloadError,
    anchor_hash,
    build_anchor_record,
    canonical_json,
)
from omega_prime.credentials.redact import redact_text

RESOURCE = "substrate-solana-devnet"
ERROR_CAP = 500
ACTIVATION_SWITCH = (
    "owner-held Solana devnet keypair (item W64); switch spec "
    "docs/substrate-leverage/switches/solana-activation.md"
)

SOLANA_ANCHOR_TOOL_NAMES = (
    "substrate_solana_anchor_construct",
    "substrate_solana_anchor_verify",
    "substrate_solana_anchor_submit",
)


def _now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _envelope(
    status: str,
    *,
    surface: str,
    data: Any = None,
    error: str | None = None,
    freshness: str = "live",
    state: str | None = None,
    timestamp: str | None = None,
) -> dict:
    return {
        "status": status,
        "data": data,
        "error": redact_text(error)[:ERROR_CAP] if error else None,
        "degraded": {"active": False, "reason": None, "source_field": None},
        "provenance": {
            "resource": RESOURCE,
            "instance": RESOURCE,
            "surface": surface,
            "timestamp": timestamp or _now_iso(),
            "freshness": freshness,
            "state": state,
        },
    }


def construct_anchor(
    *,
    content_hash: str,
    timestamp: str,
    correlation_id: str,
    task_id: str,
    programme_id: str,
) -> dict:
    """Build an anchor payload + record. Local, pure, no network."""
    try:
        record = build_anchor_record(
            content_hash=content_hash,
            timestamp=timestamp,
            correlation_id=correlation_id,
            task_id=task_id,
            programme_id=programme_id,
        )
    except AnchorPayloadError as exc:
        return _envelope(
            "unknown", surface="anchor_payload", error=f"tool_error: {exc}"
        )
    return _envelope(
        "reachable-and-answering", surface="anchor_payload", data=record, state="ok"
    )


def verify_anchor(
    record: Any,
    *,
    freshness: str = "live",
    provenance_timestamp: str | None = None,
) -> dict:
    """Verify an anchor record by re-deriving canonical form + hash.

    ``record`` is ``{payload, anchor_hash}`` (``hash`` also accepted as
    the expected-hash key). ``freshness`` is passed through to
    provenance: a record sourced from the wh_anchors mirror must be
    passed as ``mirror`` or ``stale``, never ``live``.
    """
    if freshness not in ("live", "mirror", "stale"):
        return _envelope(
            "unknown",
            surface="anchor_verify",
            error="tool_error: freshness must be live, mirror, or stale",
            freshness="live",
        )
    if not isinstance(record, dict) or not isinstance(record.get("payload"), dict):
        return _envelope(
            "unknown",
            surface="anchor_verify",
            error="tool_error: record must be an object with a payload object",
            freshness=freshness,
            timestamp=provenance_timestamp,
        )
    expected = record.get("anchor_hash", record.get("hash"))
    if not isinstance(expected, str) or not expected:
        return _envelope(
            "unknown",
            surface="anchor_verify",
            error="tool_error: record must carry an anchor_hash string",
            freshness=freshness,
            timestamp=provenance_timestamp,
        )
    payload = record["payload"]
    try:
        derived = anchor_hash(payload)
        canonical = canonical_json(payload)
    except AnchorPayloadError as exc:
        return _envelope(
            "unknown",
            surface="anchor_verify",
            error=f"tool_error: {exc}",
            freshness=freshness,
            timestamp=provenance_timestamp,
        )
    if derived != expected:
        return _envelope(
            "unknown",
            surface="anchor_verify",
            error=(
                "tool_error: verification_failed: anchor hash mismatch "
                f"(expected {expected}, derived {derived})"
            ),
            freshness=freshness,
            timestamp=provenance_timestamp,
            state="mismatch",
        )
    return _envelope(
        "reachable-and-answering",
        surface="anchor_verify",
        data={
            "verified": True,
            "anchor_hash": derived,
            "canonical_json": canonical,
            "payload": payload,
        },
        freshness=freshness,
        timestamp=provenance_timestamp,
        state="ok",
    )


def submit_anchor(
    record: Any = None,
    *,
    signer_ref: str | None = None,
    transport: Any = None,
) -> dict:
    """Submission stub: never sends, for any input.

    ``signer_ref`` is an opaque identifier string only (for example
    ``owner-keypair-ref:W64``). ``transport`` is accepted solely so a
    contract test can assert by call count that it is never used.
    """
    _ = (record, signer_ref, transport)  # deliberately unused; no send path exists
    return _envelope(
        "not_configured",
        surface="solana_devnet_submit",
        error=(
            "not_configured: Solana devnet anchor submission is not "
            f"configured; activation switch is the {ACTIVATION_SWITCH}. "
            "No signer is available to this code and no submission was "
            "attempted. Devnet state can reset; an anchor is evidence "
            "of submission, not permanence."
        ),
        state="not_configured",
    )


def register_solana_anchor_tools(registry: Any, transport: Any = None) -> list[str]:
    """Register the three solana anchor tools. No client, no network."""

    def construct_tool(
        content_hash: str,
        timestamp: str,
        correlation_id: str,
        task_id: str,
        programme_id: str,
    ) -> dict:
        return construct_anchor(
            content_hash=content_hash,
            timestamp=timestamp,
            correlation_id=correlation_id,
            task_id=task_id,
            programme_id=programme_id,
        )

    def verify_tool(record: dict, freshness: str = "live") -> dict:
        return verify_anchor(record, freshness=freshness)

    def submit_tool(record: dict | None = None, signer_ref: str | None = None) -> dict:
        return submit_anchor(record, signer_ref=signer_ref, transport=transport)

    handlers = {
        "substrate_solana_anchor_construct": construct_tool,
        "substrate_solana_anchor_verify": verify_tool,
        "substrate_solana_anchor_submit": submit_tool,
    }
    if set(handlers) != set(SOLANA_ANCHOR_TOOL_NAMES):
        raise RuntimeError("solana anchor handlers drifted from tool names")
    for name in SOLANA_ANCHOR_TOOL_NAMES:
        description, parameters = _SCHEMAS[name]
        registry.register(name, description, parameters, handlers[name])
    return list(SOLANA_ANCHOR_TOOL_NAMES)


def _string(description: str) -> dict:
    return {"type": "string", "description": description}


_SCHEMAS: dict[str, tuple[str, dict]] = {
    "substrate_solana_anchor_construct": (
        "Build a canonical Solana devnet anchor payload and its SHA-256 "
        "anchor hash (local, pure). Devnet state can reset; an anchor is "
        "evidence of submission, not permanence.",
        {
            "type": "object",
            "properties": {
                "content_hash": _string(
                    "SHA-256 (64 lowercase hex) of the content being anchored."
                ),
                "timestamp": _string(
                    "Anchor timestamp (ISO-8601), supplied by the caller."
                ),
                "correlation_id": _string("Correlation identity for this anchor."),
                "task_id": _string("Task identity for this anchor."),
                "programme_id": _string("Programme identity for this anchor."),
            },
            "required": [
                "content_hash",
                "timestamp",
                "correlation_id",
                "task_id",
                "programme_id",
            ],
        },
    ),
    "substrate_solana_anchor_verify": (
        "Verify a Solana devnet anchor record by re-deriving its "
        "canonical form and hash and comparing them. Records read from "
        "the wh_anchors warehouse mirror must pass freshness mirror or "
        "stale, never live. Devnet state can reset; an anchor is "
        "evidence of submission, not permanence.",
        {
            "type": "object",
            "properties": {
                "record": {
                    "type": "object",
                    "description": "Anchor record {payload, anchor_hash}.",
                },
                "freshness": _string("One of live, mirror, stale. Default live."),
            },
            "required": ["record"],
        },
    ),
    "substrate_solana_anchor_submit": (
        "Submit a Solana devnet anchor. NOT CONFIGURED by design: always "
        "returns the not_configured envelope naming the owner activation "
        "switch (W64) and performs no network call. Takes an opaque "
        "signer reference only; this tool cannot hold key material. "
        "Devnet state can reset; an anchor is evidence of submission, "
        "not permanence.",
        {
            "type": "object",
            "properties": {
                "record": {"type": "object", "description": "Anchor record to submit."},
                "signer_ref": _string(
                    "Opaque signer reference identifier only, e.g. owner-keypair-ref:W64."
                ),
            },
            "required": [],
        },
    ),
}

__all__ = [
    "ACTIVATION_SWITCH",
    "RESOURCE",
    "SOLANA_ANCHOR_TOOL_NAMES",
    "construct_anchor",
    "register_solana_anchor_tools",
    "submit_anchor",
    "verify_anchor",
]
