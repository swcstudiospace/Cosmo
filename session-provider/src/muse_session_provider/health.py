"""Plane health (census §6 health.py): PLANE_STATE + plane_check,
extracted verbatim. PLANE/NATS are the bound adapters."""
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


from .events import flush_outbox
from .runtime import now_iso

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()

PLANE_STATE = {"nats": False, "databend": False, "last_check": None}


def _set_last_error(msg):
    try:
        PLANE.last_error = msg
    except Exception:  # noqa: BLE001
        pass


def plane_check():
    # Protocol-conforming adapters need only query/rows/ensure (Ledger)
    # and js_publish/stream_state (Flow): every richer attribute
    # (ok/last_error/connect/s) is probed with getattr, never required.
    ok_nats = False
    if NATS is None:
        _set_last_error("nats: flow adapter not bound")
    else:
        try:
            NATS.stream_state()
            ok_nats = True
        except Exception as e:  # noqa: BLE001
            _set_last_error(f"nats: {e}")
            try:
                if hasattr(NATS, "connect"):
                    try:
                        NATS.s = None
                    except Exception:  # noqa: BLE001
                        pass
                    NATS.connect()
                    NATS.stream_state()
                    ok_nats = True
            except Exception as e2:  # noqa: BLE001
                _set_last_error(f"nats: {e2}")
    PLANE_STATE["nats"] = ok_nats
    if ok_nats:
        flush_outbox()
    if PLANE is None:
        _set_last_error("databend: ledger adapter not bound")
        ok_db = False
    else:
        ok_db = bool(getattr(PLANE, "ok", True))
        if not ok_db and hasattr(PLANE, "ensure"):
            try:
                PLANE.ensure()
                ok_db = True
            except Exception as e:  # noqa: BLE001
                _set_last_error(f"databend: {e}")
                ok_db = False
    PLANE_STATE["databend"] = ok_db
    try:
        from .auth import load_tokens
        PLANE_STATE["auth"] = bool(load_tokens())
    except Exception:  # noqa: BLE001
        PLANE_STATE["auth"] = False
    PLANE_STATE["last_check"] = now_iso()
    return ok_nats, ok_db

