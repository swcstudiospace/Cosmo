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
        # F-56: no package-local fallback — verb substrings in a
        # static .md copy do not prove a live generator surface.
        # Absent generator/contract always fails closed.
        missing = [n for n, p in (("generate_seat.py", gen),
                                  ("SEAT-CONTRACT.md", contract))
                   if not p.exists()]
        return False, missing
    # F-80: actually parse both surfaces — the contract's §4
    # protocol block (its parenthesised verb list must name
    # exactly SEAT_VERBS) and the generator's PROTOCOL literal
    # (AST-extracted, so a verb surviving only in a comment or
    # docstring does not count).
    import ast as _ast
    contract_text = contract.read_text(errors="replace")
    _cm = re.search(r"--- BEGIN SEAT PROTOCOL \(v1\) ---.*?"
                    r"--- END SEAT PROTOCOL \(v1\) ---",
                    contract_text, re.S)
    if not _cm:
        return False, list(SEAT_VERBS)
    contract_block = _cm.group(0)
    contract_verbs = []
    for _g in re.findall(r"\(([^()]*)\)", contract_block, re.S):
        _toks = [t.strip() for t in _g.replace("\n", " ").split("/")
                 if t.strip()]
        if _toks and all(re.fullmatch(r"[a-z][a-z-]*", t) for t in _toks) \
                and ("claim-next" in _toks or len(_toks) >= 3):
            contract_verbs = _toks
            break
    try:
        _tree = _ast.parse(gen.read_text(errors="replace"))
        protocol_text = None
        for _node in _tree.body:
            if isinstance(_node, _ast.Assign) \
                    and any(isinstance(t, _ast.Name) and t.id == "PROTOCOL"
                            for t in _node.targets) \
                    and isinstance(_node.value, _ast.Constant) \
                    and isinstance(_node.value.value, str):
                protocol_text = _node.value.value
                break
    except Exception:  # noqa: BLE001 — unparseable generator fails closed
        protocol_text = None
    if protocol_text is None:
        return False, list(SEAT_VERBS)
    missing = [v for v in SEAT_VERBS if v not in contract_verbs]
    missing += [v for v in contract_verbs if v not in SEAT_VERBS]
    for v in SEAT_VERBS:
        if v not in missing and not re.search(
                r'(?<![A-Za-z0-9_-])' + re.escape(v) + r'(?![A-Za-z0-9_-])',
                protocol_text):
            missing.append(v)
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

