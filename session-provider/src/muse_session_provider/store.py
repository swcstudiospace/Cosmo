"""Dispatch store (census I-4): the single CACHE + STORE_LOCK, persist /
load / sync_payload, and the kill switch. Singleton identity is the
contract (R-2): the launcher imports these objects from here and
never redefines them. PLANE is bound by bind_host()."""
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
from .ledger import sql_escape
from .runtime import log, now_iso

PLANE = None  # Ledger adapter — bound by bind_host()

STORE_LOCK = threading.RLock()


CACHE = {}  # dispatch_id -> record dict (rebuilt from Databend at boot)


def kill_switch_engaged():
    return (RUN / "DISPATCH.PAUSED").exists()


def dispatch_to_row(d):
    return ("INSERT INTO dispatches VALUES ("
            f"'{sql_escape(d['dispatch_id'])}','{sql_escape(d['correlation_id'])}',"
            f"'{sql_escape(d['idempotency_key'])}','{sql_escape(d['caller'])}',"
            f"'{sql_escape(d['title'])}','{sql_escape(d['tier'])}',"
            f"'{sql_escape(d['reason'])}','{sql_escape(d['board_ref'])}',"
            f"'{sql_escape(d['status'])}','{sql_escape(d['stage'])}',"
            f"'{sql_escape(d['claimed_by'])}',{int(d['version'])},"
            f"'{sql_escape(d['created_at'])}','{sql_escape(d['updated_at'])}',"
            f"'{sql_escape(d['completed_at'])}','{sql_escape(d['summary'])}')")


# Dispatches holding a row whose rollback failed; cleared before the next
# write of that version.
_ROLLBACK_PENDING = set()


def delete_rows(dispatch_id, where="TRUE"):
    PLANE.query(
        "DELETE FROM dispatches WHERE "
        f"dispatch_id='{sql_escape(dispatch_id)}' AND {where}",
        database=DB_NAME)


def persist_dispatch(d, emit=None):
    """Commit d's new version: the row first, then `emit()` (its events,
    one atomic write). If either fails the row is removed again, so no
    event or publish ever describes a state that did not commit. Caller
    holds STORE_LOCK."""
    dispatch_id, version = d["dispatch_id"], int(d["version"])
    if dispatch_id in _ROLLBACK_PENDING:
        delete_rows(dispatch_id, f"version>={version}")
        _ROLLBACK_PENDING.discard(dispatch_id)
    # Older versions are dropped last: a failure in between leaves a
    # stale extra row (load_cache takes the highest version), never a
    # missing dispatch.
    try:
        PLANE.query(dispatch_to_row(d), database=DB_NAME)
        if emit:
            emit()
    except Exception:
        try:
            delete_rows(dispatch_id, f"version={version}")
        except Exception as e:  # noqa: BLE001 — the first error is raised
            _ROLLBACK_PENDING.add(dispatch_id)
            log(f"dispatch row rollback failed for {dispatch_id}: {e}")
        raise
    CACHE[dispatch_id] = dict(d)
    try:
        delete_rows(dispatch_id, f"version<{version}")
    except Exception as e:  # noqa: BLE001 — the new row is committed
        log(f"stale dispatch row cleanup failed: {e}")


def load_cache():
    rows = PLANE.rows(
        "SELECT dispatch_id, correlation_id, idempotency_key, caller, title, "
        "tier, reason, board_ref, status, stage_name, claimed_by, version, "
        "created_at, updated_at, completed_at, summary FROM dispatches "
        "ORDER BY version ASC")
    cols = ["dispatch_id", "correlation_id", "idempotency_key", "caller",
            "title", "tier", "reason", "board_ref", "status", "stage",
            "claimed_by", "version", "created_at", "updated_at",
            "completed_at", "summary"]
    for r in rows:
        d = dict(zip(cols, r))
        CACHE[d["dispatch_id"]] = d
    # F-5: stats/summary_xml have no dispatches columns; recover them
    # from the terminal dispatch.stats event (emitted by _complete
    # before the final transition) so a restart does not lose them.
    try:
        srows = PLANE.rows(
            "SELECT dispatch_id, payload FROM events "
            "WHERE event_class='dispatch.stats' ORDER BY seq ASC")
        for did, payload_s in srows or []:
            if did in CACHE:
                try:
                    p = json.loads(payload_s)
                except (ValueError, TypeError):
                    continue
                CACHE[did]["stats"] = p
                if p.get("summary_xml") is not None:
                    CACHE[did]["summary_xml"] = p["summary_xml"]
    except Exception:  # noqa: BLE001
        pass
    return len(rows)


def sync_payload():
    """The bridge-owned state-sync snapshot (OWNERSHIP row 14): every
    dispatch with its version counter. Served at GET /sync and pushed as
    the link.sync frame whenever the reverse-dial link rises, so the peer
    can detect divergence from version counters — never auto-merged."""
    rank = {"high": 0, "normal": 1, "low": 2}
    def sort_key(x):
        # /sync ordering honours priority (feature 28): QUEUED
        # dispatches first, by priority class then age; the rest by
        # age. Priority is read from the in-memory record (claim
        # paths fall back to the intent event after a restart).
        if x["status"] == "QUEUED":
            return (0, rank.get(x.get("priority") or "normal", 1),
                    x["created_at"])
        return (1, 0, x["created_at"])
    items = [{"dispatch_id": d["dispatch_id"], "status": d["status"],
              "stage": d["stage"], "version": int(d["version"]),
              "updated_at": d["updated_at"], "tier": d["tier"],
              "priority": d.get("priority") or "normal",
              "claimed_by": d["claimed_by"]}
             for d in sorted(CACHE.values(), key=sort_key)]
    return {"generated_at": now_iso(), "owner": "bridge", "dispatches": items}

