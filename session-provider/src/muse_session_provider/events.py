"""Event append (census I-3): emit_event — ledger row + flow publish
under the store lock, seq allocated as max(seq)+1, verbatim — plus
the shared dead_letter writer. PLANE/NATS are the bound adapters."""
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


from .config import DB_NAME
from .ledger import sql_escape
from .runtime import log, log_event, now_iso
from .store import STORE_LOCK
from .xml_hooks import xml_event_envelope

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()
import contextvars as _ctxvars
# F-47/F-48: per-instance adapters ride a contextvar (set by
# ProviderService.handle_post) so two instances never overwrite
# each other's module globals; explicit plane=/nats= args win,
# the bind_host globals are the last fallback.
PLANE_CTX = _ctxvars.ContextVar("provider_plane", default=None)
NATS_CTX = _ctxvars.ContextVar("provider_nats", default=None)

def emit_event(dispatch_id, cls, author, payload, plane=None, nats=None):
    """Append a session/event record: Databend row + JetStream publish.
    plane/nats thread the caller's instance adapters (F-47/F-48);
    None falls back to the bind_host module globals."""
    _plane = plane if plane is not None else (
        PLANE_CTX.get() if PLANE_CTX.get() is not None else PLANE)
    _nats = nats if nats is not None else (
        NATS_CTX.get() if NATS_CTX.get() is not None else NATS)
    # F-66: retry seq allocation+insert on cross-instance collision.
    for _attempt in range(5):
        with STORE_LOCK:
            rows = _plane.rows(
                f"SELECT max(seq) AS m FROM events WHERE dispatch_id='{sql_escape(dispatch_id)}'")
            seq = int((rows[0][0] if rows and rows[0][0] is not None else 0)) + 1
            ts = now_iso()
            payload = dict(payload)
            payload.setdefault("schema_version", "1")
            payload["xml"] = xml_event_envelope(
                dispatch_id, cls, author, seq, ts, payload)
            try:
                _plane.query(
                    "INSERT INTO events VALUES ("
                    f"'{sql_escape(dispatch_id)}',{seq},'{sql_escape(cls)}','{sql_escape(author)}',"
                    f"'{sql_escape(json.dumps(payload))}','{ts}')", database=DB_NAME)
            except Exception:
                if _attempt >= 4:
                    raise
                continue
            break
    ack = _nats.js_publish(f"kb.event.{dispatch_id}",
                          {"dispatch_id": dispatch_id, "seq": seq, "class": cls,
                           "author": author, "payload": payload, "ts": ts})
    # Reverse-dial delivery rides THIS publish: the link consumes
    # kb.event.> through its JetStream pull subscription and forwards
    # each message to the peer, acking after the socket write (owner
    # correction, 2026-12-22 19:56 — JetStream is the flow; the event
    # stream no longer rides Databend outbox writes). Dedupe key for
    # the peer stays (dispatch_id, seq), §8.2.
    return {"seq": seq, "stream_seq": ack.get("seq"), "ts": ts}


def dead_letter(dispatch_id, reason, body_text):
    """Park a poison stream message (feature 15): a ledger row in
    dead_letters, a copy on kb.dead.<dispatch>, and a structured
    log event. The original is acked by the caller afterwards —
    the message leaves the stream exactly once, into the open."""
    dead_id = "dead-" + uuid.uuid4().hex[:12]
    try:
        PLANE.query(
            "INSERT INTO dead_letters VALUES ("
            f"'{dead_id}','{sql_escape(dispatch_id)}',"
            f"'{sql_escape(reason)}','{sql_escape(body_text[:4000])}',"
            f"'{now_iso()}')", database=DB_NAME)
    except Exception as e:  # noqa: BLE001
        log(f"dead-letter ledger write failed: {e}")
    try:
        NATS.js_publish(
            f"kb.dead.{dispatch_id or 'unparseable'}",
            {"dead_id": dead_id, "dispatch_id": dispatch_id,
             "reason": reason, "body": body_text[:4000],
             "ts": now_iso()})
    except Exception:  # noqa: BLE001 — best-effort copy
        pass
    log_event("dead_letter", dispatch_id=dispatch_id or "unparseable",
              reason=reason, dead_id=dead_id)
    return dead_id

