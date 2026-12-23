"""Harness receipts: contract §7.3 invocation receipts + LAND evidence.

Two receipt families live in the interface receipts ledger:

- **Invocation receipts** (§7.3 shape, mandatory per harness action):
  ``correlation_id``, ``caller``, ``dispatch_id``, the invoked name
  under its kind key (``tool`` / ``skill`` / ``continuum``),
  ``outcome``, ``duration_ms``, ``error_code``, ``detail`` — plus the
  additive harness fields ``receipt_id`` and ``seam_version``
  (``seam_version`` is in every harness receipt, per the design).
- **Evidence receipts**: the resolvable target of a LAND
  ``evidence_ref`` (``ledger://receipts/<receipt_id>``). An evidence
  receipt additionally carries the desk-receipt fields
  (``commands`` / ``claims`` / ``unverified``) so it can pass
  ``lead_receipt_check`` validation — the desk's existing validator,
  :meth:`omega_prime.tools.lead.LeadClient.receipt_check`, imported
  here, never reimplemented.

LAND evidence resolution (SPEC §4.1, two layers): layer 1 (non-empty
ref) is the machine's guard in ``seam.py``; layer 2 lives here — the
ref must resolve to a row in the interface receipts ledger *and* that
row must pass ``lead_receipt_check``. A fabricated or invalid ref is
refused, the refusal is recorded in the refusals ledger (contract
§10.3), and no transition is mirrored.
"""

from __future__ import annotations

import secrets
import time
from collections.abc import Callable
from typing import Any

from omega_prime.interface.errors import GATE_REFUSAL

from .seam import SEAM_VERSION

__all__ = [
    "EVIDENCE_REF_PREFIX",
    "SEAM_VERSION",
    "default_receipt_checker",
    "evidence_ref",
    "find_receipt",
    "new_receipt_id",
    "resolve_evidence_ref",
    "write_evidence_receipt",
    "write_invocation_receipt",
]

EVIDENCE_REF_PREFIX = "ledger://receipts/"

#: A checker takes a receipt dict and returns the desk validator's
#: verdict dict (``{"ok": bool, ...}``). Injectable for tests/fakes.
ReceiptChecker = Callable[[dict], dict]


def new_receipt_id() -> str:
    return "rcpt-" + secrets.token_hex(6)


def default_receipt_checker() -> ReceiptChecker:
    """The real ``lead_receipt_check``: LeadClient.receipt_check."""
    from omega_prime.tools.lead import LeadClient, LeadContext

    client = LeadClient(LeadContext(root="."))
    return client.receipt_check


def _base_receipt(ledger, *, correlation_id: str, caller: str,
                  dispatch_id: str | None, kind: str, name: str,
                  outcome: str, duration_ms: int,
                  error_code: str | None, detail: str,
                  ts: float, extra: dict[str, Any] | None = None
                  ) -> dict[str, Any]:
    # Built in full before the ledger insert: the ledger serialises at
    # insert time, so fields added afterwards would never persist.
    receipt = {
        "receipt_id": new_receipt_id(),
        "correlation_id": correlation_id,
        "caller": caller,
        "dispatch_id": dispatch_id,
        kind: name,
        "outcome": outcome,
        "duration_ms": duration_ms,
        "error_code": error_code,
        "detail": detail,
        "ts": ts,
        "seam_version": SEAM_VERSION,
        **(extra or {}),
    }
    ledger.add_receipt(receipt)
    return receipt


def write_invocation_receipt(ledger, *, correlation_id: str, caller: str,
                             dispatch_id: str | None, name: str,
                             kind: str = "continuum", outcome: str = "ok",
                             duration_ms: int = 0,
                             error_code: str | None = None, detail: str = "",
                             node_id: str | None = None,
                             event: str | None = None,
                             clock: Callable[[], float] = time.time
                             ) -> dict[str, Any]:
    """Write one §7.3-shaped invocation receipt to the ledger."""
    extra: dict[str, Any] = {}
    if node_id is not None:
        extra["node_id"] = node_id
    if event is not None:
        extra["event"] = event
    return _base_receipt(
        ledger, correlation_id=correlation_id, caller=caller,
        dispatch_id=dispatch_id, kind=kind, name=name, outcome=outcome,
        duration_ms=duration_ms, error_code=error_code, detail=detail,
        ts=clock(), extra=extra)


def write_evidence_receipt(ledger, *, correlation_id: str, caller: str,
                           dispatch_id: str | None, detail: str,
                           commands: list | None = None,
                           claims: list | None = None,
                           unverified: list | None = None,
                           tool: str = "continuum.land-evidence",
                           clock: Callable[[], float] = time.time
                           ) -> dict[str, Any]:
    """Write a LAND-grade evidence receipt; cite it via :func:`evidence_ref`.

    The record is both a §7.3 invocation receipt and a desk receipt
    (``commands`` / ``claims`` / ``unverified``), so the default empty
    evidence form passes ``lead_receipt_check`` structurally; callers
    citing real commands get the validator's full captured-execution
    discipline from the desk validator itself.
    """
    return _base_receipt(
        ledger, correlation_id=correlation_id, caller=caller,
        dispatch_id=dispatch_id, kind="tool", name=tool, outcome="ok",
        duration_ms=0, error_code=None, detail=detail, ts=clock(),
        extra={
            "commands": list(commands or []),
            "claims": list(claims or []),
            "unverified": list(
                unverified if unverified is not None
                else ["rule adherence by future agents"]),
            "bot": caller,
        })


def evidence_ref(receipt: dict) -> str:
    return f"{EVIDENCE_REF_PREFIX}{receipt['receipt_id']}"


def find_receipt(ledger, receipt_id: str) -> dict | None:
    for row in ledger.receipts():
        if row.get("receipt_id") == receipt_id:
            return row
    return None


def resolve_evidence_ref(ledger, ref: str | None, *,
                         checker: ReceiptChecker | None = None,
                         record_refusal: bool = False,
                         principal: str = "operator",
                         route: str = "continuum.land",
                         clock: Callable[[], float] = time.time
                         ) -> dict | None:
    """Resolve a LAND evidence ref, or return None (refused).

    Resolution = the ref is a canonical ``ledger://receipts/<id>``,
    the id exists in the interface receipts ledger, and the row passes
    ``lead_receipt_check``. With ``record_refusal`` the refusal is
    written to the refusals ledger (§10.3) naming the failure layer.
    """
    reason: str | None = None
    receipt: dict | None = None
    if not ref or not str(ref).strip():
        reason = "LAND evidence ref is empty"
    elif not str(ref).startswith(EVIDENCE_REF_PREFIX):
        reason = f"LAND evidence ref is not a ledger ref: {ref}"
    else:
        receipt = find_receipt(ledger, str(ref)[len(EVIDENCE_REF_PREFIX):])
        if receipt is None:
            reason = f"LAND evidence ref does not resolve: {ref}"
    if reason is None and receipt is not None:
        check = (checker or default_receipt_checker())(receipt)
        if not check.get("ok"):
            reason = ("LAND evidence receipt fails lead_receipt_check: "
                      + "; ".join(check.get("problems") or
                                  [str(check.get("error", "invalid"))]))
            receipt = None
    if reason is not None:
        if record_refusal:
            ledger.add_refusal({"principal": principal, "route": route,
                                "error_code": GATE_REFUSAL, "reason": reason,
                                "ts": clock()})
        return None
    return receipt
