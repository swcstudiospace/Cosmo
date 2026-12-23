"""HITL policy (census §2, PROVIDER): templates, render, expiry/reminder
sweeps and the summary — extracted verbatim. PLANE is the bound
Ledger adapter; `transition` is bound by the package __init__ after
provider.py loads (the sweeps call it; provider imports this module,
so the name is injected post-import rather than imported cyclically)."""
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


from .config import DB_NAME, HITL_STALE_S, HITL_TIMEOUT_S
from .events import emit_event
from .ledger import sql_escape
from .runtime import Refusal, log, log_event, now_iso
from .store import STORE_LOCK

PLANE = None       # Ledger adapter — bound by bind_host()
transition = None  # bound by muse_session_provider.__init__

HITL_TEMPLATES = {
    "confirm-action/1": "Confirm: {action}",
    "choose-option/1": "Choose one: {subject}",
    "free-text/1": "{question}",
}


def render_hitl_template(template, params):
    """Versioned HITL question templates (feature 29): the seat
    names a template + params; the bridge renders the question, so
    wording is consistent and the template id rides the record."""
    fmt = HITL_TEMPLATES.get(template)
    if fmt is None:
        raise Refusal("UPSTREAM_ERROR",
                      f"unknown hitl template: {template}", 400)
    try:
        return fmt.format(**(params or {}))
    except (KeyError, IndexError) as e:
        raise Refusal("UPSTREAM_ERROR",
                      f"hitl template {template} missing param {e}", 400)


def sweep_hitl_expiry():
    """Mark OPEN hitls past their timeout EXPIRED (programme
    addition: HITL timeout policy) and
    put the expiry on the stream. The dispatch stays WAITING_HITL —
    the seat may raise a fresh question; the expired one can never
    be answered."""
    if not HITL_TIMEOUT_S:
        return 0
    try:
        rows = PLANE.rows(
            "SELECT hitl_id, dispatch_id, asked_at FROM hitl "
            "WHERE status='OPEN'")
    except Exception:  # noqa: BLE001
        return 0
    n = 0
    now = time.time()
    for hid, did, asked in rows:
        try:
            exp = datetime.fromisoformat(asked).timestamp() + HITL_TIMEOUT_S
        except (ValueError, TypeError):
            continue
        if now > exp:
            with STORE_LOCK:
                # F-14: re-check OPEN under STORE_LOCK (answers are
                # taken under the same lock) and guard the UPDATE,
                # so an answer landing after the outer SELECT is
                # never overwritten with EXPIRED.
                _cur = PLANE.rows(
                    "SELECT status FROM hitl WHERE hitl_id="
                    f"'{sql_escape(hid)}'")
                if not _cur or _cur[0][0] != "OPEN":
                    continue
                PLANE.query(
                    f"UPDATE hitl SET status='EXPIRED' "
                    f"WHERE hitl_id='{sql_escape(hid)}' AND status='OPEN'",
                    database=DB_NAME)
                emit_event(did, "hitl.expired", "bridge",
                           {"hitl_id": hid, "timeout_s": HITL_TIMEOUT_S},
                           plane=PLANE)
            log_event("hitl_expired", hitl_id=hid, dispatch_id=did)
            n += 1
    return n


def hitl_summary():
    """Open-HITL surfacing (feature 29): count, oldest age, and
    whether the oldest is past the stale threshold."""
    out = {"open": 0, "oldest_age_s": None, "stale": False}
    try:
        rows = PLANE.rows(
            "SELECT asked_at FROM hitl WHERE status='OPEN'")
        out["open"] = len(rows)
        ages = []
        for (asked,) in rows:
            try:
                ages.append(time.time()
                            - datetime.fromisoformat(asked).timestamp())
            except (ValueError, TypeError):
                pass
        if ages:
            out["oldest_age_s"] = int(max(ages))
            out["stale"] = bool(HITL_STALE_S
                                and out["oldest_age_s"] > HITL_STALE_S)
    except Exception:  # noqa: BLE001
        pass
    return out


HEALTH_HISTORY = []


def sweep_hitl_reminders():
    """A question open past the stale threshold re-notifies ONCE
    (feature 31): a session.event with kind hitl_reminder on the
    dispatch's own subject. The events ledger is the reminded-set —
    a restart cannot double-notify."""
    if not HITL_STALE_S:
        return 0
    try:
        rows = PLANE.rows(
            "SELECT hitl_id, dispatch_id, asked_at FROM hitl "
            "WHERE status='OPEN'")
    except Exception:  # noqa: BLE001
        return 0
    n = 0
    now = time.time()
    for hid, did, asked in rows:
        try:
            age = now - datetime.fromisoformat(asked).timestamp()
        except (ValueError, TypeError):
            continue
        if age < HITL_STALE_S:
            continue
        try:
            seen = PLANE.rows(
                "SELECT count(*) FROM events WHERE "
                f"dispatch_id='{sql_escape(did)}' AND event_class='session.event' "
                f"AND payload LIKE '%hitl_reminder%' "
                f"AND payload LIKE '%{sql_escape(hid)}%'")
            if seen and int(seen[0][0]) > 0:
                continue
        except Exception:  # noqa: BLE001
            continue
        with STORE_LOCK:
            emit_event(did, "session.event", "bridge",
                       {"kind": "hitl_reminder", "hitl_id": hid,
                        "age_s": int(age)}, plane=PLANE)
        log_event("hitl_reminder", hitl_id=hid, dispatch_id=did,
                  age_s=int(age))
        n += 1
    return n

