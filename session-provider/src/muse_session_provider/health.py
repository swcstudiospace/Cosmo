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


from .runtime import now_iso

PLANE = None  # Ledger adapter — bound by bind_host()
NATS = None   # Flow adapter — bound by bind_host()

PLANE_STATE = {"nats": False, "databend": False, "last_check": None}


def plane_check():
    ok_nats = False
    try:
        NATS.stream_state()
        ok_nats = True
    except Exception as e:  # noqa: BLE001
        PLANE.last_error = f"nats: {e}"
        try:
            NATS.s = None
            NATS.connect()
            NATS.stream_state()
            ok_nats = True
        except Exception as e2:  # noqa: BLE001
            PLANE.last_error = f"nats: {e2}"
    PLANE_STATE["nats"] = ok_nats
    ok_db = PLANE.ok
    if not ok_db:
        try:
            PLANE.ensure()
            ok_db = True
        except Exception as e:  # noqa: BLE001
            PLANE.last_error = f"databend: {e}"
            ok_db = False
    PLANE_STATE["databend"] = ok_db
    PLANE_STATE["last_check"] = now_iso()
    return ok_nats, ok_db

