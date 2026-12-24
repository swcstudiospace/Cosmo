#!/usr/bin/env python3
"""Seat launcher proofs (tools/launcher.py), offline.

An in-process fake bridge serves GET /sync and the intent events; the
launcher and the real seat generator run as subprocesses against it.

Usage: python3 tests/launcher_test.py
Exit 0 = all pass.
"""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).parent.parent
LAUNCHER = ROOT / "tools" / "launcher.py"
RESULTS = []

DISPATCHES = []  # /sync rows, in /sync order
INTENTS = {}
WRITES = []


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name,
          ("— " + str(evidence)[:200]) if evidence else "")


class FakeBridge(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/sync":
            body = {"dispatches": DISPATCHES}
        else:
            did = self.path.split("/")[2]
            body = {"events": [{"seq": 2, "class": "dispatch.intent",
                                "payload": INTENTS[did]}]}
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        WRITES.append(self.path)
        self.send_error(403)

    def log_message(self, *args):
        pass


def add(dispatch_id, status="QUEUED", **intent):
    DISPATCHES.append({"dispatch_id": dispatch_id, "status": status,
                       "tier": "ember"})
    INTENTS[dispatch_id] = {"prompt": f"work {dispatch_id}", "tier": "ember",
                            **intent}


def set_status(dispatch_id, status):
    for d in DISPATCHES:
        if d["dispatch_id"] == dispatch_id:
            d["status"] = status


def fresh_home():
    DISPATCHES.clear()
    INTENTS.clear()
    home = Path(tempfile.mkdtemp(prefix="kb-launcher-"))
    (home / "run").mkdir()
    (home / "run" / "seat-token").write_text("test-seat-token\n")
    return home


def env_for(home, url):
    env = {k: v for k, v in os.environ.items()
           if k not in ("KBRIDGE_RUN_DIR", "KSEAT_OMEGA_ROOT")}
    env.update({"KBRIDGE_HOME": str(home), "KBRIDGE_URL": url,
                "no_proxy": "127.0.0.1"})
    return env


def run(home, url, *args):
    p = subprocess.run([sys.executable, str(LAUNCHER), "next", *args],
                       capture_output=True, text=True, env=env_for(home, url))
    try:
        out = json.loads(p.stdout)
    except ValueError:
        out = {"raw": p.stdout, "stderr": p.stderr}
    return p.returncode, out


def handed(result, dispatch_id):
    code, out = result
    return code == 0 and out.get("dispatch_id") == dispatch_id


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), FakeBridge)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}"

    # Selection, hand-out-once and the concurrency cap.
    home = fresh_home()
    add("dsp-kanban000001", fulfilment="kanbanos-session")
    add("dsp-kanban000002", tool_surface="kanbanos")
    add("dsp-caps00000001", required_capabilities=["gpu"])
    for n in "abcd":
        add(f"dsp-{n * 12}")
    code, out = run(home, url)
    check("first seatable dispatch is handed out; kanbanos and "
          "capability-gated ones are skipped",
          handed((code, out), "dsp-aaaaaaaaaaaa"), out)
    check("output line is exactly {ok, dispatch_id, seat_id, path, sha256}",
          set(out) == {"ok", "dispatch_id", "seat_id", "path", "sha256"}, out)
    check("sha256 names the generated seat file's bytes",
          code == 0 and hashlib.sha256(
              Path(out["path"]).read_bytes()).hexdigest() == out["sha256"])
    result = run(home, url)
    check("a launched dispatch is not handed out again",
          handed(result, "dsp-bbbbbbbbbbbb"), result)
    result = run(home, url)
    check("third seat is handed out", handed(result, "dsp-cccccccccccc"),
          result)
    code, out = run(home, url)
    check("three launched-but-unclaimed seats: exit 3, nothing handed out",
          code == 3 and out.get("ok") is False, out)
    set_status("dsp-aaaaaaaaaaaa", "RUNNING")
    set_status("dsp-bbbbbbbbbbbb", "WAITING_HITL")
    set_status("dsp-cccccccccccc", "CLAIMED")
    code, out = run(home, url)
    check("three claimed seats still hold the cap",
          code == 3 and out.get("ok") is False, out)
    set_status("dsp-aaaaaaaaaaaa", "COMPLETED")
    result = run(home, url)
    check("a finished seat frees one slot",
          handed(result, "dsp-dddddddddddd"), result)

    # Relaunch window.
    home = fresh_home()
    add("dsp-eeeeeeeeeeee")
    run(home, url)
    code, out = run(home, url)
    check("unclaimed dispatch inside the window: exit 3 queue-empty",
          code == 3 and "queue-empty" in out.get("reason", ""), out)
    old = time.time() - 1801
    os.utime(home / "run" / "launched" / "dsp-eeeeeeeeeeee", (old, old))
    result = run(home, url)
    check("unclaimed past the default 1800 s window: handed out again",
          handed(result, "dsp-eeeeeeeeeeee"), result)
    result = run(home, url, "--relaunch-after", "0")
    check("--relaunch-after shortens the window",
          handed(result, "dsp-eeeeeeeeeeee"), result)

    # Kill switch.
    home = fresh_home()
    add("dsp-ffffffffffff")
    switch = home / "run" / "DISPATCH.PAUSED"
    switch.touch()
    code, out = run(home, url, "--wait", "0.5", "--poll", "0.1")
    check("kill switch: exit 4, nothing handed out, even while waiting",
          code == 4 and out.get("ok") is False
          and not (home / "run" / "seats").exists(), out)
    check("kill switch is left engaged", switch.exists())

    # --wait picks up work that arrives later.
    home = fresh_home()
    waiter = subprocess.Popen(
        [sys.executable, str(LAUNCHER), "next", "--wait", "20",
         "--poll", "0.1"], stdout=subprocess.PIPE, text=True,
        env=env_for(home, url))
    time.sleep(0.5)
    still_waiting = waiter.poll() is None
    add("dsp-999999999999")
    stdout, _ = waiter.communicate(timeout=30)
    check("--wait polls until a dispatch arrives",
          still_waiting and waiter.returncode == 0
          and json.loads(stdout)["dispatch_id"] == "dsp-999999999999", stdout)

    check("the launcher never claimed or wrote to the bridge",
          not WRITES, WRITES)
    server.shutdown()
    failed = [n for n, ok in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
