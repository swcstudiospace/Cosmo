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
            f"'{d['dispatch_id']}','{sql_escape(d['correlation_id'])}',"
            f"'{sql_escape(d['idempotency_key'])}','{sql_escape(d['caller'])}',"
            f"'{sql_escape(d['title'])}','{sql_escape(d['tier'])}',"
            f"'{sql_escape(d['reason'])}','{sql_escape(d['board_ref'])}',"
            f"'{d['status']}','{sql_escape(d['stage'])}',"
            f"'{sql_escape(d['claimed_by'])}',{int(d['version'])},"
            f"'{d['created_at']}','{d['updated_at']}',"
            f"'{sql_escape(d['completed_at'])}','{sql_escape(d['summary'])}')")


def persist_dispatch(d):
    PLANE.query(f"DELETE FROM dispatches WHERE dispatch_id='{d['dispatch_id']}'",
                database=DB_NAME)
    PLANE.query(dispatch_to_row(d), database=DB_NAME)
    CACHE[d["dispatch_id"]] = dict(d)


def load_cache():
    rows = PLANE.rows(
        "SELECT dispatch_id, correlation_id, idempotency_key, caller, title, "
        "tier, reason, board_ref, status, stage_name, claimed_by, version, "
        "created_at, updated_at, completed_at, summary FROM dispatches")
    cols = ["dispatch_id", "correlation_id", "idempotency_key", "caller",
            "title", "tier", "reason", "board_ref", "status", "stage",
            "claimed_by", "version", "created_at", "updated_at",
            "completed_at", "summary"]
    for r in rows:
        d = dict(zip(cols, r))
        CACHE[d["dispatch_id"]] = d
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

