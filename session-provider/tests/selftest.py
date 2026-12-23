#!/usr/bin/env python3
"""kanbanos-bridge self-test, Leg A — deterministic protocol proofs.

Drives the live bridge over HTTP + a raw WebSocket client, using the seat
tool (tools/seat.py) as a separate process for seat actions. Every check
prints a verdict line; the run ends with a JSON summary and exit code
0 (all pass) / 1 (any fail). Token values are never printed: the tools
read their token files themselves.
"""
import base64
import hashlib
import json
import os
import socket
import struct
import subprocess
import sys
import time
import uuid
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE / "tools"))
from bridge_client import call, token_for  # noqa: E402

SEAT = ["python3", str(BASE / "tools" / "seat.py")]
RESULTS = []


def check(name, cond, evidence=""):
    RESULTS.append({"check": name, "pass": bool(cond), "evidence": str(evidence)[:400]})
    print(f"[{'PASS' if cond else 'FAIL'}] {name} — {evidence}")
    return bool(cond)


def seat(*args):
    p = subprocess.run(SEAT + list(args), capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout.strip()


def dispatch(prompt, tier="ember", reason="", idem=None, role="kanbanos"):
    return call("POST", "/dispatch", role=role, body={
        "contract_version": "1.0.0", "plugin_id": "muse-session-provider",
        "correlation_id": "corr-" + uuid.uuid4().hex[:12],
        "idempotency_key": idem or ("idem-" + uuid.uuid4().hex[:12]),
        "caller": {"harness": role}, "tool": "session.dispatch",
        "arguments": {"prompt": prompt, "tier": tier, "reason": reason,
                      "title": "selftest"}})


class WSClient:
    def __init__(self, dispatch_id):
        self.sock = socket.create_connection(("127.0.0.1", 18743), timeout=10)
        key = base64.b64encode(os.urandom(16)).decode()
        token = token_for("kanbanos")
        req = (f"GET /ws/dispatch/{dispatch_id} HTTP/1.1\r\nHost: 127.0.0.1:18743\r\n"
               "Upgrade: websocket\r\nConnection: Upgrade\r\n"
               f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
               f"Authorization: Bearer {token}\r\n\r\n")
        self.sock.sendall(req.encode())
        resp = b""
        while b"\r\n\r\n" not in resp:
            resp += self.sock.recv(4096)
        assert b"101" in resp.split(b"\r\n")[0], resp[:200]
        self.buf = resp.split(b"\r\n\r\n", 1)[1]
        self.sock.settimeout(15)

    def recv_text(self):
        while True:
            while len(self.buf) < 2:
                self.buf += self.sock.recv(65536)
            b0, b1 = self.buf[0], self.buf[1]
            opcode, ln = b0 & 0x0F, b1 & 0x7F
            idx = 2
            if ln == 126:
                while len(self.buf) < 4:
                    self.buf += self.sock.recv(65536)
                ln = struct.unpack(">H", self.buf[2:4])[0]
                idx = 4
            elif ln == 127:
                while len(self.buf) < 10:
                    self.buf += self.sock.recv(65536)
                ln = struct.unpack(">Q", self.buf[2:10])[0]
                idx = 10
            while len(self.buf) < idx + ln:
                self.buf += self.sock.recv(65536)
            payload = self.buf[idx:idx + ln]
            self.buf = self.buf[idx + ln:]
            if opcode == 0x1:
                return payload.decode()
            if opcode == 0x8:
                raise ConnectionError("ws closed by server")

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def main():
    # clean slate: cancel QUEUED leftovers from any earlier run
    _, sync = call("GET", "/sync", role="operator")
    for d in sync["dispatches"]:
        if d["status"] == "QUEUED":
            call("POST", f"/dispatch/{d['dispatch_id']}/cancel", role="operator",
                 body={"reason": "selftest cleanup"})

    s, health = call("GET", "/health")
    check("health READY with both plane legs", health.get("health") == "READY"
          and health["plane"]["jetstream"] and health["plane"]["databend"],
          json.dumps(health["plane"]))

    # --- dispatch + claim + intent -------------------------------------
    idem = "idem-selftest-" + uuid.uuid4().hex[:8]
    s, d1 = dispatch("selftest leg A dispatch", idem=idem)
    check("dispatch accepted 202 QUEUED", s == 202 and d1["status"] == "QUEUED",
          json.dumps(d1)[:200])
    did = d1["dispatch_id"]
    s, dup = dispatch("selftest leg A dispatch", idem=idem)
    check("idempotency: same key returns same dispatch, suppressed",
          s == 200 and dup.get("duplicate_suppressed") and dup["dispatch_id"] == did,
          json.dumps(dup)[:200])
    rc, out = seat("claim", did, "seat-a")
    check("seat claim via seat.py", rc == 0 and '"CLAIMED"' in out, out[:200])
    rc, out = seat("intent", did)
    intent = json.loads(out) if rc == 0 else {}
    check("seat reads dispatch intent (prompt rides the intent event)",
          intent.get("prompt") == "selftest leg A dispatch", out[:200])
    rc, out = seat("claim", did, "seat-b")
    check("second claim refused (first-claim-wins)", rc != 0 and "GATE_REFUSAL" in out,
          out[:200])

    # --- websocket live stream ------------------------------------------
    ws = WSClient(did)
    hello = json.loads(ws.recv_text())  # backlog: job.stage queued
    rc, out = seat("event", did, "seat-a", "session.event",
                   json.dumps({"note": "leg-a session event"}))
    check("seat posts session.event", rc == 0 and '"seq"' in out, out[:160])
    rc, out = seat("event", did, "seat-a", "tool_call",
                   json.dumps({"tool": "muse.exec", "summary": "echo leg-a",
                               "via": "host_exec",
                               "exit_code": 0, "duration_ms": 12}))
    check("seat cannot forge tool_call by hand (host_exec only, F-1)",
          rc != 0, out[:160])
    p = subprocess.run(
        [sys.executable, str(BASE / "tools" / "host_exec.py"), "run",
         "--dispatch", did, "--seat", "seat-a", "--", "echo", "leg-a"],
        capture_output=True, text=True, timeout=60)
    check("host_exec posts the tool_call pair", p.returncode == 0,
          (p.stdout + p.stderr)[:160])
    seen = {}
    deadline = time.time() + 25
    while time.time() < deadline:
        try:
            ev = json.loads(ws.recv_text())
            seen[ev["seq"]] = ev["class"]
        except (socket.timeout, ConnectionError):
            break
        if "tool_call" in seen.values() and "session.event" in seen.values():
            break
    ws.close()
    classes = list(seen.values())
    check("websocket streamed events live (incl. tool_call)",
          "tool_call" in classes and "session.event" in classes,
          f"seq->class {seen}")

    rc, out = seat("complete", did, "seat-a", "completed", "leg A complete")
    s, rec = call("GET", f"/dispatch/{did}", role="kanbanos")
    check("completion lands: status COMPLETED, version advanced",
          rc == 0 and rec["status"] == "COMPLETED" and int(rec["version"]) >= 4,
          f"status={rec['status']} version={rec['version']} "
          "(create=1, claim=2, running=3, complete=4)")

    # --- identity is token-derived (CONTRACT §5.2) -----------------------
    s, d2 = call("POST", "/dispatch", role="kanbanos", body={
        "contract_version": "1.0.0", "plugin_id": "muse-session-provider",
        "correlation_id": "corr-spoof-" + uuid.uuid4().hex[:6],
        "idempotency_key": "idem-spoof-" + uuid.uuid4().hex[:6],
        "caller": {"harness": "spoofed-identity"}, "tool": "session.dispatch",
        "arguments": {"prompt": "identity probe", "tier": "ember"}})
    s, rec2 = call("GET", f"/dispatch/{d2['dispatch_id']}", role="kanbanos")
    check("caller identity is token-derived, body identity ignored",
          rec2["caller"] == "kanbanos", f"caller={rec2['caller']}")
    call("POST", f"/dispatch/{d2['dispatch_id']}/cancel", role="operator",
         body={"reason": "selftest identity probe done"})

    # --- in-flight bound ---------------------------------------------------
    made = []
    for i in range(3):
        s, dd = dispatch(f"bound probe {i}")
        if s == 202:
            made.append(dd["dispatch_id"])
    s, over = dispatch("bound probe overflow")
    check("in-flight bound: 4th concurrent dispatch refused GATE_REFUSAL",
          len(made) == 3 and s == 403 and over.get("error_code") == "GATE_REFUSAL",
          f"made={len(made)} overflow={json.dumps(over)[:160]}")
    for mid in made:
        call("POST", f"/dispatch/{mid}/cancel", role="operator",
             body={"reason": "selftest bound probe done"})

    # --- kill switch --------------------------------------------------------
    s, hold = dispatch("kill switch claim probe")
    paused = BASE / "run" / "DISPATCH.PAUSED"
    paused.write_text("selftest\n")
    try:
        s, refused = dispatch("kill switch probe")
        check("kill switch: dispatch refused while PAUSED",
              s == 403 and refused.get("error_code") == "GATE_REFUSAL"
              and "kill switch" in refused.get("detail", ""),
              json.dumps(refused)[:200])
        rc, out = seat("claim", hold["dispatch_id"], "seat-a")
        check("kill switch: claim refused while PAUSED",
              rc != 0 and "kill switch" in out, out[:200])
    finally:
        paused.unlink()
    rc, out = seat("claim", hold["dispatch_id"], "seat-a")
    check("kill switch: claim accepted after PAUSED removed",
          rc == 0 and '"CLAIMED"' in out, out[:160])
    call("POST", f"/dispatch/{hold['dispatch_id']}/cancel", role="operator",
         body={"reason": "selftest kill switch probe done"})
    s, after = dispatch("post kill switch probe")
    check("kill switch: dispatch accepted after PAUSED removed", s == 202,
          json.dumps(after)[:160])
    if s == 202:
        call("POST", f"/dispatch/{after['dispatch_id']}/cancel", role="operator",
             body={"reason": "selftest kill switch probe done"})

    # --- conflict item (single-writer divergence surface) -------------------
    s, cnf = call("POST", "/sync/conflict", role="operator",
                  body={"dispatch_id": did,
                        "detail": "selftest divergence drill: halves disagree on stage"})
    rows_note = ""
    if s == 201:
        sys.path.insert(0, str(BASE))
        import bridge as bridge_mod  # the service module, for plane readback
        rows = bridge_mod.PLANE.rows(
            "SELECT conflict_id FROM conflicts WHERE conflict_id='"
            + cnf["conflict_id"] + "'")
        rows_note = f"databend conflicts rows={len(rows)}"
    check("conflict item recorded by the bridge, never auto-merged",
          s == 201 and "conflict_id" in cnf and "rows=1" in rows_note,
          f"{json.dumps(cnf)[:160]} {rows_note}")

    # --- plane readback: receipts + jetstream --------------------------------
    sys.path.insert(0, str(BASE))
    import bridge as bridge_mod
    n_receipts = bridge_mod.PLANE.rows("SELECT count(*) FROM receipts")[0][0]
    refused = bridge_mod.PLANE.rows(
        "SELECT count(*) FROM receipts WHERE outcome='refused' "
        "AND error_code='GATE_REFUSAL'")[0][0]
    check("receipts written to Databend (ok + refused, §5.4)",
          int(n_receipts) >= 10 and int(refused) >= 3,
          f"receipts={n_receipts} gate_refusals={refused}")
    state = bridge_mod.NATS.stream_state()
    check("JetStream stream KANBANOS_BRIDGE holds the event log",
          int(state.get("messages", 0)) >= 10,
          f"messages={state.get('messages')} bytes={state.get('bytes')}")

    passed = sum(1 for r in RESULTS if r["pass"])
    print(json.dumps({"leg": "A", "passed": passed, "total": len(RESULTS),
                      "all_pass": passed == len(RESULTS)}, indent=1))
    return 0 if passed == len(RESULTS) else 1


if __name__ == "__main__":
    sys.exit(main())
