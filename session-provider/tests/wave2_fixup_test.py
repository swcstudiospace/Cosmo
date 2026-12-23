#!/usr/bin/env python3
"""Wave-2 fixup proofs — the six checks the first full run failed
on test-side bugs (wrong log path, wrong env name, wrong status
expectation, a 6 s HITL timeout racing the answers). One dispatch
total, so the run fits through the shared hourly bound's gaps.

Run 2 corrections (2026-12-23, all test-side, bridge untouched):
dispatch acceptance is HTTP 202 (contract §8), not 201; seat
identity travels in the request body as seat_id (bridge_client.call
has no seat kwarg); event posts go to /events (plural); event and
record reads go through the HTTP API (the bridge module exports no
events_of / get_dispatch helpers); the steer body field is "text";
the post-HITL-answer dispatch status is RUNNING (the feature-25
proof's own words), not CLAIMED; the HITL timeout is 300 s so the
multi-question leg's two answer round trips fit inside it at
current plane latency.

Run: python3 tests/wave2_fixup_test.py
"""
import json
import os
import subprocess
import sys
import time
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "tools"))
os.environ.setdefault("KBRIDGE_HOME", str(ROOT))
import bridge_client  # noqa: E402
from bridge_client import call  # noqa: E402

RESULTS = []


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS " if ok else "FAIL ") + name,
          ("— " + str(evidence)[:130]) if evidence else "", flush=True)


def events_of(did, cls=None):
    _s, ev = call("GET", f"/dispatch/{did}/events?limit=500",
                  role="operator")
    out = ev.get("events", [])
    return [e for e in out if cls is None or e["class"] == cls]


def get_dispatch(did):
    _s, d = call("GET", f"/dispatch/{did}", role="operator")
    return d


def finish(code=0):
    failed = [n for n, ok in RESULTS if not ok]
    print(json.dumps({"passed": len(RESULTS) - len(failed),
                      "total": len(RESULTS), "all_pass": not failed,
                      "failed": failed}), flush=True)
    sys.exit(1 if failed else code)


RUN_SRC = (ROOT / "run" if (ROOT / "run").exists()
           else Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "run")


def launcher_path():
    env = os.environ.get("KBRIDGE_LAUNCHER")
    if env:
        return env
    legacy = Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "bridge.py"
    return str(legacy) if legacy.exists() else str(ROOT / "bridge.py")


def plane_env():
    env = {}
    src = RUN_SRC / "bridge.env"
    if not src.exists():
        return env
    for line in src.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            if k.startswith(("KBRIDGE_DB_", "KBRIDGE_NATS_")):
                env[k] = v
    return env


def spawn(port, home, run_dir, extra_env):
    env = dict(plane_env())
    env.update({
        "PATH": os.environ["PATH"], "HOME": str(Path.home()),
        "KBRIDGE_HOME": str(home), "KBRIDGE_PORT": str(port),
        "KBRIDGE_TAILNET_IP": "", "KBRIDGE_LINK_ENABLED": "0",
        "KBRIDGE_RUN_DIR": str(run_dir),
    })
    env.update(extra_env)
    home.mkdir(parents=True, exist_ok=True)
    log = open(home / "logs" / "bridge-test.log", "w") \
        if (home / "logs").exists() else None
    if log is None:
        (home / "logs").mkdir(parents=True, exist_ok=True)
        log = open(home / "logs" / "bridge-test.log", "w")
    env["PYTHONPATH"] = str(ROOT / "src")
    proc = subprocess.Popen(
        [sys.executable, launcher_path()],
        env=env, stdout=log, stderr=subprocess.STDOUT)
    bridge_client.URL = f"http://127.0.0.1:{port}"
    health = {}
    for _ in range(90):
        try:
            with urllib.request.urlopen(
                    bridge_client.URL + "/health", timeout=3) as r:
                health = json.loads(r.read())
            if health.get("health") == "READY":
                break
        except Exception:
            pass
        time.sleep(1)
    return proc, health


def stop(proc):
    if proc is None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=20)
    except subprocess.TimeoutExpired:
        proc.kill()


def dispatch_retry(prompt, title):
    body = {
        "contract_version": "1.0.0", "plugin_id": "muse-session-provider",
        "correlation_id": "corr-" + uuid.uuid4().hex[:12],
        "idempotency_key": "idem-" + uuid.uuid4().hex[:12],
        "tool": "session.dispatch",
        "arguments": {"prompt": prompt, "tier": "ember", "title": title}}
    deadline = time.time() + 2400
    while True:
        s, d = call("POST", "/dispatch", role="kanbanos", body=body)
        detail = str(d.get("detail", ""))
        if s != 403 or ("hourly dispatch bound" not in detail
                        and "in-flight bound" not in detail):
            return s, d
        if time.time() > deadline:
            return s, d
        print("... shared bound reached; waiting 20 s", flush=True)
        time.sleep(20)


def main():
    os.environ.update(plane_env())
    sys.path.insert(0, str(ROOT / "src"))
    from muse_session_provider import xml_hooks as bm  # noqa: E402
    from muse_session_provider import provider as _prov  # noqa: E402
    bm.PLANE = _prov.PLANE
    try:  # host-resident PLANE lives in the launcher, when present
        import importlib.util as _ilu
        _legacy = (Path.home() / "workspace" / "harness"
                   / "kanbanos-bridge" / "bridge.py")
        if _legacy.exists():
            _spec = _ilu.spec_from_file_location("kb_legacy", _legacy)
            _mod = _ilu.module_from_spec(_spec)
            _spec.loader.exec_module(_mod)
            if hasattr(_mod, "PLANE"):
                bm.PLANE = _mod.PLANE
    except Exception:  # noqa: BLE001
        pass

    if not Path(launcher_path()).exists() or not RUN_SRC.exists():
        print("SKIP wave2_fixup_test: no launcher/run dir in this "
              "checkout (fresh-checkout import/unit surface only)")
        return
    port = 18747 + (os.getpid() % 60)
    scratch = Path(f"/tmp/kbw2-fixup-{port}")
    run_dir = scratch / "run"
    run_dir.mkdir(parents=True, exist_ok=True)
    for tok in ("bridge-token", "seat-token", "operator-token"):
        (run_dir / tok).write_bytes((RUN_SRC / tok).read_bytes())
    proc = None
    proc2 = None
    try:
        # HITL timeout 300 s: the multi-question leg needs two answer
        # round trips, and each plane write currently takes seconds
        # (tunnel-era latency) — at 30 s the question expired between
        # the partial and completing answers (run 4). The leg proves
        # partial -> complete semantics; expiry timing itself is
        # proven by the features suite's threshold legs.
        proc, health = spawn(port, scratch, run_dir, {
            "KBRIDGE_HITL_TIMEOUT_S": "300", "KBRIDGE_HITL_STALE_S": "2"})
        check("scratch READY 1.4.1 (fresh)",
              health.get("health") == "READY"
              and health.get("version") == "1.4.1"
              and proc.poll() is None
              and health.get("uptime_s", 9999) < 120,
              json.dumps(health)[:110])
        if health.get("health") != "READY":
            finish(2)

        # clean residue in the shared ledger from earlier runs
        rows = bm.PLANE.rows(
            "SELECT dispatch_id, title FROM dispatches "
            "WHERE status='QUEUED'")
        for did_r, title_r in rows:
            if str(title_r).startswith(("w2-", "fx-")):
                call("POST", f"/dispatch/{did_r}/cancel",
                     role="operator", body={})

        s, d = dispatch_retry("fixup prompt — six legs, one dispatch",
                              "fx-fixup")
        # Contract: an accepted dispatch returns 202 (async
        # store-and-forward, CONTRACT §8); 201 is for event posts and
        # HITL raises. Run 1 of this suite expected 201 — a test-side
        # bug, corrected here (verified by probe 2026-12-23: HTTP 202).
        check("fixup dispatch accepted", s == 202
              and d.get("outcome") == "ok", json.dumps(d)[:110])
        if s != 202:
            finish(2)
        did = d["dispatch_id"]

        s, d = call("POST", f"/dispatch/{did}/claim", role="seat",
                    body={"seat_id": "seat-fix"})
        check("claimed by seat-fix", s == 200
              and d.get("status") == "CLAIMED", json.dumps(d)[:110])

        # steer (for the audit leg) — the steer route's prose field
        # is "text" (DESIGN §1); run 4 sent "message" and the steer
        # was refused 400, leaving no audit row. Test-side bug.
        call("POST", f"/dispatch/{did}/steer", role="kanbanos",
             body={"text": "fixup steer"})

        # --- provenance: templated HITL answered over HTTP --------
        s, d = call("POST", f"/dispatch/{did}/hitl", role="seat",
                    body={"seat_id": "seat-fix",
                          "template": "confirm-action/1",
                          "params": {"action": "ship the fixup"}})
        hid = d.get("hitl_id")
        check("templated hitl raised", bool(hid), json.dumps(d)[:110])
        s, d = call("POST", f"/dispatch/{did}/hitl/{hid}/answer",
                    role="kanbanos", body={"answer": "yes, ship it"})
        ev = events_of(did, "hitl.answer")
        import hashlib
        check("addition: answer provenance on the stream",
              s == 200 and len(ev) == 1
              and ev[0]["payload"].get("answered_by") == "kanbanos"
              and ev[0]["payload"].get("answer_sha256")
              == hashlib.sha256(b"yes, ship it").hexdigest()
              and ev[0]["payload"].get("channel") == "http",
              json.dumps(ev[0]["payload"])[:130] if ev else "none")

        # --- multi-question HITL: partial then complete -----------
        s, d = call("POST", f"/dispatch/{did}/hitl", role="seat",
                    body={"seat_id": "seat-fix",
                          "questions": [{"id": "q1", "text": "Colour?"},
                                        {"id": "q2", "text": "Size?"}]})
        hid2 = d.get("hitl_id")
        check("multi-question hitl raised", bool(hid2),
              json.dumps(d)[:110])
        s, d = call("POST", f"/dispatch/{did}/hitl/{hid2}/answer",
                    role="operator", body={"answers": {"q1": "blue"}})
        partial_ok = d.get("outcome") == "partial" \
            and d.get("complete") is False
        s2, d2 = call("POST", f"/dispatch/{did}/hitl/{hid2}/answer",
                      role="operator", body={"answers": {"q2": "large"}})
        check("addition: multi-question hitl partial -> complete",
              partial_ok and d2.get("complete") is True,
              json.dumps(d2)[:110])

        # --- audit: steer + hitl_answer rows ----------------------
        s, rows_a = call("GET", "/audit?limit=50", role="operator")
        actions = {(r.get("action"), r.get("dispatch_id"))
                   for r in rows_a.get("audit", [])}
        check("feature 45: operator actions audited (steer + answer)",
              ("steer", did) in actions
              and ("hitl_answer", did) in actions, str(actions)[:130])

        # --- summary_xml refusal keeps the work open --------------
        s, d = call("POST", f"/dispatch/{did}/complete", role="seat",
                    body={"seat_id": "seat-fix",
                          "summary_xml": "<summary><oops></summary>"})
        rec = get_dispatch(did)
        # The feature's own proof text: "malformed refused, dispatch
        # stays RUNNING" — an answered HITL returns the dispatch to
        # RUNNING (stage hitl-answered), never back to CLAIMED. Run
        # 4's CLAIMED expectation was a test-side error.
        check("feature 25: malformed summary_xml refused, work open",
              s == 400 and rec.get("status") == "RUNNING",
              json.dumps(d)[:110])

        # --- structured logs (correct path: this bridge's home) ---
        call("POST", "/flow/pause", role="operator", body={})
        call("POST", "/flow/resume", role="operator", body={})
        time.sleep(1)
        elog = scratch / "logs" / "events.jsonl"
        kinds = set()
        if elog.exists():
            for line in elog.read_text().splitlines():
                try:
                    kinds.add(json.loads(line).get("event"))
                except Exception:
                    pass
        check("feature 35: structured log events written",
              {"flow_paused", "flow_resumed"} <= kinds, str(kinds)[:130])

        # --- write ceiling: release, re-claim on a capped instance
        s, d = call("POST", f"/dispatch/{did}/release", role="seat",
                    body={"seat_id": "seat-fix"})
        check("release for the ceiling leg", s == 200
              and d.get("status") == "QUEUED", json.dumps(d)[:110])
        stop(proc)
        proc = None
        port2 = port + 40
        proc2, health2 = spawn(port2, scratch, run_dir, {
            "KBRIDGE_WRITE_CEILING_CLAUDE_SEAT": "3"})
        codes = []
        s, d = call("POST", f"/dispatch/{did}/claim", role="seat",
                    body={"seat_id": "seat-ceil"})
        codes.append(s)
        for i in range(3):
            s, d = call("POST", f"/dispatch/{did}/events", role="seat",
                        body={"seat_id": "seat-ceil",
                              "class": "session.event",
                              "payload": {"kind": "note", "i": i}})
            codes.append(s)
        check("feature 43: per-principal write ceiling enforced",
              codes[0] == 200 and codes[1] == 201 and codes[2] == 201
              and codes[3] == 429, str(codes))
        stop(proc2)
        proc2 = None

        # --- proper completion from the main port -----------------
        proc, health = spawn(port, scratch, run_dir, {})
        s, d = call("POST", f"/dispatch/{did}/complete", role="seat",
                    body={"seat_id": "seat-ceil",
                          "summary_xml":
                          "<summary><p>fixup done</p></summary>"})
        check("proper completion lands (valid summary_xml)",
              s == 200 and d.get("status") == "COMPLETED",
              json.dumps(d)[:110])
    finally:
        stop(proc)
        stop(proc2)
    finish()


if __name__ == "__main__":
    main()
