"""Event append (census I-3): emit_event — ledger row under the store
lock (seq allocated as max(seq)+1), then flow publish through a
retryable on-disk outbox — plus the shared dead_letter writer.
PLANE/NATS are the bound adapters."""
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


from .config import DB_NAME, RUN
from .flow import redact_payload
from .ledger import sql_escape
from .runtime import log, log_event, now_iso
from .store import STORE_LOCK
from .xml_hooks import xml_event_envelope

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()

# Unpublished flow messages, name -> (subject, message, bytes). Names sort
# in emit order; each is mirrored to a file so a restart does not lose it.
_PENDING = {}
# _PENDING_LOCK guards _PENDING and _outbox_loaded and is never held
# across a publish; _PUBLISH_LOCK admits one flusher at a time, the only
# remover of entries.
_PENDING_LOCK = threading.Lock()
_PUBLISH_LOCK = threading.Lock()
_outbox_loaded = False
# A larger message can never publish (NATS default max_payload is 1 MiB)
# and would block everything queued behind it.
MAX_PUBLISH_BYTES = 1_000_000
# Past this, the oldest entries of the most backlogged dispatch are
# dropped; the ledger still holds them for POST /dispatch/<id>/replay.
MAX_PENDING = 10_000
MAX_PENDING_BYTES = 256_000_000


def _outbox_dir():
    return RUN / "publish-outbox"


def _outbox_put(subject, message):
    """Queue a message, mirrored to disk. Returns its name, or None when
    it is too large to ever publish."""
    data = json.dumps([subject, message])
    if len(data) > MAX_PUBLISH_BYTES:
        log_event("publish_dropped", dispatch_id=message["dispatch_id"],
                  seq=message["seq"], reason="oversize")
        return None
    name = f"{time.time_ns():020d}-{message['dispatch_id']}-{message['seq']}.json"
    with _PENDING_LOCK:
        try:
            _outbox_dir().mkdir(parents=True, exist_ok=True, mode=0o700)
            fd = os.open(_outbox_dir() / (name + ".tmp"),
                         os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                f.write(data)
                f.flush()
                os.fsync(fd)
            os.replace(_outbox_dir() / (name + ".tmp"), _outbox_dir() / name)
            # The rename is durable only once the directory is. Unlinks
            # are not synced: a resurrected message is deduplicated.
            dir_fd = os.open(_outbox_dir(), os.O_RDONLY)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError as e:
            log(f"publish outbox write failed (held in memory only): {e}")
        _PENDING[name] = (subject, message, len(data))
    return name


def _load_outbox():
    """Read what a previous process left. Caller holds _PENDING_LOCK."""
    global _outbox_loaded
    if _outbox_loaded:
        return
    for path in _outbox_dir().glob("*.json"):
        try:
            data = path.read_text()
            _PENDING.setdefault(path.name, (*json.loads(data), len(data)))
        except (OSError, ValueError) as e:
            log(f"publish outbox entry {path.name} unreadable: {e}")
    _outbox_loaded = True


def _discard(name):
    with _PENDING_LOCK:
        del _PENDING[name]
    try:
        (_outbox_dir() / name).unlink(missing_ok=True)
    except OSError as e:
        log(f"publish outbox cleanup failed: {e}")


def _evict_overflow(pending):
    """Drop entries past MAX_PENDING or MAX_PENDING_BYTES and return the
    rest, in order. Each drop takes the oldest message of the dispatch
    with the largest backlog (by count, then by bytes), so one flooding
    dispatch cannot push out the others'."""
    excess = len(pending) - MAX_PENDING
    excess_bytes = sum(size for _, (_, _, size) in pending) - MAX_PENDING_BYTES
    if excess <= 0 and excess_bytes <= 0:
        return pending
    queues, sizes = {}, collections.Counter()
    for name, (_, message, size) in pending:
        queues.setdefault(message["dispatch_id"], collections.deque()).append(
            (name, message["seq"], size))
        sizes[message["dispatch_id"]] += size
    dropped = set()
    while excess > 0 or excess_bytes > 0:
        dispatch_id = (max(queues, key=lambda d: len(queues[d]))
                       if excess > 0 else max(sizes, key=sizes.__getitem__))
        name, seq, size = queues[dispatch_id].popleft()
        sizes[dispatch_id] -= size
        excess -= 1
        excess_bytes -= size
        log_event("publish_dropped", dispatch_id=dispatch_id, seq=seq,
                  reason="outbox-full")
        _discard(name)
        dropped.add(name)
    return [entry for entry in pending if entry[0] not in dropped]


def flush_outbox():
    """Publish pending messages oldest first, stopping at the first
    failure so per-dispatch order holds. Returns name -> ack for what
    went out; the rest stays for the next emit or health check. A
    repeat after a lost ack is deduplicated by the peer on
    (dispatch_id, seq)."""
    acks = {}
    with _PUBLISH_LOCK:
        with _PENDING_LOCK:
            _load_outbox()
            pending = sorted(_PENDING.items())
        pending = _evict_overflow(pending)
        for i, (name, (subject, message, _)) in enumerate(pending):
            try:
                acks[name] = NATS.js_publish(subject, message)
            except Exception as e:  # noqa: BLE001
                log(f"publish deferred ({len(pending) - i} pending): {e}")
                break
            _discard(name)
    return acks


def emit_event(dispatch_id, cls, author, payload):
    """Append one session/event record; see emit_events."""
    return emit_events(dispatch_id, ((cls, author, payload),))[0]


def emit_events(dispatch_id, records):
    """Append (class, author, payload) records: Databend rows in one
    INSERT (all or none), then JetStream publish. Raises only when they
    did not reach the ledger; a failed publish is retried from the
    outbox."""
    with STORE_LOCK:
        rows = PLANE.rows(
            f"SELECT max(seq) AS m FROM events WHERE dispatch_id='{sql_escape(dispatch_id)}'")
        last = int((rows[0][0] if rows and rows[0][0] is not None else 0))
        ts = now_iso()
        values, messages = [], []
        for seq, (cls, author, payload) in enumerate(records, last + 1):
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
            values.append(
                f"('{sql_escape(dispatch_id)}',{seq},'{sql_escape(cls)}',"
                f"'{sql_escape(author)}','{sql_escape(json.dumps(payload))}',"
                f"'{ts}')")
            messages.append(
                {"dispatch_id": dispatch_id, "seq": seq, "class": cls,
                 "author": author, "payload": flow_payload, "ts": ts})
        PLANE.query("INSERT INTO events VALUES " + ",".join(values),
                    database=DB_NAME)
        names = [_outbox_put(f"kb.event.{dispatch_id}", m) for m in messages]
    # Reverse-dial delivery rides THIS publish: the link consumes
    # kb.event.> through its JetStream pull subscription and forwards
    # each message to the peer, acking after the socket write (owner
    # correction, 2026-12-22 19:56 — JetStream is the flow; the event
    # stream no longer rides Databend outbox writes). Dedupe key for
    # the peer stays (dispatch_id, seq), §8.2.
    acks = flush_outbox()
    return [{"seq": m["seq"],
             "stream_seq": acks[n].get("seq") if acks.get(n) else None,
             "ts": ts}
            for n, m in zip(names, messages)]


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

