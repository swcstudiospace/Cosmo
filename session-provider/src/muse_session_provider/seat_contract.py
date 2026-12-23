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
    every verb SEAT-CONTRACT.md names. Returns (ok, missing).
    F-6: absent contract files FAIL CLOSED (False) — a minimal/pip
    deployment or a deleted contract refuses seat routes instead
    of silently unguarding them."""
    home = _contract_home()
    gen = home / "tools" / "generate_seat.py"
    contract = home / "contracts" / "SEAT-CONTRACT.md"
    if not contract.exists():
        contract = home / "SEAT-CONTRACT.md"
    if not gen.exists() or not contract.exists():
        # F-46: a pip/minimal install ships SEAT-CONTRACT.md as
        # package data but no tools/generate_seat.py tree; refusing
        # there 503s every seat route forever and makes the package
        # copy dead code. Fall back to the package-local contract —
        # but VERIFY its verbs, so a tampered/short copy still fails
        # closed. An explicit MSEAT_CONTRACT_HOME override is honoured
        # strictly (no package fallback) and stays fail-closed.
        if not os.environ.get("MSEAT_CONTRACT_HOME", "").strip():
            pkg = Path(__file__).resolve().parent / "SEAT-CONTRACT.md"
            if pkg.exists():
                _text = pkg.read_text(errors="replace")
                _missing = [v for v in SEAT_VERBS if v not in _text]
                return (not _missing), _missing
        missing = [n for n, p in (("generate_seat.py", gen),
                                  ("SEAT-CONTRACT.md", contract))
                   if not p.exists()]
        return False, missing
    text = gen.read_text(errors="replace")
    missing = [v for v in SEAT_VERBS if v not in text]
    return (not missing), missing


SEAT_CONTRACT_OK, SEAT_CONTRACT_MISSING = seat_contract_check()


def require_seat_contract():
    # F-6: recheck at call time (files deleted/tampered after import
    # must refuse too), and refresh the module snapshot for readers.
    global SEAT_CONTRACT_OK, SEAT_CONTRACT_MISSING
    ok, missing = seat_contract_check()
    SEAT_CONTRACT_OK, SEAT_CONTRACT_MISSING = ok, missing
    if not ok:
        raise Refusal(
            "SEAT_CONTRACT_MISMATCH",
            "seat contract unavailable or generate_seat.py is "
            "missing contract verbs: " + ", ".join(missing), 503)

