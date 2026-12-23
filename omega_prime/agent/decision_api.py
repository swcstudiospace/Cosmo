"""The decision_api request protocol (Wave 6 wiring, PA-9 remainder).

pa-core's session engine exposes its decision points to the host as a
request protocol: the engine does not decide alone — it *asks*, the
host answers, and both sides of the exchange are recorded. Wave 5
ported the decision mechanics (the core's `DecisionLog`); this module
is the host-side protocol Wave 5 left to Wave 6.

The protocol is transport-free by design (the host moves envelopes;
task 76's bus owns transport):

- A **request** envelope: `{"request_id", "kind", "detail"}` —
  `submit` mints the id, records a `decision_requested` entry in the
  session's decision log, and returns the envelope for the host to
  carry to whoever decides (an operator surface, a policy module,
  another agent).
- A **response** envelope: `{"request_id", "outcome", "detail"}` —
  `resolve` matches it to the open request, records a
  `decision_resolved` entry, and returns the recorded pair. A
  response for an unknown or already-resolved request is refused:
  decisions are single-shot, exactly like the speculative ledger's
  commits.
- `pending()` is the host's work list: requests submitted and not
  yet resolved, in submission order.

The log is the protocol's memory: rebuilding a `DecisionApi` over a
journaled log (see `session_journal.JsonlDecisionLog`) restores the
pending set from the recorded exchange.
"""

from __future__ import annotations

import itertools
from typing import Any, Protocol

REQUESTED = "decision_requested"
RESOLVED = "decision_resolved"


class DecisionLogLike(Protocol):
    def record(self, kind: str, detail: Any) -> int: ...
    def query(self, kind: Any = None) -> list: ...


class UnknownDecisionRequest(KeyError):
    """A response named a request that is not open."""


def _id_number(request_id: str) -> int:
    suffix = request_id.rsplit("-", 1)[-1]
    return int(suffix) if suffix.isdigit() else 0


class DecisionApi:
    """The host side of the decision request protocol, over a
    decision log (in-memory or JSONL-journaled)."""

    def __init__(self, log: DecisionLogLike, *, session_key: str = "") -> None:
        self._log = log
        self._session_key = session_key
        self._open: dict[str, dict] = {}
        # Rebuild the open set from the recorded exchange: a request
        # with no matching resolution is still pending. Minted ids stay
        # ahead of every id the journal has ever used, open or resolved.
        highest = 0
        resolved: set[str] = set()
        for record in self._log.query(RESOLVED):
            detail = record.get("detail") or {}
            if isinstance(detail, dict) and detail.get("request_id"):
                resolved.add(str(detail["request_id"]))
                highest = max(highest, _id_number(str(detail["request_id"])))
        for record in self._log.query(REQUESTED):
            detail = record.get("detail") or {}
            if not isinstance(detail, dict):
                continue
            request_id = str(detail.get("request_id") or "")
            if not request_id:
                continue
            highest = max(highest, _id_number(request_id))
            if request_id not in resolved:
                self._open[request_id] = {
                    "request_id": request_id,
                    "kind": detail.get("kind"),
                    "detail": detail.get("detail"),
                }
        self._counter = itertools.count(highest + 1)

    def submit(self, kind: str, detail: Any = None) -> dict:
        """Mint a request, record it, and return its envelope."""
        number = next(self._counter)
        prefix = f"{self._session_key}-" if self._session_key else ""
        request_id = f"{prefix}dec-{number}"
        envelope = {"request_id": request_id, "kind": kind, "detail": detail}
        self._log.record(REQUESTED, envelope)
        self._open[request_id] = envelope
        return dict(envelope)

    def pending(self) -> list[dict]:
        """Open requests, in submission order."""
        return [dict(envelope) for envelope in self._open.values()]

    def resolve(self, request_id: str, outcome: str, detail: Any = None) -> dict:
        """Record the response to an open request and return the
        recorded resolution. Unknown or already-resolved ids raise
        `UnknownDecisionRequest` — a decision is never recorded
        twice."""
        envelope = self._open.pop(request_id, None)
        if envelope is None:
            raise UnknownDecisionRequest(
                f"no open decision request {request_id!r}"
            )
        resolution = {
            "request_id": request_id,
            "kind": envelope["kind"],
            "outcome": outcome,
            "detail": detail,
        }
        self._log.record(RESOLVED, resolution)
        return dict(resolution)


__all__ = ["REQUESTED", "RESOLVED", "DecisionApi", "UnknownDecisionRequest"]
