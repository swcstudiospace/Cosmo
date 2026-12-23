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

TOKEN_FILES = {
    "kanbanos": RUN / "bridge-token",
    "claude-seat": RUN / "seat-token",
    "operator": RUN / "operator-token",
}


def load_tokens():
    out = {}
    for principal, path in TOKEN_FILES.items():
        try:
            out[path.read_text().strip()] = principal
        except OSError:
            pass
    return out


TOKENS = load_tokens()


def principal_for(handler):
    # Bearer header only: query-string credentials leak into logs and
    # shell history, so ?token= is deliberately not accepted (F-8).
    auth = handler.headers.get("Authorization", "")
    if auth.startswith("Bearer "):
        return TOKENS.get(auth[7:].strip())
    return None

