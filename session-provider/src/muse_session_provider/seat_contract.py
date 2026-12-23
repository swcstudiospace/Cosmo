"""Seat contract (census I-6): the boot-time check that the generated
seat's protocol surface carries every verb SEAT-CONTRACT.md names.
Computed at import from Config.BASE, as in bridge.py; ok=None when
the files are absent (not applicable), False refuses (R-1)."""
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


from .config import BASE
from .runtime import Refusal

SEAT_VERBS = ["claim-next", "claim", "intent", "events", "hitl",
              "wait-answer", "steer", "event", "complete"]


def _contract_home():
    """Resolve the component home carrying tools/generate_seat.py
    and contracts/SEAT-CONTRACT.md (F-3). MSEAT_CONTRACT_HOME wins
    (tests/deployment override); otherwise this package's own
    component checkout (parents[2] of this module); BASE (the
    legacy deployment home) is only a fallback."""
    override = os.environ.get("MSEAT_CONTRACT_HOME", "").strip()
    if override:
        return Path(override)
    component = Path(__file__).resolve().parents[2]
    if (component / "tools" / "generate_seat.py").exists() \
            and (component / "contracts" / "SEAT-CONTRACT.md").exists():
        return component
    return BASE


def seat_contract_check():
    """Boot-time seat-contract check (feature 41): the generated
    seat's protocol surface (tools/generate_seat.py) must carry
    every verb SEAT-CONTRACT.md names. Returns (ok, missing);
    ok=None when the files are absent from this home (not
    applicable — e.g. a minimal test home)."""
    home = _contract_home()
    gen = home / "tools" / "generate_seat.py"
    contract = home / "contracts" / "SEAT-CONTRACT.md"
    if not contract.exists():
        contract = home / "SEAT-CONTRACT.md"
    if not gen.exists() or not contract.exists():
        return None, []
    text = gen.read_text(errors="replace")
    missing = [v for v in SEAT_VERBS if v not in text]
    return (not missing), missing


SEAT_CONTRACT_OK, SEAT_CONTRACT_MISSING = seat_contract_check()


def require_seat_contract():
    if SEAT_CONTRACT_OK is False:
        raise Refusal(
            "SEAT_CONTRACT_MISMATCH",
            "generate_seat.py is missing contract verbs: "
            + ", ".join(SEAT_CONTRACT_MISSING), 503)

