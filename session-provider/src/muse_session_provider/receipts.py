"""Receipts (census §5.4): write_receipt / write_refusal / write_audit,
extracted verbatim. PLANE is the Ledger adapter, bound by
muse_session_provider.bind_host before any call."""
import base64
import collections
import hashlib
import json
import os
import queue
import re
import socket
import ssl
import struct
import threading
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as _xml_escape
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import urllib.request
import urllib.error


from .config import DB_NAME, PLUGIN_ID, RUN
from .ledger import sql_escape
from .config import DB_NAME, RUN
from .ledger import sql_escape
from .runtime import log, now_iso

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()

# FR-05: a swallowed ledger failure used to be indistinguishable from
# success — receipts.max(ts) froze and nothing anywhere said so. Every
# failed write below now increments this counter (surfaced on the
# provider status beside the XML hook counters, so a monitor can alarm
# on it), publishes a best-effort error event on the flow plane, and —
# for write_receipt — marks the returned receipt ledger_persisted=False.
RECEIPT_WRITE_FAILURES = {"databend": 0, "jsonl": 0, "total": 0}


def _note_write_failure(kind, writer, error, context):
    """Count a swallowed ledger/flow write failure and shout about it.

    The counter is the alarm surface; the flow copy rides the same
    best-effort pattern as the dead-letter writer (events.py), so a
    ledger outage still leaves a JetStream-visible error event. The log
    line stays, as detail — it is no longer the only record.
    """
    RECEIPT_WRITE_FAILURES["databend"] += 1
    RECEIPT_WRITE_FAILURES["total"] += 1
    log(f"{writer} databend write failed: {error}")
    if NATS is not None:
        try:
            NATS.js_publish(
                f"kb.receipt_error.{kind}",
                {"kind": kind, "writer": writer, "error": str(error)[:300],
                 "context": context, "ts": now_iso(),
                 "failures_total": RECEIPT_WRITE_FAILURES["total"]})
        except Exception:  # noqa: BLE001 — best-effort copy
            pass

def write_refusal(principal, route, code, detail):
    """Every refusal lands in the refusals ledger (feature 34)."""
    try:
        PLANE.query(
            "INSERT INTO refusals VALUES ("
            f"'ref-{uuid.uuid4().hex[:12]}','{now_iso()}',"
            f"'{sql_escape(principal)}','{sql_escape(route)}',"
            f"'{sql_escape(code)}','{sql_escape(str(detail)[:300])}')",
            database=DB_NAME)
    except Exception as e:  # noqa: BLE001 — the refusal itself stands
        _note_write_failure("refusal", "refusal ledger",
                            f"({principal} {route} {code}): {e}",
                            {"principal": principal, "route": route,
                             "code": code})


def write_audit(principal, action, dispatch_id, detail=""):
    """Operator-action audit rows (feature 45): steer, answer,
    cancel and conflict actions name their principal in the ledger,
    beyond the invoke receipts."""
    try:
        PLANE.query(
            "INSERT INTO audit VALUES ("
            f"'aud-{uuid.uuid4().hex[:12]}','{now_iso()}',"
            f"'{sql_escape(principal)}','{sql_escape(action)}',"
            f"'{sql_escape(dispatch_id)}',"
            f"'{sql_escape(str(detail)[:300])}')",
            database=DB_NAME)
    except Exception as e:  # noqa: BLE001
        _note_write_failure("audit", "audit ledger",
                            f"({principal} {action} {dispatch_id}): {e}",
                            {"principal": principal, "action": action,
                             "dispatch_id": dispatch_id})


def write_receipt(correlation_id, caller, tool, outcome, duration_ms,
                  error_code=None, detail=None):
    receipt = {
        "receipt_id": "rcpt-" + uuid.uuid4().hex[:12],
        "ts": now_iso(), "correlation_id": correlation_id or "",
        "caller": caller or "anonymous", "plugin_id": PLUGIN_ID,
        "tool": tool, "outcome": outcome, "duration_ms": int(duration_ms),
        "error_code": error_code or "", "detail": (detail or "")[:500],
    }
    try:
        PLANE.query(
            "INSERT INTO receipts VALUES ("
            f"'{sql_escape(receipt['receipt_id'])}','{receipt['ts']}',"
            f"'{sql_escape(receipt['correlation_id'])}','{sql_escape(receipt['caller'])}',"
            f"'{PLUGIN_ID}','{sql_escape(tool)}','{outcome}',{int(duration_ms)},"
            f"'{sql_escape(receipt['error_code'])}','{sql_escape(receipt['detail'])}')",
            database=DB_NAME)
        receipt["ledger_persisted"] = True
    except Exception as e:  # noqa: BLE001
        # First-class outcome, not a silent log line (FR-05): the caller
        # sees the failure on the receipt itself, the failure counter
        # moves, and a kb.receipt_error.receipt event rides the flow.
        receipt["ledger_persisted"] = False
        receipt["ledger_error"] = str(e)[:300]
        _note_write_failure("receipt", "receipt",
                            e, {"receipt_id": receipt["receipt_id"],
                                "correlation_id": receipt["correlation_id"],
                                "tool": tool})
    try:
        with open(RUN / "receipts.jsonl", "a") as f:
            f.write(json.dumps(receipt) + "\n")
    except OSError as e:
        RECEIPT_WRITE_FAILURES["jsonl"] += 1
        RECEIPT_WRITE_FAILURES["total"] += 1
        log(f"receipt jsonl write failed: {e}")
    return receipt

