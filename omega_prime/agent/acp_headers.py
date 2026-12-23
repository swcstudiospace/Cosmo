"""ACP header discipline (Wave 6 wiring, PA-9 host remainder).

pa-core's session engine speaks to its host over ACP (the Agent
Client Protocol) and stamps every call with a small, fixed header
set: the protocol version, the session id, the request id, and the
client identity. Wave 5 ported the session-engine mechanics and left
the header surface — host integration, not engine mechanics — to
this wave.

This module is that surface, pattern-level and transport-free (the
E-L6 client-surface patterns in `client_surface.py` own negotiation
and correlation; this owns the headers those exchanges carry):

- `build_headers` mints a complete set for one call. The
  protocol-owned keys (`x-acp-protocol-version`, `x-acp-session-id`,
  `x-acp-request-id`) always come from the call's own facts.
- `validate_headers` checks an incoming set: required keys present,
  protocol version compatible (same major, minor not newer than
  ours — the ACP negotiation posture), ids non-empty. It returns the
  list of problems, never raises on a peer's bad headers.
- `merge_headers` layers caller extras *under* a built set: extras
  may add keys but can never override a protocol-owned key — a
  caller that could restamp the session id could impersonate
  another session, so the owned keys win silently and by design.
"""

from __future__ import annotations

from typing import Any

PROTOCOL_VERSION = "1.0"

HEADER_PROTOCOL_VERSION = "x-acp-protocol-version"
HEADER_SESSION_ID = "x-acp-session-id"
HEADER_REQUEST_ID = "x-acp-request-id"
HEADER_CLIENT_NAME = "x-acp-client-name"
HEADER_CLIENT_VERSION = "x-acp-client-version"

_OWNED_KEYS = frozenset(
    {HEADER_PROTOCOL_VERSION, HEADER_SESSION_ID, HEADER_REQUEST_ID}
)
_REQUIRED_KEYS = (HEADER_PROTOCOL_VERSION, HEADER_SESSION_ID, HEADER_REQUEST_ID)


def build_headers(
    *,
    session_id: str,
    request_id: str,
    client_name: str = "omega-prime",
    client_version: str = "",
    extra: dict[str, str] | None = None,
) -> dict[str, str]:
    """A complete ACP header set for one call."""
    headers = {
        HEADER_PROTOCOL_VERSION: PROTOCOL_VERSION,
        HEADER_SESSION_ID: session_id,
        HEADER_REQUEST_ID: request_id,
        HEADER_CLIENT_NAME: client_name,
    }
    if client_version:
        headers[HEADER_CLIENT_VERSION] = client_version
    return merge_headers(headers, extra or {})


def merge_headers(built: dict[str, str], extra: dict[str, str]) -> dict[str, str]:
    """Layer `extra` under `built`: extras add keys, owned keys in
    `built` are never overridden (case-insensitively)."""
    merged = dict(extra)
    owned_lower = {key.lower() for key in _OWNED_KEYS}
    for key in list(merged):
        if key.lower() in owned_lower:
            del merged[key]
    merged.update(built)
    return merged


def _parse_version(value: str) -> tuple[int, int] | None:
    parts = value.strip().split(".")
    if len(parts) != 2 or not all(part.isdigit() for part in parts):
        return None
    return int(parts[0]), int(parts[1])


def validate_headers(headers: Any) -> list[str]:
    """Problems with an incoming ACP header set; empty means valid."""
    if not isinstance(headers, dict):
        return ["headers must be a mapping"]
    lowered = {str(key).lower(): value for key, value in headers.items()}
    problems: list[str] = []
    for key in _REQUIRED_KEYS:
        value = lowered.get(key)
        if value is None or not str(value).strip():
            problems.append(f"missing or empty header: {key}")
    version = lowered.get(HEADER_PROTOCOL_VERSION)
    if version is not None and str(version).strip():
        theirs = _parse_version(str(version))
        ours = _parse_version(PROTOCOL_VERSION)
        if theirs is None:
            problems.append(f"unparsable protocol version: {version!r}")
        elif ours is not None and (
            theirs[0] != ours[0] or theirs[1] > ours[1]
        ):
            problems.append(
                f"incompatible protocol version: {version!r} "
                f"(ours {PROTOCOL_VERSION})"
            )
    return problems


__all__ = [
    "HEADER_CLIENT_NAME",
    "HEADER_CLIENT_VERSION",
    "HEADER_PROTOCOL_VERSION",
    "HEADER_REQUEST_ID",
    "HEADER_SESSION_ID",
    "PROTOCOL_VERSION",
    "build_headers",
    "merge_headers",
    "validate_headers",
]
