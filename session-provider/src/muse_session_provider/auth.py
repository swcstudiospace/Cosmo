"""Auth (census I-5): token-file loading and principal resolution,
extracted verbatim. TOKENS is loaded at import, as in bridge.py;
token values are never logged and never leave the files."""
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


from .config import RUN
from .runtime import log

TOKEN_FILES = {
    "kanbanos": RUN / "bridge-token",
    "omp": RUN / "omp-token",
    "claude-seat": RUN / "seat-token",
    "operator": RUN / "operator-token",
}


def load_tokens():
    out = {}
    for principal, path in TOKEN_FILES.items():
        try:
            tok = path.read_text().strip()
        except OSError:
            log(f"auth DEGRADED: token file missing for principal "
                f"{principal}: {path} (principal absent until provisioned)")
            continue
        if tok:  # F-1: an empty/misprovisioned file mints no principal
            out[tok] = principal
        else:
            log(f"auth DEGRADED: token file empty for principal "
                f"{principal}: {path}")
    return out


def load_host_exec_secret():
    """Wrapper-held HMAC secret for tool_call provenance (F-2): a
    separate file the seat tools never read; host_exec.py alone
    presents signatures made with it. Empty when unprovisioned —
    callers fail closed."""
    override = os.environ.get("KBRIDGE_HOST_EXEC_SECRET_FILE", "").strip()
    path = Path(override) if override else RUN / "host-exec-token"
    try:
        if path.stat().st_mode & 0o077:
            log(f"host-exec secret file {path} is group/other accessible; "
                "refusing it (must be 600)")
            return ""
        return path.read_text().strip()
    except OSError:
        return ""


TOKENS = load_tokens()


def principal_for(handler):
    # Bearer header only: query-string credentials leak into logs and
    # shell history, so ?token= is deliberately not accepted (F-8).
    auth = handler.headers.get("Authorization", "")
    if auth.startswith("Bearer "):
        tok = auth[7:].strip()
        if not tok:  # F-1: 'Bearer ' with nothing after it is no credential
            return None
        global TOKENS
        TOKENS = load_tokens()  # token rotation without restart
        return TOKENS.get(tok)
    return None

