#!/usr/bin/env python3
"""Seat surface tests — Seat Contract v1, Wave 2 (Space task 73).

Asserts the seat's tool surface is constrained by construction:
  statics — tools/seat.py exposes exactly the sanctioned seat verbs;
            tools/host_exec.py exists as the only execution path and
            tools/generate_seat.py as the only seating path;
  live    — the bridge refuses the seat principal, server-side, for
            every non-seat action: create dispatch, steer, HITL answer,
            cancel (each expects a GATE_REFUSAL payload, HTTP 403).

Usage: python3 tests/seat_surface_test.py <any_dispatch_id>
(the refusal paths run before any state mutation, so the dispatch is
not disturbed). Exit 0 = all pass.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from bridge_client import call  # noqa: E402

RESULTS = []


def check(name, ok):
    RESULTS.append((name, ok))
    print(("PASS" if ok else "FAIL"), name)


def main():
    dispatch_id = sys.argv[1]

    seat_src = (ROOT / "tools" / "seat.py").read_text()
    for verb in ("claim-next", "claim", "intent", "events", "hitl",
                 "wait-answer", "steer", "event", "complete"):
        check(f"seat.py exposes sanctioned verb '{verb}'",
              f'"{verb}"' in seat_src)
    for forbidden in ('"/dispatch"', "hitl/", "/answer", "/cancel",
                      "/sync/conflict"):
        check(f"seat.py has no client path '{forbidden}'",
              forbidden not in seat_src)
    check("host_exec.py exists (only execution path)",
          (ROOT / "tools" / "host_exec.py").exists())
    check("generate_seat.py exists (only seating path)",
          (ROOT / "tools" / "generate_seat.py").exists())
    contract = (ROOT / "contracts" / "SEAT-CONTRACT.md").read_text()
    check("contract names host_exec the only execution path",
          "tools/host_exec.py" in contract and
          "only execution path" in contract)

    # Live principal refusals (seat token; refusal precedes mutation).
    status, obj = call("POST", "/dispatch", role="seat",
                       body={"contract_version": "1.0.0",
                             "tool": "session.dispatch",
                             "arguments": {"prompt": "x", "tier": "ember"}})
    check("seat principal refused: create dispatch",
          status == 403 and obj.get("error_code") == "GATE_REFUSAL")

    status, obj = call("POST", f"/dispatch/{dispatch_id}/steer",
                       role="seat",
                       body={"seat_id": "seat-x", "intent": "hold"})
    check("seat principal refused: steer",
          status == 403 and obj.get("error_code") == "GATE_REFUSAL")

    status, obj = call(
        "POST", f"/dispatch/{dispatch_id}/hitl/hitl-000000000000/answer",
        role="seat", body={"answer": "x"})
    check("seat principal refused: HITL answer",
          status == 403 and obj.get("error_code") == "GATE_REFUSAL")

    status, obj = call("POST", f"/dispatch/{dispatch_id}/cancel",
                       role="seat", body={"reason": "x"})
    check("seat principal refused: cancel",
          status == 403 and obj.get("error_code") == "GATE_REFUSAL")

    failed = [n for n, ok in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
