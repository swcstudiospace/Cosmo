#!/usr/bin/env python3
"""Execution wrapper for generated seats — Seat Contract v1, Waves 2+3.

The ONLY execution path available to a seat. Every command a seat runs
for its dispatch's work goes through this wrapper, and the wrapper —
not the seat — emits the tool_call events to the bridge event stream:

    tool_call {phase: started,  tool, argc, argv_sha256}
    ... command runs, output inherited by the seat ...
    tool_call {phase: finished, tool, exit_code, duration_ms,
               stdout_sha256, stdout_bytes}

Emission is by construction: if the started event cannot be posted,
the command does not run (fail-closed). The seat cannot opt out, and
the pair brackets the real execution, so a work step with no tool_call
pair on the stream is work that bypassed the execution path.

Usage:
  host_exec.py run --dispatch <id> --seat <seat_id> -- <argv...>

Exit code: the wrapped command's exit code. Exit 70 if the started
event could not be emitted (command not run) or the finished event
could not be posted (command ran; its exit code is printed to stderr).
Raw stdout/argv are never posted to the stream (PD-4: digests only).
"""
import hashlib
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from bridge_client import call  # noqa: E402


def emit(dispatch_id, seat_id, payload):
    status, _ = call("POST", f"/dispatch/{dispatch_id}/events",
                     role="seat",
                     body={"seat_id": seat_id, "class": "tool_call",
                           "via": "host_exec",
                           "payload": payload})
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
    argv_digest = hashlib.sha256(
        json.dumps(cmd).encode()).hexdigest()

    started = {"phase": "started", "tool": tool, "argc": len(cmd),
               "argv_sha256": argv_digest, "via": "host_exec"}
    try:
        status = emit(dispatch_id, seat_id, started)
    except Exception as exc:  # bridge unreachable: no emission, no run
        print(f"host_exec: started event failed ({exc}); "
              "command NOT run (fail-closed)", file=sys.stderr)
        return 70
    if not 200 <= status < 300:
        print(f"host_exec: started event refused (HTTP {status}); "
              "command NOT run (fail-closed)", file=sys.stderr)
        return 70

    t0 = time.monotonic()
    proc = subprocess.run(cmd, capture_output=True)
    duration_ms = int((time.monotonic() - t0) * 1000)
    sys.stdout.write(proc.stdout.decode(errors="replace"))
    sys.stdout.flush()
    sys.stderr.write(proc.stderr.decode(errors="replace"))
    sys.stderr.flush()

    finished = {"phase": "finished", "tool": tool,
                "exit_code": proc.returncode, "duration_ms": duration_ms,
                "stdout_sha256": hashlib.sha256(proc.stdout).hexdigest(),
                "stdout_bytes": len(proc.stdout), "via": "host_exec"}
    try:
        status = emit(dispatch_id, seat_id, finished)
        if not 200 <= status < 300:
            raise RuntimeError(f"HTTP {status}")
    except Exception as exc:
        print(f"host_exec: WARNING finished event failed ({exc}); "
              f"command exit code was {proc.returncode}", file=sys.stderr)
        return 70
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv))
