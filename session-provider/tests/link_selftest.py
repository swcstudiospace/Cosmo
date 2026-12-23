#!/usr/bin/env python3
"""link_selftest — self-test-level proof for the reverse-dial link manager.

Proves, against the bridge's REAL plane (Databend outbox + receipts) with a
scripted fake peer transport:
  1. HELLO carries the bridge's token principal inside the connection and
     names contract 1.0.0 (token value compared in-process, never printed).
  2. On ack, link.sync is sent, then queued outbox frames flush in queued
     order and are marked sent in the store.
  3. A peer `invoke` frame (steer) is routed through the bridge's own POST
     code, answered with invoke.result, and receipted as caller `kanbanos`.
  4. A HELLO refusal (VERSION_MISMATCH) parks the manager in REFUSED —
     never half-enabled, never spun on.

This is SELF-TEST level: the transport is a fake in-process peer, not the
Mac. The live dialer's tunnel behaviour is evidenced separately (service
log + tunnel probe). No token value is printed or written anywhere.
Exit 0 = all checks pass. Report: tests/LINK-SELFTEST-REPORT.json.
"""
import importlib.util
import json
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LEGACY = Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "bridge.py"
BASE = LEGACY.parent if LEGACY.exists() else ROOT
kb = None
if LEGACY.exists():
    spec = importlib.util.spec_from_file_location("kbridge", LEGACY)
    kb = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(kb)

CHECKS = []


def check(name, ok, detail=""):
    CHECKS.append({"name": name, "pass": bool(ok), "detail": detail})
    print(f"[{'PASS' if ok else 'FAIL'}] {name} {detail}")


class FakeConn:
    """Scripted peer: recv_msg pops scripted inbound frames, then idles."""

    def __init__(self, script):
        self.script = list(script)
        self.sent = []
        self.closed = False

    def send_text(self, text):
        if self.closed:
            raise ConnectionError("fake peer closed")
        self.sent.append(text)

    def recv_msg(self):
        if self.script:
            return ("text", self.script.pop(0))
        time.sleep(0.05)
        return None

    def close(self):
        self.closed = True


def wait_for(pred, timeout=15.0):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return True
        time.sleep(0.1)
    return False


def main():
    if kb is None:  # F-7: extracted checkout has no monolith host leg
        print("SKIP link_selftest: legacy bridge.py host leg absent "
              "in this checkout (LinkManager is host-side)")
        return 0
    nats_ok, db_ok = kb.plane_check()
    check("plane up (jetstream + databend)", nats_ok and db_ok,
          f"nats={nats_ok} databend={db_ok}")
    if not db_ok:
        return finish()
    kb.load_cache()

    # -- a fresh dispatch whose frames must queue, then flush --------------
    status, obj = kb.route_post_shim("/dispatch", "kanbanos", {
        "contract_version": "1.0.0", "plugin_id": kb.PLUGIN_ID,
        "correlation_id": "corr-link-selftest",
        "idempotency_key": "link-selftest-" + str(int(time.time())),
        "tool": "session.dispatch",
        "arguments": {"prompt": "LINK SELFTEST dispatch — flush proof only, "
                                "not real work.",
                      "tier": "ember",
                      "title": "LINK SELFTEST — flush proof (not real work)"}})
    check("selftest dispatch accepted", status == 202 and obj.get("outcome") == "ok",
          f"status={status}")
    dsp = obj["dispatch_id"]

    unsent = [r for r in kb.link_outbox_unsent(limit=1000)
              if r["dispatch_id"] == dsp]
    check("frames parked unsent while link down", len(unsent) >= 2,
          f"{len(unsent)} frames queued for {dsp}")
    queued_seqs = [r["frame"].get("seq") for r in unsent]

    # -- link rises against the fake peer ----------------------------------
    ack = json.dumps({"type": "link.hello.ack", "accepted": True,
                      "peer": "kanbanos-fake", "contract_version": "1.0.0"})
    steer = json.dumps({"type": "invoke", "invoke_id": "inv-selftest-1",
                        "method": "POST", "path": f"/dispatch/{dsp}/steer",
                        "body": {"text": "selftest steering frame"}})
    fake = FakeConn([ack, steer])
    mgr = kb.LinkManager(connector=lambda: fake)
    t = threading.Thread(target=mgr._run, daemon=True)
    t.start()

    def flushed():
        rows = kb.PLANE.rows(
            "SELECT sent_at FROM link_outbox WHERE dispatch_id="
            f"'{dsp}' AND sent_at=''")
        return len(rows) == 0

    ok_flush = wait_for(flushed)
    check("outbox flushed + marked sent on link rise", ok_flush)

    frames = []
    for raw in fake.sent:
        try:
            frames.append(json.loads(raw))
        except ValueError:
            pass
    hello = frames[0] if frames else {}
    token_value = kb.LINK_TOKEN_FILE.read_text().strip()
    check("first frame is link.hello with token principal + contract 1.0.0",
          hello.get("type") == "link.hello"
          and hello.get("principal") == "muse-bridge"
          and hello.get("contract_version") == "1.0.0"
          and hello.get("auth") == token_value,
          "(auth compared in-process; value never printed)")
    check("second frame is link.sync",
          len(frames) > 1 and frames[1].get("type") == "link.sync")
    ev_seqs = [f.get("seq") for f in frames
               if f.get("type") == "event" and f.get("dispatch_id") == dsp]
    check("event frames flushed in queued order",
          ev_seqs == sorted(ev_seqs) and ev_seqs[:len(queued_seqs)] == queued_seqs,
          f"queued={queued_seqs} sent={ev_seqs}")

    def invoke_result_seen():
        return any(json.loads(s).get("type") == "invoke.result"
                   for s in fake.sent if s.startswith("{"))
    ok_inv = wait_for(invoke_result_seen)
    result = next((json.loads(s) for s in fake.sent
                   if s.startswith("{")
                   and json.loads(s).get("type") == "invoke.result"), {})
    check("peer invoke answered with invoke.result 201",
          ok_inv and result.get("status") == 201
          and result.get("invoke_id") == "inv-selftest-1",
          f"status={result.get('status')}")
    rows = kb.PLANE.rows(
        "SELECT caller, outcome FROM receipts WHERE tool="
        f"'/dispatch/{dsp}/steer' ORDER BY ts DESC LIMIT 1")
    check("invoke receipted as token-derived caller kanbanos",
          bool(rows) and rows[0][0] == "kanbanos" and rows[0][1] == "ok",
          f"receipt={rows[0] if rows else None}")
    mgr.stop()
    t.join(timeout=10)

    # -- HELLO refusal parks in REFUSED --------------------------------------
    refusal = json.dumps({"type": "link.hello.ack", "accepted": False,
                          "error_code": "VERSION_MISMATCH",
                          "detail": "selftest refusal"})
    fake2 = FakeConn([refusal])
    mgr2 = kb.LinkManager(connector=lambda: fake2)
    t2 = threading.Thread(target=mgr2._run, daemon=True)
    t2.start()
    ok_ref = wait_for(lambda: mgr2.state == "REFUSED", timeout=10)
    check("HELLO refusal -> REFUSED with the code named",
          ok_ref and "VERSION_MISMATCH" in mgr2.last_error,
          f"state={mgr2.state} last_error={mgr2.last_error!r}")
    mgr2.stop()
    t2.join(timeout=10)

    # -- cleanup: leave the store tidy (terminal state persists) ------------
    try:
        kb.route_post_shim(f"/dispatch/{dsp}/cancel", "operator",
                           {"reason": "link selftest cleanup"})
    except kb.Refusal:
        pass
    return finish()


def finish():
    passed = sum(1 for c in CHECKS if c["pass"])
    report = {"test": "link_selftest", "level": "self-test (fake peer transport)",
              "passed": passed, "total": len(CHECKS), "checks": CHECKS,
              "ts": kb.now_iso() if kb is not None else ""}
    (Path(__file__).resolve().parent / "LINK-SELFTEST-REPORT.json").write_text(
        json.dumps(report, indent=1))
    print(f"link_selftest: {passed}/{len(CHECKS)} PASS")
    return 0 if passed == len(CHECKS) else 1


if __name__ == "__main__":
    sys.exit(main())
