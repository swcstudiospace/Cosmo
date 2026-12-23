#!/usr/bin/env python3
"""Bus-emission-by-construction proof — Seat Contract v1, Wave 3.

Drives one QUEUED machinery-test dispatch through the seat lifecycle
exactly as a generated seat would, and asserts:

  1. the seat claims the dispatch (seat.py claim);
  2. a non-claimant seat_id is refused event writes (CLAIMANT_MISMATCH);
  3. host_exec runs a real command and the bridge event stream gains a
     tool_call started/finished pair authored by the wrapper
     (via=host_exec) — the seat never posts a tool_call event itself;
  4. the finished event's stdout digest matches the command's real
     stdout, and its exit_code matches the wrapper's exit code;
  5. fail-closed: host_exec with a non-claimant seat_id cannot emit the
     started event, so its command never runs (exit 70, no side effect);
  6. the seat completes the dispatch exactly once.

Usage: python3 tests/seat_emission_test.py <queued_dispatch_id> <seat_id>
Exit 0 = all pass.
"""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from bridge_client import call  # noqa: E402

RESULTS = []


def check(name, ok):
    RESULTS.append((name, ok))
    print(("PASS" if ok else "FAIL"), name)


def seat_cli(*args):
    return subprocess.run([sys.executable, str(ROOT / "tools" / "seat.py"),
                           *args], capture_output=True, text=True)


def events(dispatch_id):
    _, obj = call("GET", f"/dispatch/{dispatch_id}/events?limit=200",
                  role="seat")
    return obj["events"]


def main():
    dispatch_id, seat_id = sys.argv[1], sys.argv[2]

    p = seat_cli("claim", dispatch_id, seat_id)
    check("seat claims the dispatch", p.returncode == 0 and
          '"outcome": "ok"' in p.stdout)

    status, obj = call("POST", f"/dispatch/{dispatch_id}/events",
                       role="seat",
                       body={"seat_id": "seat-intruder",
                             "class": "session.event",
                             "payload": {"note": "intruder"}})
    check("non-claimant event write refused (GATE_REFUSAL)",
          status == 403 and obj.get("error_code") == "GATE_REFUSAL"
          and "claiming seat" in obj.get("detail", ""))

    marker = Path("/tmp/host_exec_failclosed_marker")
    if marker.exists():
        marker.unlink()
    p = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "host_exec.py"), "run",
         "--dispatch", dispatch_id, "--seat", "seat-intruder", "--",
         "touch", str(marker)], capture_output=True, text=True)
    check("fail-closed: non-claimant host_exec exits 70, command not run",
          p.returncode == 70 and not marker.exists())

    before = {e["seq"] for e in events(dispatch_id)}
    p = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "host_exec.py"), "run",
         "--dispatch", dispatch_id, "--seat", seat_id, "--",
         "sha256sum", "tools/generate_seat.py"],
        capture_output=True, text=True, cwd=ROOT)
    check("host_exec returns the command's exit code (0)",
          p.returncode == 0)
    check("command output reached the seat",
          "generate_seat.py" in p.stdout)

    new = [e for e in events(dispatch_id) if e["seq"] not in before]
    tool_calls = [e for e in new if e["class"] == "tool_call"]
    phases = [e["payload"].get("phase") for e in tool_calls]
    check("tool_call started/finished pair on the stream",
          phases == ["started", "finished"])
    check("pair authored by the wrapper (via=host_exec)",
          all(e["payload"].get("via") == "host_exec" for e in tool_calls))
    finished = tool_calls[-1]["payload"] if tool_calls else {}
    expect = hashlib.sha256(p.stdout.encode()).hexdigest()
    check("finished.stdout_sha256 matches the real stdout",
          finished.get("stdout_sha256") == expect)
    check("finished.exit_code == 0", finished.get("exit_code") == 0)
    check("no tool_call event was posted by hand (all via wrapper)",
          all(e["payload"].get("via") == "host_exec"
              for e in events(dispatch_id) if e["class"] == "tool_call"))

    summary = ("Machinery proof complete (Seat Contract v1, Space task "
               "73): generated-seat lifecycle exercised — claim, "
               "claimant binding, host_exec emission pair on the bus, "
               "fail-closed non-claimant run. No programme work was "
               "requested by this dispatch.")
    p = seat_cli("complete", dispatch_id, seat_id, "completed", summary)
    check("seat completes the dispatch", p.returncode == 0 and
          '"status": "COMPLETED"' in p.stdout)

    failed = [n for n, ok in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
