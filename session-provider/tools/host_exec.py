#!/usr/bin/env python3
"""Execution wrapper for generated seats — Seat Contract v1, Waves 2+3.

The ONLY execution path available to a seat, and (F-2/F-4) a
provenance-bearing, sandboxed one: every tool_call pair is HMAC-signed
with the wrapper-held secret (run/host-exec-token, never read by
seat.py), the child runs on a fixed allowlist inside a bubblewrap
sandbox (system directories and the caller's working directory
read-only, a private empty /tmp, no run/ directory, no network) with a
scrubbed environment, no stdin, and a timeout. Without bwrap, or while
a file under run/ has a second hard link, nothing runs.
Emission is by construction: if the started event cannot be posted —
or signed, or the command is refused — the command does not run.

Usage:
  host_exec.py run --dispatch <id> --seat <seat_id> -- <argv...>

Exit code: the wrapped command's exit code; 70 on any fail-closed
refusal before/without a posted pair; 124 on timeout.
Raw stdout/argv are never posted (digests only, PD-4).
"""
import hashlib
import hmac
import json
import os
import pwd
import shutil
import stat
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from bridge_client import (BASE, _run_dir, call,  # noqa: E402
                           host_exec_secret, load_claim_token,
                           provider_run_dirs)

ALLOWLIST = frozenset((
    "echo", "true", "false", "pwd", "ls", "touch", "sha256sum", "md5sum",
    "rg", "grep", "wc", "date", "hostname", "uname", "id"))
# Fixed lookup paths: the caller's PATH never picks the binary.
TOOL_PATH = "/usr/local/bin:/usr/bin:/bin"
BWRAP_PATH = "/usr/bin:/bin"
# Flags that make an allowlisted tool execute another program.
EXEC_FLAGS = ("--pre", "--hostname-bin")
SYSTEM_PATHS = (
    "/usr", "/bin", "/sbin", "/lib", "/lib64", "/etc/alternatives",
    "/etc/ld.so.cache", "/etc/passwd", "/etc/group", "/etc/hosts",
    "/etc/localtime", "/etc/nsswitch.conf")
DENY_SUBSTRINGS = ("operator-token", "host-exec-token", "seat-token",
                   "bridge-token", "bridge.env", "dispatch.paused",
                   "host-exec", "operator_token", "run/", "token")


def _sign(secret, canon):
    return hmac.new(secret.encode(), canon.encode(),
                    hashlib.sha256).hexdigest()


def emit(dispatch_id, seat_id, payload, signature, claim_token):
    body = {"seat_id": seat_id, "class": "tool_call", "via": "host_exec",
            "payload": payload, "host_exec_signature": signature}
    if claim_token:
        body["claim_token"] = claim_token
    status, _ = call("POST", f"/dispatch/{dispatch_id}/events",
                     role="seat", body=body)
    return status


def masked_dirs():
    """The run/ directories holding tokens, hidden inside the sandbox:
    the provider's, plus the ones this environment keeps claim and seat
    tokens in (which can only add masks)."""
    return sorted(p for p in {
        d.resolve()
        for d in (*provider_run_dirs(), _run_dir(), BASE / "run")
    } if p.is_dir())


def hard_linked_secret():
    """A file under run/ with a second hard link, or None. The sandbox
    masks paths, so another name for the same inode would expose it."""
    for d in masked_dirs():
        for p in d.rglob("*"):
            try:
                st = p.lstat()
            except OSError:
                continue  # removed while scanning
            if stat.S_ISREG(st.st_mode) and st.st_nlink > 1:
                return p
    return None


def sandbox_argv(bwrap, cwd):
    """The bwrap prefix for a command run from cwd, or None when cwd
    would expose a home directory (cwd is that home or above it)."""
    cwd = Path(cwd).resolve()
    account_home = Path(pwd.getpwuid(os.getuid()).pw_dir)
    for home in (account_home, Path(os.environ.get("HOME", account_home))):
        if home.resolve().is_relative_to(cwd):
            return None
    out = [bwrap, "--die-with-parent", "--new-session", "--unshare-all",
           "--cap-drop", "ALL"]
    for p in SYSTEM_PATHS:
        out += ["--ro-bind-try", p, p]
    out += ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"]
    # Binding /tmp itself would expose every other process's temp files.
    if cwd != Path("/tmp"):
        out += ["--ro-bind", str(cwd), str(cwd)]
    # Mounted last so they hide the token directories even when cwd
    # contains them (symlinks resolve inside the sandbox).
    for p in masked_dirs():
        out += ["--tmpfs", str(p)]
    return out + ["--chdir", str(cwd), "--"]


def main(argv):
    if len(argv) < 2 or argv[1] != "run":
        print(__doc__)
        return 2
    args = argv[2:]
    dispatch_id = seat_id = None
    while args and args[0] != "--":
        if args[0] == "--dispatch":
            dispatch_id = args[1]
        elif args[0] == "--seat":
            seat_id = args[1]
        else:
            print(f"unknown flag: {args[0]}", file=sys.stderr)
            return 2
        args = args[2:]
    if not dispatch_id or not seat_id or len(args) < 2:
        print("usage: host_exec.py run --dispatch <id> --seat <seat_id> "
              "-- <argv...>", file=sys.stderr)
        return 2
    cmd = args[1:]
    tool = Path(cmd[0]).name
    try:
        # The token directories to mask are found through the passwd home.
        pwd.getpwuid(os.getuid())
    except KeyError:
        print("host_exec: this uid has no passwd entry; command NOT run "
              "(fail-closed)", file=sys.stderr)
        return 70
    run_dirs = [str(d) for d in masked_dirs()]
    def _arg_refuses(arg):
        a = str(arg).lower().strip(" \t'\"`")
        if any(s in a for s in DENY_SUBSTRINGS):
            return True
        if a in ("-c", "-e", "--exec", "--config", "-p") \
                or a.startswith(("--pythonpath=", "--eval=")) \
                or a.split("=", 1)[0] in EXEC_FLAGS:
            return True
        ap = os.path.abspath(os.path.expanduser(str(arg)))
        return any(ap == d or ap.startswith(d + os.sep) for d in run_dirs)
    if tool not in ALLOWLIST or any(_arg_refuses(a) for a in cmd[1:]):
        print(f"host_exec: command refused by allowlist/denylist: {tool}",
              file=sys.stderr)
        return 70
    resolved = shutil.which(tool, path=TOOL_PATH)
    if not resolved:
        print(f"host_exec: tool not resolvable on PATH: {tool}",
              file=sys.stderr)
        return 70
    if hard_linked_secret():
        print("host_exec: a file under run/ has extra hard links; command "
              "NOT run (fail-closed)", file=sys.stderr)
        return 70
    bwrap = shutil.which("bwrap", path=BWRAP_PATH)
    if not bwrap:
        print("host_exec: bwrap (bubblewrap) not installed; command NOT run "
              "(fail-closed)", file=sys.stderr)
        return 70
    sandbox = sandbox_argv(bwrap, os.getcwd())
    if sandbox is None:
        print("host_exec: working directory would expose a home directory; "
              "run from a workspace directory", file=sys.stderr)
        return 70
    cmd = [resolved] + cmd[1:]
    secret = host_exec_secret()
    if not secret:
        print("host_exec: wrapper secret unavailable; command NOT run "
              "(fail-closed)", file=sys.stderr)
        return 70
    claim_token = load_claim_token(dispatch_id)
    argv_digest = hashlib.sha256(json.dumps(cmd).encode()).hexdigest()
    started = {"phase": "started", "tool": tool, "argc": len(cmd),
               "argv_sha256": argv_digest, "via": "host_exec"}
    canon = (f"{dispatch_id}|{seat_id}|started|{tool}|{len(cmd)}|"
             f"{argv_digest}")
    try:
        status = emit(dispatch_id, seat_id, started,
                      _sign(secret, canon), claim_token)
    except Exception as exc:
        print(f"host_exec: started event failed ({exc}); "
              "command NOT run (fail-closed)", file=sys.stderr)
        return 70
    if not 200 <= status < 300:
        print(f"host_exec: started event refused (HTTP {status}); "
              "command NOT run (fail-closed)", file=sys.stderr)
        return 70
    child_env = {"PATH": TOOL_PATH,
                 "HOME": "/tmp",
                 "LANG": os.environ.get("LANG", "C.UTF-8"),
                 "TMPDIR": "/tmp"}
    try:
        timeout = float(os.environ.get("KBRIDGE_HOST_EXEC_TIMEOUT_S",
                                       "600"))
    except ValueError:
        timeout = 600.0
    t0 = time.monotonic()
    try:
        _kw = {}
        _seat_user = os.environ.get("KBRIDGE_HOST_EXEC_USER", "").strip()
        if _seat_user and os.geteuid() == 0:
            _kw["user"] = _seat_user
        proc = subprocess.run(sandbox + cmd, capture_output=True,
                              env=child_env, stdin=subprocess.DEVNULL,
                              timeout=timeout, **_kw)
        rc, out_b, err_b = proc.returncode, proc.stdout, proc.stderr
    except subprocess.TimeoutExpired as exc:
        rc, out_b, err_b = 124, exc.stdout or b"", b"host_exec: timeout\n"
    duration_ms = int((time.monotonic() - t0) * 1000)
    sys.stdout.write(out_b.decode(errors="replace"))
    sys.stdout.flush()
    sys.stderr.write(err_b.decode(errors="replace"))
    sys.stderr.flush()
    stdout_sha = hashlib.sha256(out_b).hexdigest()
    finished = {"phase": "finished", "tool": tool,
                "exit_code": rc, "duration_ms": duration_ms,
                "stdout_sha256": stdout_sha,
                "stdout_bytes": len(out_b), "via": "host_exec"}
    canon = (f"{dispatch_id}|{seat_id}|finished|{tool}|{rc}|"
             f"{duration_ms}|{stdout_sha}")
    try:
        status = emit(dispatch_id, seat_id, finished,
                      _sign(secret, canon), claim_token)
        if not 200 <= status < 300:
            raise RuntimeError(f"HTTP {status}")
    except Exception as exc:
        print(f"host_exec: WARNING finished event failed ({exc}); "
              f"command exit code was {rc}", file=sys.stderr)
        return 70
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
