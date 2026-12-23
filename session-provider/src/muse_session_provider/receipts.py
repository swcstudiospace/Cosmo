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

def write_refusal(principal, route, code, detail):
    """Every refusal lands in the refusals ledger (feature 34)."""
    try:
        PLANE.query(
            "INSERT INTO refusals VALUES ("
            f"'ref-{uuid.uuid4().hex[:12]}','{now_iso()}',"
            f"'{sql_escape(principal)}','{sql_escape(route)}',"
            f"'{sql_escape(code)}','{sql_escape(str(detail)[:300])}')",
            database=DB_NAME)
    except Exception:  # noqa: BLE001 — the refusal itself stands
        pass


def write_audit(principal, action, dispatch_id, detail="", plane=None):
    """Operator-action audit rows (feature 45): steer, answer,
    cancel and conflict actions name their principal in the ledger,
    beyond the invoke receipts. plane= threads the caller's
    instance ledger (F-48); None falls back to the bound global."""
    _plane = plane if plane is not None else PLANE
    try:
        _plane.query(
            "INSERT INTO audit VALUES ("
            f"'aud-{uuid.uuid4().hex[:12]}','{now_iso()}',"
            f"'{sql_escape(principal)}','{sql_escape(action)}',"
            f"'{sql_escape(dispatch_id)}',"
            f"'{sql_escape(str(detail)[:300])}')",
            database=DB_NAME)
    except Exception as e:  # noqa: BLE001 — F-58: never swallow silently
        log(f"audit write failed (principal={principal} action={action} "
            f"dispatch={dispatch_id}): {e}")
        raise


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
    except Exception as e:  # noqa: BLE001
        log(f"receipt databend write failed: {e}")
    try:
        with open(RUN / "receipts.jsonl", "a") as f:
            f.write(json.dumps(receipt) + "\n")
    except OSError as e:
        log(f"receipt jsonl write failed: {e}")
    return receipt

