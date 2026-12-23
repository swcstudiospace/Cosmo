#!/usr/bin/env python3
"""Host/operator-side client for kanbanos-bridge (Dual-Harness W6/W7).

Stands in for the KanbanOS bridge client (Omp's build) in Muse-side tests:
dispatch a session, watch it, steer it, answer its HITL questions, cancel.

Usage:
  host.py dispatch <prompt> [tier] [reason] [role=kanbanos|operator]
  host.py status <dispatch_id>
  host.py events <dispatch_id> [after]
  host.py steer <dispatch_id> <text>
  host.py answer <dispatch_id> <hitl_id> <answer>
  host.py cancel <dispatch_id> [reason]
  host.py conflict <dispatch_id> <detail>
  host.py sync
  host.py provider
"""
import json
import sys
import uuid

sys.path.insert(0, str(__import__("pathlib").Path(__file__).parent))
from bridge_client import call  # noqa: E402


def out(status, obj):
    print(json.dumps({"http": status, **obj}, indent=1))
    return 0 if status < 400 else 1


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "dispatch":
        prompt = argv[2]
        tier = argv[3] if len(argv) > 3 else "ember"
        reason = argv[4] if len(argv) > 4 else ""
        role = argv[5] if len(argv) > 5 else "kanbanos"
        return out(*call("POST", "/dispatch", role=role, body={
            "contract_version": "1.0.0", "plugin_id": "muse-session-provider",
            "correlation_id": "corr-" + uuid.uuid4().hex[:12],
            "idempotency_key": "idem-" + uuid.uuid4().hex[:12],
            "caller": {"harness": role},
            "tool": "session.dispatch",
            "arguments": {"prompt": prompt, "tier": tier, "reason": reason,
                          "title": "host.py dispatch"}}))
    if cmd == "status":
        return out(*call("GET", f"/dispatch/{argv[2]}", role="kanbanos"))
    if cmd == "events":
        after = argv[3] if len(argv) > 3 else "0"
        return out(*call("GET", f"/dispatch/{argv[2]}/events?after={after}&limit=500",
                         role="kanbanos"))
    if cmd == "steer":
        return out(*call("POST", f"/dispatch/{argv[2]}/steer", role="kanbanos",
                         body={"text": argv[3]}))
    if cmd == "answer":
        return out(*call("POST", f"/dispatch/{argv[2]}/hitl/{argv[3]}/answer",
                         role="operator", body={"answer": argv[4]}))
    if cmd == "cancel":
        body = {"reason": argv[3]} if len(argv) > 3 else {}
        return out(*call("POST", f"/dispatch/{argv[2]}/cancel", role="operator",
                         body=body))
    if cmd == "conflict":
        return out(*call("POST", "/sync/conflict", role="operator",
                         body={"dispatch_id": argv[2], "detail": argv[3]}))
    if cmd == "sync":
        return out(*call("GET", "/sync", role="kanbanos"))
    if cmd == "provider":
        return out(*call("GET", "/provider", role="kanbanos"))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
