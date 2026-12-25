#!/usr/bin/env python3
"""Shared HTTP client for kanbanos-bridge tools. Token files are read by
this module; token values are never printed or passed on a command line."""
import json
import os
import pwd
import re
import urllib.request
import urllib.error
from pathlib import Path

BASE = Path(os.environ.get("KBRIDGE_HOME", Path.home() / "workspace" / "harness" / "kanbanos-bridge"))
URL = os.environ.get("KBRIDGE_URL", "http://127.0.0.1:18743")
TOKEN_FILES = {"kanbanos": "bridge-token", "seat": "seat-token", "operator": "operator-token"}
# Where these tools are installed: <bridge home>/tools.
INSTALL_BASE = Path(__file__).resolve().parent.parent


def token_for(role):
    return (BASE / "run" / TOKEN_FILES[role]).read_text().strip()


def _run_dir():
    return Path(os.environ.get("KBRIDGE_RUN_DIR", str(BASE / "run")))


def claim_token_path(dispatch_id):
    safe = re.sub(r"[^A-Za-z0-9_-]", "_", dispatch_id)
    return _run_dir() / "seat-claims" / (safe + ".token")


def save_claim_token(dispatch_id, tok):
    """F-3/F-14: persist the per-claim secret atomically at mode 600
    (tmp file opened O_CREAT|O_EXCL 600, then os.replace) for seat.py /
    host_exec.py; never printed."""
    p = claim_token_path(dispatch_id)
    p.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = p.with_name(p.name + f".tmp{os.getpid()}")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, (tok + "\n").encode())
    finally:
        os.close(fd)
    os.replace(tmp, p)
    try:
        p.chmod(0o600)
    except OSError:
        pass


def delete_claim_token(dispatch_id):
    try:
        claim_token_path(dispatch_id).unlink()
    except OSError:
        pass


def load_claim_token(dispatch_id):
    try:
        return claim_token_path(dispatch_id).read_text().strip()
    except OSError:
        return ""


def _env_file(path):
    """A systemd EnvironmentFile read as data; {} when unreadable."""
    try:
        text = path.read_text(errors="replace")
    except OSError:
        return {}
    out = {}
    for line in text.splitlines():
        key, sep, value = line.strip().partition("=")
        if sep:
            if len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            out[key] = value
    return out


def provider_run_dirs():
    """Every run/ directory the provider can be using, preferred first:
    what bridge.env configures, then the default, for the install these
    tools sit in and for the account's passwd home. Never taken from this
    process's environment, which the seat controls."""
    account_home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    out = []
    for base in (INSTALL_BASE,
                 account_home / "workspace" / "harness" / "kanbanos-bridge"):
        env = _env_file(base / "run" / "bridge.env")
        if env.get("KBRIDGE_RUN_DIR"):
            out.append(base / env["KBRIDGE_RUN_DIR"])
        elif env.get("KBRIDGE_HOME"):
            out.append(base / env["KBRIDGE_HOME"] / "run")
        out.append(base / "run")
    return out


def host_exec_secret_path():
    dirs = provider_run_dirs()
    return next((d for d in dirs if (d / "host-exec-token").is_file()),
                dirs[0]) / "host-exec-token"


def host_exec_secret():
    """F-2: the wrapper-held HMAC secret (host_exec.py only)."""
    try:
        return host_exec_secret_path().read_text().strip()
    except OSError:
        return ""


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
