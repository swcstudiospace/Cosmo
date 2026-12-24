"""Event append (census I-3): emit_event — ledger row under the store
lock (seq allocated as max(seq)+1), then flow publish through a
retryable on-disk outbox — plus the shared dead_letter writer.
PLANE/NATS are the bound adapters."""
import base64
import collections
import contextlib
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


from .config import DB_NAME, RUN
from .flow import redact_payload
from .ledger import sql_escape
from .runtime import log, log_event, now_iso
from .store import STORE_LOCK
from .xml_hooks import xml_event_envelope

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()

# Unpublished flow messages, name -> (subject, message). Names sort in
# emit order; each is mirrored to a file so a restart does not lose it.
_PENDING = {}
_PUBLISH_LOCK = threading.Lock()
_outbox_loaded = False
# A larger message can never publish (NATS default max_payload is 1 MiB)
# and would block everything queued behind it.
MAX_PUBLISH_BYTES = 1_000_000
# Oldest entries are dropped past this; the ledger still holds them for
# POST /dispatch/<id>/replay.
MAX_PENDING = 10_000
_batch = threading.local()


def _outbox_dir():
    return RUN / "publish-outbox"


def _outbox_put(subject, message):
    """Queue a message, on disk before it is visible to a flush. Returns
    its name, or None when it is too large to ever publish."""
    data = json.dumps([subject, message])
    if len(data) > MAX_PUBLISH_BYTES:
        log_event("publish_dropped", dispatch_id=message["dispatch_id"],
                  seq=message["seq"], reason="oversize")
        return None
    name = f"{time.time_ns():020d}-{message['dispatch_id']}-{message['seq']}.json"
    try:
        _outbox_dir().mkdir(parents=True, exist_ok=True, mode=0o700)
        fd = os.open(_outbox_dir() / (name + ".tmp"),
                     os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(data)
        os.replace(_outbox_dir() / (name + ".tmp"), _outbox_dir() / name)
    except OSError as e:
        log(f"publish outbox write failed (held in memory only): {e}")
    _PENDING[name] = (subject, message)
    return name


@contextlib.contextmanager
def publish_after_commit():
    """Hold the flow copies of events emitted in this block until it
    ends, and drop them if it raises, so consumers never hear of a
    state the dispatch row did not commit."""
    if getattr(_batch, "held", None) is not None:
        yield  # the outer block publishes
        return
    held = _batch.held = []
    try:
        yield
    finally:
        _batch.held = None
    for subject, message in held:
        _outbox_put(subject, message)
    flush_outbox()


def _load_outbox():
    global _outbox_loaded
    if _outbox_loaded:
        return
    for path in _outbox_dir().glob("*.json"):
        try:
            _PENDING.setdefault(path.name, tuple(json.loads(path.read_text())))
        except (OSError, ValueError) as e:
            log(f"publish outbox entry {path.name} unreadable: {e}")
    _outbox_loaded = True


def _discard(name):
    del _PENDING[name]
    try:
        (_outbox_dir() / name).unlink(missing_ok=True)
    except OSError as e:
        log(f"publish outbox cleanup failed: {e}")


def flush_outbox():
    """Publish pending messages oldest first, stopping at the first
    failure so per-dispatch order holds. Returns name -> ack for what
    went out; the rest stays for the next emit or health check. A
    repeat after a lost ack is deduplicated by the peer on
    (dispatch_id, seq)."""
    acks = {}
    with _PUBLISH_LOCK:
        _load_outbox()
        names = sorted(_PENDING)
        excess = max(0, len(names) - MAX_PENDING)
        for name in names[:excess]:
            message = _PENDING[name][1]
            log_event("publish_dropped", dispatch_id=message["dispatch_id"],
                      seq=message["seq"], reason="outbox-full")
            _discard(name)
        for name in names[excess:]:
            subject, message = _PENDING[name]
            try:
                acks[name] = NATS.js_publish(subject, message)
            except Exception as e:  # noqa: BLE001
                log(f"publish deferred ({len(_PENDING)} pending): {e}")
                break
            _discard(name)
    return acks


def emit_event(dispatch_id, cls, author, payload):
    """Append a session/event record: Databend row + JetStream publish.
    Raises only when the event did not reach the ledger; a failed
    publish is retried from the outbox."""
    with STORE_LOCK:
        rows = PLANE.rows(
            f"SELECT max(seq) AS m FROM events WHERE dispatch_id='{sql_escape(dispatch_id)}'")
        seq = int((rows[0][0] if rows and rows[0][0] is not None else 0)) + 1
        ts = now_iso()
        payload = dict(payload)
        payload.setdefault("schema_version", "1")
        # Flow redaction (feature 48) happens BEFORE the envelope is
        # built, so neither the published fields nor the XML carry
        # credentials. The ledger keeps the raw fields (claim-token
        # recovery and the seat's prompt read them back).
        flow_payload = redact_payload(payload)
        # Outbound XML hook: stamp the envelope before anything
        # persists, so the Databend row, the JetStream copy and the
        # link frame all carry the same envelope. A payload that
        # cannot be enveloped does not post (fail-closed).
        payload["xml"] = flow_payload["xml"] = xml_event_envelope(
            dispatch_id, cls, author, seq, ts, flow_payload)
        PLANE.query(
            "INSERT INTO events VALUES ("
            f"'{sql_escape(dispatch_id)}',{seq},'{sql_escape(cls)}','{sql_escape(author)}',"
            f"'{sql_escape(json.dumps(payload))}','{ts}')", database=DB_NAME)
        subject = f"kb.event.{dispatch_id}"
        message = {"dispatch_id": dispatch_id, "seq": seq, "class": cls,
                   "author": author, "payload": flow_payload, "ts": ts}
        held = getattr(_batch, "held", None)
        if held is None:
            name = _outbox_put(subject, message)
        else:
            held.append((subject, message))
    # Reverse-dial delivery rides THIS publish: the link consumes
    # kb.event.> through its JetStream pull subscription and forwards
    # each message to the peer, acking after the socket write (owner
    # correction, 2026-12-22 19:56 — JetStream is the flow; the event
    # stream no longer rides Databend outbox writes). Dedupe key for
    # the peer stays (dispatch_id, seq), §8.2.
    ack = flush_outbox().get(name) if held is None else None
    return {"seq": seq, "stream_seq": ack.get("seq") if ack else None,
            "ts": ts}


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

