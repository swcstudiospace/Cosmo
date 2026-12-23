#!/usr/bin/env python3
"""Execution wrapper for generated seats — Seat Contract v1, Waves 2+3.

The ONLY execution path available to a seat, and (F-2/F-4) a
provenance-bearing, sandboxed one: every tool_call pair is HMAC-signed
with the wrapper-held secret (run/host-exec-token, never read by
seat.py), the child runs on an allowlist with a scrubbed environment
(no bridge/DB credentials inherited), no stdin, and a timeout.
Emission is by construction: if the started event cannot be posted —
or signed, or the command is refused — the command does not run.

Usage:
  host_exec.py run --dispatch <id> --seat <seat_id> -- <argv...>

Exit code: the wrapped command's exit code; 70 on any fail-closed
refusal before/without a posted pair (a finished-event delivery
failure after the command ran still returns the command's code —
F-29); 124 on timeout.
Raw stdout/argv are never posted (digests only, PD-4).
"""
import hashlib
import hmac
import json
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from bridge_client import call, host_exec_secret, load_claim_token  # noqa: E402

DEFAULT_ALLOWLIST = (
    "echo,true,false,pwd,ls,touch,sha256sum,md5sum,"
    "rg,grep,wc,date,hostname,uname,id")
# F-7: fixed safe PATH — never the seat-controlled invoking PATH.
SAFE_PATH = "/usr/bin:/bin"
DENY_SUBSTRINGS = ("operator-token", "host-exec-token", "seat-token",
                   "bridge-token", "bridge.env", "dispatch.paused",
                   "host-exec", "operator_token", "run/", "token")


def _path_prefix(p):
    # Root-safe prefix: '/' already ends with os.sep, so '/' + os.sep
    # must not become '//' (F-12).
    return p if p.endswith(os.sep) else p + os.sep


def _path_within(path, root):
    return path == root or path.startswith(_path_prefix(root))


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
    # F-7: allowlist is fixed in-code; the invoking (seat-controlled)
    # environment must not widen it (e.g. adding python3).
    allowed = {a.strip() for a in DEFAULT_ALLOWLIST.split(",")
               if a.strip()}
    joined = " ".join(cmd).lower()
    # F-44: defended dirs are anchored on trusted, non-seat-controlled
    # locations — the uid's real home from the password database
    # (never seat-set $HOME / Path.home()) and this script's own
    # tree — with the env-derived candidates kept only as EXTRA
    # defended dirs. Fake KBRIDGE_* paths can no longer un-defend
    # the real bridge run dir.
    try:
        import pwd as _pwd
        _trusted_home = _pwd.getpwuid(os.getuid()).pw_dir
    except Exception:
        _trusted_home = "/nonexistent"
    _default_run = str(Path(_trusted_home) / "workspace" / "harness"
                       / "kanbanos-bridge" / "run")
    _script_run = str(Path(__file__).resolve().parent.parent / "run")
    _home_run = _default_run
    # F-12: defend every plausible run dir, not only the seat- (or
    # launcher-) supplied KBRIDGE_RUN_DIR: a fake KBRIDGE_RUN_DIR
    # must not un-defend the real bridge home, and the real secret
    # file's directory is defended too.
    _defended = []
    for _cand in (_script_run, os.environ.get("KBRIDGE_RUN_DIR", ""),
                  _home_run, _default_run,
                  str(Path(os.environ.get(
                      "KBRIDGE_HOST_EXEC_SECRET_FILE", "").strip()).parent)
                  if os.environ.get("KBRIDGE_HOST_EXEC_SECRET_FILE", "").strip()
                  else ""):
        if _cand:
            _real = os.path.realpath(os.path.expanduser(_cand))
            if _real not in _defended:
                _defended.append(_real)
    defended_dirs = tuple(_defended)

    def _arg_refuses(arg):
        a = str(arg).lower().strip(" \t'\"`")
        if any(s in a for s in DENY_SUBSTRINGS):
            return True
        # F-11: rg --pre runs an arbitrary preprocessor command.
        if a == "--pre" or a.startswith("--pre="):
            return True
        # F-74: symlink-following flags traverse a planted symlink
        # in an innocuous cwd into a defended run dir, bypassing
        # the explicit-path/cwd realpath checks below.
        _short = a[1:] if a.startswith("-") and not a.startswith("--") \
            and len(a) > 1 else ""
        if a == "--follow" or a.startswith("--follow=") \
                or a == "--dereference" or a.startswith("--dereference") \
                or (tool == "rg" and "L" in _short) \
                or (tool == "grep" and "R" in _short) \
                or (tool == "ls" and "L" in _short):
            return True
        if a in ("-c", "-e", "--exec", "--config", "-p") \
                or a.startswith(("--pythonpath=", "--eval=")):
            return True
        ap = os.path.realpath(os.path.expanduser(str(arg)))
        # Refuse a defended run dir, anything under it, AND any
        # ancestor of it (recursive rg/grep on an ancestor would
        # read run/); root-safe via _path_within (F-12).
        return any(_path_within(ap, d) or _path_within(d, ap)
                   for d in defended_dirs)
    # F-53/F-44: the inherited cwd is an implicit search root for
    # pattern-only rg/grep — refuse when cwd is a defended dir, is
    # inside one, or is an ancestor of one (recursive search would
    # read run/ tokens), even with no explicit path argv.
    _cwd_real = os.path.realpath(os.getcwd())
    _cwd_refused = any(_path_within(_cwd_real, d)
                       or _path_within(d, _cwd_real)
                       for d in defended_dirs)
    if tool not in allowed or any(_arg_refuses(a) for a in cmd[1:]) \
            or "/" in cmd[0] or _cwd_refused:
        print(f"host_exec: command refused by allowlist/denylist: {tool}",
              file=sys.stderr)
        return 70
    import shutil
    resolved = shutil.which(tool, path=SAFE_PATH)
    if not resolved:
        print(f"host_exec: tool not resolvable on PATH: {tool}",
              file=sys.stderr)
        return 70
    cmd = [resolved] + cmd[1:]
    # F-55: same-uid children can read run/ secrets directly, so the
    # denylist cannot separate principals. Fail closed unless the
    # child will run as a distinct uid (root dropping privileges).
    _seat_user_req = os.environ.get("KBRIDGE_HOST_EXEC_USER", "").strip()
    if not _seat_user_req or os.geteuid() != 0:
        print("host_exec: refused — KBRIDGE_HOST_EXEC_USER (distinct "
              "seat uid) unset or wrapper not root; same-uid execution "
              "would expose run/ secrets (F-55)", file=sys.stderr)
        return 70
    try:
        import pwd as _pwd2
        _seat_uid = _pwd2.getpwnam(_seat_user_req).pw_uid
    except Exception:
        print(f"host_exec: refused — unknown seat user "
              f"{_seat_user_req!r} (F-55)", file=sys.stderr)
        return 70
    if _seat_uid == os.geteuid():
        print("host_exec: refused — seat uid equals wrapper uid "
              "(F-55)", file=sys.stderr)
        return 70
    # F-73: the invoking (seat-controlled) env names the seat user,
    # so also refuse the owner of the mode-600 run token files in
    # any candidate run dir — naming the service/token-owner
    # account must not collapse the distinct-seat-uid separation.
    _token_uids = set()
    for _rd in (_script_run, _home_run,
                os.environ.get("KBRIDGE_RUN_DIR", "")):
        if not _rd:
            continue
        for _tn in ("host-exec-token", "bridge-token", "seat-token",
                    "operator-token"):
            try:
                _token_uids.add(os.stat(Path(_rd) / _tn).st_uid)
            except OSError:
                pass
    if _seat_uid in _token_uids:
        print("host_exec: refused — seat uid owns the run token "
              "files (F-73)", file=sys.stderr)
        return 70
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
    child_env = {"PATH": SAFE_PATH,
                 # F-53: fixed HOME — never the seat-process HOME.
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
        proc = subprocess.run(cmd, capture_output=True, env=child_env,
                              stdin=subprocess.DEVNULL, timeout=timeout,
                              cwd=os.getcwd(), **_kw)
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
        # F-29: the command already ran and its stdout/stderr were
        # delivered; return its real exit code, not 70 (which means
        # refusal-before-execution and would mislead the seat).
        print(f"host_exec: WARNING finished event failed ({exc}); "
              f"command exit code was {rc}", file=sys.stderr)
        return rc
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))
