#!/usr/bin/env python3
"""Shared HTTP client for kanbanos-bridge tools. Token files are read by
this module; token values are never printed or passed on a command line."""
import json
import os
import re
import urllib.request
import urllib.error
from pathlib import Path

BASE = Path(os.environ.get("KBRIDGE_HOME", Path.home() / "workspace" / "harness" / "kanbanos-bridge"))
URL = os.environ.get("KBRIDGE_URL", "http://127.0.0.1:18743")
TOKEN_FILES = {"kanbanos": "bridge-token", "seat": "seat-token", "operator": "operator-token"}


def token_for(role):
    # F-25: honour KBRIDGE_RUN_DIR like _run_dir()/the server do.
    return (_run_dir() / TOKEN_FILES[role]).read_text().strip()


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
    # F-63: validate parent — a pre-planted symlink/foreign/writable
    # seat-claims dir must not redirect claim secrets.
    import stat as _stat
    if p.parent.is_symlink():
        raise RuntimeError("seat-claims dir is a symlink; refusing to write claim token")
    p.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    _st = p.parent.lstat()
    if _stat.S_ISLNK(_st.st_mode) or not _stat.S_ISDIR(_st.st_mode) \
            or _st.st_uid != os.geteuid():
        raise RuntimeError("seat-claims dir is not a dir owned by this uid; refusing")
    if _st.st_mode & 0o077:
        # F-79: a pre-existing dir (older version/operator setup)
        # keeps its mode under mkdir(exist_ok) — tighten an
        # owned dir to 0o700 instead of stranding a CLAIMED
        # dispatch whose token cannot be saved.
        try:
            os.chmod(p.parent, 0o700)
        except OSError:
            pass
        _st = p.parent.lstat()
        if _st.st_mode & 0o077:
            raise RuntimeError("seat-claims dir is not a 0o700 dir owned by this uid; refusing")
    tmp = p.with_name(p.name + f".tmp{os.getpid()}")
    if tmp.is_symlink():
        raise RuntimeError("claim-token tmp path is a symlink; refusing")
    # F-24: O_EXCL (+O_NOFOLLOW where available) — a pre-planted
    # symlink/file at the predictable tmp path must fail, never be
    # followed/truncated, instead of leaking the claim secret.
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL
                 | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        os.write(fd, (tok + "\n").encode())
    finally:
        os.close(fd)
    try:
        os.replace(tmp, p)
    except BaseException:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise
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


def host_exec_secret():
    """F-2/F-45: the wrapper-held HMAC secret (host_exec.py only).
    The secret-file env override is seat-controlled and is IGNORED
    here, exactly as the docstring always claimed; the path is the
    run dir's host-exec-token, and a group/other-accessible file is
    refused (mode 600), mirroring server-side load_host_exec_secret."""
    path = _run_dir() / "host-exec-token"
    try:
        if path.stat().st_mode & 0o077:
            return ""
        return path.read_text().strip()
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
