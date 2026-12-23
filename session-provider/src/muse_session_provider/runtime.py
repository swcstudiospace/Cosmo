"""Runtime primitives for the Muse session provider (census I-10):
Refusal, now_iso, log, log_event, ID_RE. Extracted verbatim from
bridge.py (Wave 2, Session Provider into the Omega-Prime repo)."""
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


from .config import AEDT, LOGS

ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")


def now_iso():
    return datetime.now(AEDT).isoformat(timespec="seconds")


def log(msg):
    line = f"{now_iso()} kanbanos-bridge: {msg}"
    try:
        with open(LOGS / "bridge.log", "a") as f:
            f.write(line + "\n")
    except OSError:
        pass
    print(line, flush=True)


EVENTS_LOG = LOGS / "events.jsonl"


_SHUTDOWN = threading.Event()


def log_event(event, **fields):
    """One structured JSON line per notable occurrence (feature 35),
    appended to logs/events.jsonl alongside the human log."""
    try:
        LOGS.mkdir(parents=True, exist_ok=True)
        rec = {"ts": now_iso(), "event": event, **fields}
        with open(EVENTS_LOG, "a") as f:
            f.write(json.dumps(rec) + "\n")
    except OSError:
        pass
    log(f"event {event} "
        + " ".join(f"{k}={v}" for k, v in fields.items()))


class Refusal(Exception):
    def __init__(self, code, detail, http=403):
        super().__init__(detail)
        self.code = code
        self.detail = detail
        self.http = http

