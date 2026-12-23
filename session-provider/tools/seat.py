#!/usr/bin/env python3
"""Pickup seat for the Muse session provider (Dual-Harness W7).

A Muse session acting as a provider seat uses this tool to work the
bridge's dispatch queue: claim -> stream events/tool-call records -> raise
HITL when a human decision is needed -> wait for the relayed answer ->
complete. Store-and-forward: the seat polls; nothing here is synchronous
with the dispatching host.

Usage:
  seat.py claim-next <seat_id> [caps,csv]      claim the highest-priority QUEUED dispatch
  seat.py claim <dispatch_id> <seat_id>
  seat.py intent <dispatch_id>                 print the dispatch intent (prompt etc.)
  seat.py event <dispatch_id> <seat_id> <class> <payload-json>
  seat.py heartbeat <dispatch_id> <seat_id> [note]
  seat.py events <dispatch_id> [after]         list events
  seat.py hitl <dispatch_id> <seat_id> <question> [default]
  seat.py wait-answer <dispatch_id> <hitl_id> [timeout_s]
  seat.py steer <dispatch_id> [after]          list steering intents
  seat.py complete <dispatch_id> <seat_id> <completed|failed> <summary>
  seat.py release <dispatch_id> <seat_id>        release a claim back to QUEUED
"""
import json
import sys
import time

sys.path.insert(0, str(__import__("pathlib").Path(__file__).parent))
from bridge_client import call, load_claim_token, save_claim_token  # noqa: E402


def out(status, obj):
    print(json.dumps({"http": status, **obj}, indent=1))
    return 0 if status < 400 else 1


def out_claim(status, obj):
    # F-3: stash the per-claim secret for later verbs; never print it.
    if status == 200 and obj.get("dispatch_id") and obj.get("claim_token"):
        try:
            save_claim_token(obj["dispatch_id"], obj["claim_token"])
        except Exception as exc:
            # F-79: never strand a server-side CLAIMED dispatch
            # with no saved token — release it with the token
            # still in hand, then report the failure.
            released = False
            try:
                rs, _ = call(
                    "POST", f"/dispatch/{obj['dispatch_id']}/release",
                    role="seat",
                    body={"seat_id": obj.get("claimed_by", ""),
                          "claim_token": obj["claim_token"]})
                released = 200 <= rs < 300
            except Exception:  # noqa: BLE001
                pass
            print(json.dumps({"http": 500, "ok": False,
                              "dispatch_id": obj["dispatch_id"],
                              "reason": f"claim token not saved ({exc}); "
                                        f"claim {'released' if released else 'NOT released — use seat.py release'}",
                              "released": released}, indent=1))
            return 1
        obj = {k: v for k, v in obj.items() if k != "claim_token"}
    return out(status, obj)


def _with_token(dispatch_id, body):
    tok = load_claim_token(dispatch_id)
    return {**body, "claim_token": tok} if tok else body


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "claim-next":
        seat_id = argv[2]
        caps = argv[3].split(",") if len(argv) > 3 and argv[3] else []
        # Server-side claim-next (feature 31): priority-ordered and
        # capability-gated. Fall back to the sync scan on older bridges.
        status, obj = call("POST", "/dispatch/claim-next", role="seat",
                           body={"seat_id": seat_id, "capabilities": caps})
        if status == 200:
            return out_claim(status, obj)
        # F-9: server raises no-claimable as 409 (legacy 403 also
        # recognised). No /sync direct-claim fallback: it bypassed
        # server priority/capability skipping.
        if status in (403, 409) \
                and obj.get("error_code") == "GATE_REFUSAL" \
                and "no claimable" in str(obj.get("detail", "")):
            print(json.dumps({"ok": False, "reason": "queue-empty"}))
            return 3
        return out(status, obj)
    if cmd == "claim":
        return out_claim(*call("POST", f"/dispatch/{argv[2]}/claim",
                               role="seat", body={"seat_id": argv[3]}))
    if cmd == "intent":
        _, ev = call("GET", f"/dispatch/{argv[2]}/events?limit=5", role="seat")
        for e in ev["events"]:
            if e["class"] == "dispatch.intent":
                print(json.dumps(e["payload"], indent=1))
                return 0
        print(json.dumps({"ok": False, "reason": "no-intent-event"}))
        return 3
    if cmd == "event":
        if argv[4] == "tool_call":
            # F-1: tool_call events are authored by host_exec only;
            # a seat must never post one by hand.
            print(json.dumps({"ok": False,
                              "reason": "tool_call events are authored "
                                        "by host_exec only"}))
            return 2
        return out(*call("POST", f"/dispatch/{argv[2]}/events", role="seat",
                         body=_with_token(argv[2],
                                          {"seat_id": argv[3],
                                           "class": argv[4],
                                           "payload": json.loads(argv[5])})))
    if cmd == "heartbeat":
        # Liveness on the bus (feature 23): a claimed seat emits
        # session.heartbeat while it works, so silence is measurable.
        return out(*call("POST", f"/dispatch/{argv[2]}/events", role="seat",
                         body=_with_token(argv[2],
                                          {"seat_id": argv[3],
                                           "class": "session.heartbeat",
                                           "payload": {"seat_id": argv[3],
                                                       "note": argv[4]
                                                       if len(argv) > 4
                                                       else "alive"}})))
    if cmd == "events":
        after = argv[3] if len(argv) > 3 else "0"
        return out(*call("GET", f"/dispatch/{argv[2]}/events?after={after}&limit=500",
                         role="seat"))
    if cmd == "hitl":
        body = _with_token(argv[2], {"seat_id": argv[3], "question": argv[4]})
        if len(argv) > 5:
            body["default"] = argv[5]
        return out(*call("POST", f"/dispatch/{argv[2]}/hitl", role="seat", body=body))
    if cmd == "wait-answer":
        dispatch_id, hitl_id = argv[2], argv[3]
        timeout = float(argv[4]) if len(argv) > 4 else 600
        deadline = time.time() + timeout
        after = 0
        while time.time() < deadline:
            _, ev = call("GET", f"/dispatch/{dispatch_id}/events?after={after}&limit=500",
                         role="seat")
            for e in ev["events"]:
                after = max(after, e["seq"])
                if e["class"] == "hitl.answer" and e["payload"].get("hitl_id") == hitl_id:
                    # F-5: multi-question answers carry 'answers'
                    # (merged dict), single answers carry 'answer'.
                    print(json.dumps({"ok": True,
                                      "answer": e["payload"].get("answer"),
                                      "answers": e["payload"].get("answers"),
                                      "seq": e["seq"]}))
                    return 0
            time.sleep(2)
        print(json.dumps({"ok": False, "reason": "timeout"}))
        return 3
    if cmd == "steer":
        after = argv[3] if len(argv) > 3 else "0"
        _, ev = call("GET", f"/dispatch/{argv[2]}/events?after={after}&limit=500",
                     role="seat")
        print(json.dumps([e for e in ev["events"] if e["class"] == "steering.intent"],
                         indent=1))
        return 0
    if cmd == "release":
        # F-79: recovery verb — return a claim to QUEUED.
        return out(*call("POST", f"/dispatch/{argv[2]}/release", role="seat",
                         body=_with_token(argv[2],
                                          {"seat_id": argv[3]})))
    if cmd == "complete":
        return out(*call("POST", f"/dispatch/{argv[2]}/complete", role="seat",
                         body=_with_token(argv[2],
                                          {"seat_id": argv[3],
                                           "outcome": argv[4],
                                           "summary": argv[5]})))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
