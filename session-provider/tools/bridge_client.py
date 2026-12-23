#!/usr/bin/env python3
"""Shared HTTP client for kanbanos-bridge tools. Token files are read by
this module; token values are never printed or passed on a command line."""
import json
import os
import urllib.request
import urllib.error
from pathlib import Path

BASE = Path(os.environ.get("KBRIDGE_HOME", Path.home() / "workspace" / "harness" / "kanbanos-bridge"))
URL = os.environ.get("KBRIDGE_URL", "http://127.0.0.1:18743")
TOKEN_FILES = {"kanbanos": "bridge-token", "seat": "seat-token", "operator": "operator-token"}


def token_for(role):
    return (BASE / "run" / TOKEN_FILES[role]).read_text().strip()


def call(method, path, role=None, body=None, token=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(URL + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    tok = token or (token_for(role) if role else None)
    if tok:
        req.add_header("Authorization", "Bearer " + tok)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, {"raw": raw}
