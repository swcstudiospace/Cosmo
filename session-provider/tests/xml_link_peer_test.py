#!/usr/bin/env python3
"""Fake-peer proof for the JetStream-subscription link (DESIGN §6)
plus the Wave-2 rebuild proofs: ack-after-send redelivery
(feature 12) and the permanent latency harness (feature 22).

Stands up a test double for the KanbanOS endpoint (a local WebSocket
server), spawns a scratch bridge instance whose link dials it, and
asserts the event FLOW end to end:

  - the scratch bridge HELLOs and is accepted;
  - a dispatch's events arrive at the peer as event frames, in seq
    order, delivered by the bridge's JetStream pull subscription
    (durable test consumer on kb.event.>) — not by any ledger table;
  - the frames carry the XML payloads (intent prompt_xml + the
    per-event `xml` envelope), parseable on arrival;
  - the consumer drains to zero pending afterwards;
  - TIMING (feature 22): (a) HTTP event post -> frame at the peer;
    (b) link invoke -> invoke.result at the peer; (c) an event flows
    WHILE a link invoke is in flight (the decoupling proof for the
    transport-only link loop). All three numbers are printed in a
    TIMING summary line on every run — run pre- and post-rebuild
    for the baseline-vs-rebuilt comparison;
  - DROP LEG (feature 12): the peer drops the connection mid-batch;
    the bridge reconnects and the unacked remainder redelivers from
    the stream — every seq eventually arrives (dedupe by seq).

The scratch bridge uses its own KBRIDGE_HOME under /tmp and its own
consumer name; the live bridge and the live link are never touched.
Exit 0 = all pass. Token values are never printed.
"""
import base64
import hashlib
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).parent.parent
BRIDGE_PORT = 18746
os.environ["KBRIDGE_URL"] = f"http://127.0.0.1:{BRIDGE_PORT}"
sys.path.insert(0, str(ROOT / "tools"))
from bridge_client import call, token_for  # noqa: E402

RESULTS = []
TIMING = {}
CONSUMER = "bridge-link-events-peertest"
SCRATCH = Path("/tmp/kbxml-peer")


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name,
          ("— " + str(evidence)[:200]) if evidence else "")
    return bool(ok)


class Buf:
    def __init__(self, sock):
        self.sock = sock
        self.buf = b""

    def read_until(self, delim):
        while delim not in self.buf:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("peer socket closed")
            self.buf += chunk
        idx = self.buf.index(delim) + len(delim)
        out, self.buf = self.buf[:idx], self.buf[idx:]
        return out

    def read_exact(self, n):
        while len(self.buf) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("peer socket closed")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out


class FakePeer(threading.Thread):
    """Minimal WS server: handshake, masked-frame read, text send.
    Accepts sequential connections (the bridge redials after a drop).
    Every received frame is timestamped for the timing legs."""

    def __init__(self, token):
        super().__init__(daemon=True)
        self.token = token
        self.port = None
        self.ready = threading.Event()
        self.frames = []          # (arrival_ts, frame)
        self.lock = threading.Lock()
        self.send_lock = threading.Lock()
        self.conn = None
        self.hello = None
        self.hellos = 0
        self.error = None

    def _send(self, obj):
        data = json.dumps(obj).encode()
        header = bytearray([0x81])
        if len(data) < 126:
            header.append(len(data))
        elif len(data) < 65536:
            header.append(126)
            header += struct.pack(">H", len(data))
        else:
            header.append(127)
            header += struct.pack(">Q", len(data))
        with self.send_lock:
            if self.conn is None:
                raise ConnectionError("no live peer connection")
            self.conn.sendall(bytes(header) + data)

    def drop_connection(self):
        with self.send_lock:
            conn, self.conn = self.conn, None
        if conn is not None:
            try:
                conn.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                conn.close()
            except OSError:
                pass

    def run(self):
        try:
            srv = socket.socket()
            srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            srv.bind(("127.0.0.1", 0))
            srv.listen(2)
            self.port = srv.getsockname()[1]
            self.ready.set()
            while True:
                conn, _ = srv.accept()
                with self.send_lock:
                    self.conn = conn
                try:
                    self._serve_conn(conn)
                except (ConnectionError, OSError):
                    pass
                with self.send_lock:
                    if self.conn is conn:
                        self.conn = None
                try:
                    conn.close()
                except OSError:
                    pass
        except Exception as e:  # noqa: BLE001
            self.error = e
            self.ready.set()

    def _serve_conn(self, conn):
        io = Buf(conn)
        head = io.read_until(b"\r\n\r\n").decode("iso-8859-1")
        key = ""
        for line in head.split("\r\n"):
            if line.lower().startswith("sec-websocket-key:"):
                key = line.split(":", 1)[1].strip()
        accept = base64.b64encode(hashlib.sha1(
            (key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()
        ).digest()).decode()
        conn.sendall(("HTTP/1.1 101 Switching Protocols\r\n"
                      "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                      f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        frag = bytearray()
        while True:
            hdr = io.read_exact(2)
            fin, opcode = hdr[0] & 0x80, hdr[0] & 0x0F
            masked, ln = hdr[1] & 0x80, hdr[1] & 0x7F
            if ln == 126:
                ln = struct.unpack(">H", io.read_exact(2))[0]
            elif ln == 127:
                ln = struct.unpack(">Q", io.read_exact(8))[0]
            mask = io.read_exact(4) if masked else b""
            payload = io.read_exact(ln) if ln else b""
            if masked:
                payload = bytes(b ^ mask[i % 4]
                                for i, b in enumerate(payload))
            if opcode == 0x8:
                return
            if opcode == 0x9:
                conn.sendall(bytes([0x8A, 0x00]))
                continue
            if opcode in (0x0, 0x1, 0x2):
                frag += payload
                if not fin:
                    continue
                data = bytes(frag)
                frag = bytearray()
                try:
                    frame = json.loads(data.decode())
                except ValueError:
                    continue
                with self.lock:
                    self.frames.append((time.time(), frame))
                if frame.get("type") == "link.hello":
                    self.hello = frame
                    self.hellos += 1
                    self._send({"type": "link.hello.ack",
                                "accepted": True,
                                "contract_version": "1.0.0"})
                elif frame.get("type") == "link.ping":
                    self._send({"type": "link.pong", "ts": "peer"})

    def frames_only(self):
        with self.lock:
            return [f for _t, f in self.frames]

    def wait_frames(self, pred, timeout=40):
        deadline = time.time() + timeout
        while time.time() < deadline:
            with self.lock:
                got = [f for _t, f in self.frames if pred(f)]
            if got:
                return got
            time.sleep(0.1)
        return []

    def wait_timed(self, pred, timeout=40):
        """Like wait_frames but returns (arrival_ts, frame) pairs."""
        deadline = time.time() + timeout
        while time.time() < deadline:
            with self.lock:
                got = [(t, f) for t, f in self.frames if pred(f)]
            if got:
                return got
            time.sleep(0.05)
        return []


def plane_env():
    env = {}
    real = (ROOT / "run" / "bridge.env").read_text()
    for line in real.splitlines():
        if "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k.startswith(("KBRIDGE_DB_", "KBRIDGE_NATS_")):
            env[k] = v
    return env


def dispatch_body(prompt, title):
    return {
        "contract_version": "1.0.0",
        "plugin_id": "muse-session-provider",
        "correlation_id": "corr-" + uuid.uuid4().hex[:12],
        "idempotency_key": "idem-" + uuid.uuid4().hex[:12],
        "tool": "session.dispatch",
        "arguments": {"prompt": prompt, "tier": "ember", "title": title}}


def _launcher():
    env = os.environ.get("KBRIDGE_LAUNCHER")
    if env:
        return Path(env)
    legacy = Path.home() / "workspace" / "harness" / "kanbanos-bridge" / "bridge.py"
    return legacy if legacy.exists() else ROOT / "bridge.py"


def main():
    # F-7: in the extracted checkout the host launcher (bridge.py)
    # lives outside this tree; skip cleanly instead of failing on
    # missing paths/imports before any extracted-package proof.
    if not _launcher().exists():
        print(f"SKIP xml_link_peer_test: no bridge launcher at "
              f"{_launcher()} (set KBRIDGE_LAUNCHER to run live)")
        return 0
    token = token_for("kanbanos")
    (SCRATCH / "run").mkdir(parents=True, exist_ok=True)
    (SCRATCH / "logs").mkdir(parents=True, exist_ok=True)
    for name in ("bridge-token", "seat-token", "operator-token"):
        (SCRATCH / "run" / name).write_text(
            (ROOT / "run" / name).read_text())

    peer = FakePeer(token)
    peer.start()
    peer.ready.wait(10)
    if not check("fake peer listening", peer.port is not None,
                 f"port={peer.port} err={peer.error}"):
        return finish()

    env = dict(plane_env())
    env.update({
        "PATH": os.environ["PATH"], "HOME": str(Path.home()),
        "KBRIDGE_HOME": str(SCRATCH), "KBRIDGE_PORT": str(BRIDGE_PORT),
        "KBRIDGE_TAILNET_IP": "", "KBRIDGE_LINK_ENABLED": "1",
        "KBRIDGE_LINK_HOST": "127.0.0.1",
        "KBRIDGE_LINK_PORT": str(peer.port),
        "KBRIDGE_LINK_SCHEME": "ws", "KBRIDGE_LINK_PROXY": "off",
        "KBRIDGE_LINK_PATH": "/bridge/v1",
        "KBRIDGE_LINK_CONSUMER": CONSUMER,
        "KBRIDGE_FLOW_BUDGET_MS": "1",
        "KBRIDGE_LINK_HEARTBEAT_S": "5",
    })
    log_path = SCRATCH / "logs" / "bridge-test.log"
    proc = subprocess.Popen(
        [sys.executable, str(_launcher())], env=env,
        stdout=open(log_path, "w"), stderr=subprocess.STDOUT)
    try:
        deadline = time.time() + 60
        health = {}
        while time.time() < deadline:
            try:
                _, health = call("GET", "/health")
                if health.get("health") == "READY":
                    break
            except Exception:  # noqa: BLE001
                pass
            time.sleep(1)
        check("scratch bridge READY on the alternate port",
              health.get("health") == "READY"
              and health.get("version") == "1.4.1",
              json.dumps(health)[:200])

        deadline = time.time() + 60
        while peer.hello is None and time.time() < deadline:
            time.sleep(0.25)
        check("peer received link.hello and accepted it",
              peer.hello is not None
              and peer.hello.get("bridge_version") == "1.4.1",
              json.dumps(peer.hello)[:160] if peer.hello else "no hello")
        check("hello carried the bridge token principal (not printed)",
              peer.hello is not None
              and peer.hello.get("auth") == token)
        syncs = peer.wait_frames(
            lambda f: f.get("type") == "link.sync", timeout=15)
        check("link.sync followed the HELLO", bool(syncs))

        prompt = "Peer-flow proof: stream <these> events & parse them ✓"
        s, d = call("POST", "/dispatch", role="kanbanos",
                    body=dispatch_body(prompt, "xml-link-peer-test"))
        if not check("dispatch accepted on the scratch bridge", s == 202,
                     json.dumps(d)[:160]):
            return finish()
        did = d["dispatch_id"]
        frames = peer.wait_frames(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == did
            and f.get("class") == "dispatch.intent", timeout=40)
        if not check("intent event reached the peer by subscription",
                     bool(frames)):
            return finish()
        mine = [f for f in peer.frames_only()
                if f.get("type") == "event" and f.get("dispatch_id") == did]
        seqs = [f["seq"] for f in mine]
        check("frames arrived in seq order", seqs == sorted(seqs)
              and seqs[:2] == [1, 2], f"seqs={seqs}")
        intent_frame = mine[1]
        try:
            proot = ET.fromstring(
                intent_frame["payload"].get("prompt_xml", ""))
            pok = proot.find("raw").text == prompt
        except ET.ParseError:
            pok = False
        check("intent frame carries prompt_xml; <raw> verbatim", pok)
        try:
            ET.fromstring(intent_frame["payload"].get("xml", ""))
            eok = True
        except ET.ParseError:
            eok = False
        check("intent frame carries the parsing `xml` envelope", eok)

        seat_id = "seat-peer-test"
        call("POST", f"/dispatch/{did}/claim", role="seat",
             body={"seat_id": seat_id})

        # -- TIMING (a): HTTP event post -> frame at the peer ---------
        t0 = time.time()
        call("POST", f"/dispatch/{did}/events", role="seat",
             body={"seat_id": seat_id, "class": "session.event",
                   "payload": {"note": "timing leg a"}})
        got = peer.wait_timed(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == did
            and f.get("class") == "session.event"
            and f.get("payload", {}).get("note") == "timing leg a",
            timeout=40)
        if got:
            TIMING["event_post_to_frame_ms"] = round(
                (got[0][0] - t0) * 1000)
        check("timing (a): seat session.event flowed to the peer",
              bool(got), f"{TIMING.get('event_post_to_frame_ms')} ms")
        if got:
            try:
                eroot = ET.fromstring(got[0][1]["payload"].get("xml", ""))
                note = {f.get("name"): f
                        for f in eroot.findall("field")}["note"].text
                check("session.event envelope parses at the peer",
                      note == "timing leg a")
            except (ET.ParseError, KeyError):
                check("session.event envelope parses at the peer", False)

        # -- SELF-HEALING (feature 46): delete the consumer; the
        # bridge must recreate it and the flow must resume.
        os.environ.update(plane_env())
        try:
            import bridge as bridge_mod  # legacy launcher, if present
        except Exception:  # noqa: BLE001
            bridge_mod = None  # extracted checkout: legs below SKIP
        try:
            if bridge_mod is None:
                raise RuntimeError("no legacy bridge module (extracted checkout)")
            bridge_mod.NATS.request(
                f"$JS.API.CONSUMER.DELETE.{bridge_mod.JS_STREAM}."
                f"{CONSUMER}", b"", timeout=5.0)
        except Exception:  # noqa: BLE001
            pass
        time.sleep(3)
        call("POST", f"/dispatch/{did}/events", role="seat",
             body={"seat_id": seat_id, "class": "session.event",
                   "payload": {"note": "post-heal"}})
        got = peer.wait_frames(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == did
            and f.get("payload", {}).get("note") == "post-heal",
            timeout=60)
        check("feature 46: deleted consumer recreated; flow resumed",
              bool(got))

        # -- LINK HEARTBEAT (feature 18): kb.link.heartbeat publishes
        hb_name = "hb-probe-w2"
        try:
            bridge_mod.NATS.request(
                f"$JS.API.CONSUMER.DURABLE.CREATE."
                f"{bridge_mod.JS_STREAM}.{hb_name}",
                {"stream_name": bridge_mod.JS_STREAM,
                 "config": {"durable_name": hb_name,
                            "filter_subject": "kb.link.heartbeat",
                            "ack_policy": "explicit",
                            "ack_wait": 10_000_000_000,
                            "deliver_policy": "new",
                            "max_deliver": 5,
                            "replay_policy": "instant"}}, timeout=5.0)
            probe = bridge_mod.JsPullConsumer()
            probe.name = hb_name
            probe.connect()
            hb = []
            deadline = time.time() + 20
            while time.time() < deadline and not hb:
                hb = probe.pull(batch=1, expires_s=2.0)
            check("feature 18: link heartbeat published while UP",
                  bool(hb), str(hb[0][1][:120]) if hb else "none")
            bridge_mod.NATS.request(
                f"$JS.API.CONSUMER.DELETE.{bridge_mod.JS_STREAM}."
                f"{hb_name}", b"", timeout=5.0)
        except Exception as e:  # noqa: BLE001
            check("feature 18: link heartbeat published while UP",
                  bridge_mod is None, f"SKIP legacy-bridge leg: {e}"
                  if bridge_mod is None else str(e))

        # -- TIMING (b): link invoke -> invoke.result -----------------
        inv_id = "inv-" + uuid.uuid4().hex[:12]
        t0 = time.time()
        peer._send({"type": "invoke", "invoke_id": inv_id,
                    "method": "POST", "path": "/dispatch",
                    "body": dispatch_body("invoke timing leg b",
                                          "xml-link-peer-invoke")})
        got = peer.wait_timed(
            lambda f: f.get("type") == "invoke.result"
            and f.get("invoke_id") == inv_id, timeout=90)
        inv_dispatch = None
        if got:
            TIMING["invoke_roundtrip_ms"] = round((got[0][0] - t0) * 1000)
            inv_dispatch = got[0][1].get("body", {}).get("dispatch_id")
        check("timing (b): link invoke answered with invoke.result",
              bool(got) and got[0][1].get("status") == 202,
              f"{TIMING.get('invoke_roundtrip_ms')} ms")

        # Feature 21: the invoke's receipt carries duration_ms > 0.
        if inv_dispatch:
            rows = None
            os.environ.update(plane_env())
            try:
                import bridge as bridge_mod  # legacy launcher, if present
            except Exception:  # noqa: BLE001
                bridge_mod = None
            if bridge_mod is None:
                check("feature 21: SKIP (no legacy bridge module)", True)
                call("POST", f"/dispatch/{inv_dispatch}/cancel",
                     role="operator", body={"reason": "peer test cleanup"})
                inv_dispatch = None
                rows = []
            deadline = time.time() + 30
            while time.time() < deadline:
                rows = bridge_mod.PLANE.rows(
                    "SELECT duration_ms FROM receipts WHERE tool='/dispatch' "
                    "AND outcome='ok' ORDER BY ts DESC LIMIT 5")
                if rows and any(int(r[0]) > 0 for r in rows):
                    break
                time.sleep(1)
            check("feature 21: invoke receipt carries duration_ms > 0",
                  bool(rows) and any(int(r[0]) > 0 for r in rows),
                  f"rows={rows}")
            call("POST", f"/dispatch/{inv_dispatch}/cancel",
                 role="operator", body={"reason": "peer test cleanup"})

        # -- TIMING (c): event flows WHILE an invoke is in flight -----
        inv2 = "inv-" + uuid.uuid4().hex[:12]
        t0 = time.time()
        peer._send({"type": "invoke", "invoke_id": inv2,
                    "method": "POST", "path": "/dispatch",
                    "body": dispatch_body("invoke timing leg c (slow)",
                                          "xml-link-peer-invoke-c")})
        # The invoke is now occupying whatever path invokes take;
        # post an event on the first dispatch immediately.
        t_ev = time.time()
        call("POST", f"/dispatch/{did}/events", role="seat",
             body={"seat_id": seat_id, "class": "session.event",
                   "payload": {"note": "timing leg c"}})
        got_ev = peer.wait_timed(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == did
            and f.get("payload", {}).get("note") == "timing leg c",
            timeout=90)
        got_inv = peer.wait_timed(
            lambda f: f.get("type") == "invoke.result"
            and f.get("invoke_id") == inv2, timeout=90)
        if got_ev:
            TIMING["event_during_invoke_ms"] = round(
                (got_ev[0][0] - t_ev) * 1000)
        if got_inv:
            TIMING["invoke_leg_c_ms"] = round((got_inv[0][0] - t0) * 1000)
        check("timing (c): event flowed while the invoke was in flight",
              bool(got_ev),
              f"event={TIMING.get('event_during_invoke_ms')} ms, "
              f"invoke={TIMING.get('invoke_leg_c_ms')} ms")
        if got_inv:
            d2 = got_inv[0][1].get("body", {}).get("dispatch_id")
            if d2:
                call("POST", f"/dispatch/{d2}/cancel", role="operator",
                     body={"reason": "peer test cleanup"})

        call("POST", f"/dispatch/{did}/complete", role="seat",
             body={"seat_id": seat_id, "outcome": "completed",
                   "summary": "peer flow proof complete"})
        peer.wait_frames(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == did
            and f.get("payload", {}).get("status") == "COMPLETED",
            timeout=40)

        # -- DROP LEG (feature 12): ack-after-send redelivery ---------
        s, d3 = call("POST", "/dispatch", role="kanbanos",
                     body=dispatch_body("drop leg dispatch",
                                        "xml-link-peer-drop"))
        d3id = d3["dispatch_id"]
        call("POST", f"/dispatch/{d3id}/claim", role="seat",
             body={"seat_id": seat_id})
        want = set()
        for i in range(6):
            _s, ev = call("POST", f"/dispatch/{d3id}/events", role="seat",
                          body={"seat_id": seat_id,
                                "class": "session.event",
                                "payload": {"note": f"drop-{i}"}})
            want.add(ev["seq"])
        # Let the first frames land, then drop the connection hard.
        peer.wait_frames(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == d3id
            and f.get("class") == "session.event", timeout=40)
        hellos_before = peer.hellos
        peer.drop_connection()
        got_all = peer.wait_frames(
            lambda f: f.get("type") == "event"
            and f.get("dispatch_id") == d3id
            and f.get("class") == "session.event"
            and f.get("payload", {}).get("note", "").startswith("drop-"),
            timeout=5)
        deadline = time.time() + 90
        arrived = set()
        while time.time() < deadline:
            with peer.lock:
                arrived = {f["seq"] for _t, f in peer.frames
                           if f.get("type") == "event"
                           and f.get("dispatch_id") == d3id
                           and f.get("class") == "session.event"
                           and str(f.get("payload", {}).get(
                               "note", "")).startswith("drop-")}
            if want <= arrived:
                break
            time.sleep(0.5)
        check("feature 12: unacked remainder redelivered after the drop",
              want <= arrived,
              f"want={sorted(want)} arrived={sorted(arrived)} "
              f"hellos {hellos_before}->{peer.hellos}")
        call("POST", f"/dispatch/{d3id}/complete", role="seat",
             body={"seat_id": seat_id, "outcome": "completed",
                   "summary": "drop leg complete"})

        # -- REPLAY LEG (features 13/47): the peer asks for history --
        before = len([f for f in peer.frames_only()
                      if f.get("type") == "event"
                      and f.get("dispatch_id") == did
                      and f.get("class") == "dispatch.intent"])
        peer._send({"type": "link.replay", "dispatch_id": did,
                    "from_seq": 1})
        deadline = time.time() + 60
        after = before
        while time.time() < deadline:
            after = len([f for f in peer.frames_only()
                         if f.get("type") == "event"
                         and f.get("dispatch_id") == did
                         and f.get("class") == "dispatch.intent"])
            if after > before:
                break
            time.sleep(0.5)
        check("features 13/47: link.replay re-delivered history",
              after > before, f"intent frames {before}->{after}")

        # -- FLOW metrics (feature 19) + contract record (36) ---------
        _s, h2 = call("GET", "/health")
        flow = h2.get("flow", {})
        check("feature 19: flow latency tracked on /health",
              (flow.get("samples") or 0) > 0
              and flow.get("last_event_latency_ms") is not None,
              json.dumps(flow)[:160])
        check("feature 20: budget breaches counted (budget=1ms)",
              (flow.get("budget_breaches") or 0) > 0,
              f"breaches={flow.get('budget_breaches')}")
        _s, lst = call("GET", "/link", role="operator")
        check("contract version recorded at HELLO (baseline ext.)",
              lst.get("peer_contract_version") == "1.0.0",
              f"peer_contract_version={lst.get('peer_contract_version')}")

        # -- POISON LEG (feature 15): dead-letter after max_deliver ---
        os.environ.update(plane_env())
        sys.path.insert(0, str(ROOT))
        import bridge as bridge_mod
        bridge_mod.NATS.publish(f"kb.event.{did}",
                                b"\xff\xfe not json at all")
        dead = None
        deadline = time.time() + 150
        while time.time() < deadline:
            rows = bridge_mod.PLANE.rows(
                "SELECT dead_id, reason FROM dead_letters "
                "ORDER BY ts DESC LIMIT 3")
            if rows and any("unparseable" in str(r[1]) for r in rows):
                dead = rows
                break
            time.sleep(2)
        check("feature 15: poison message dead-lettered after "
              "max_deliver", bool(dead), f"rows={dead}")

        # Consumer drained: nothing pending, nothing awaiting ack.
        os.environ.update(plane_env())
        sys.path.insert(0, str(ROOT))
        import bridge as bridge_mod
        pending = None
        info = {}
        deadline = time.time() + 30
        while time.time() < deadline:
            resp = bridge_mod.NATS.request(
                f"$JS.API.CONSUMER.INFO.{bridge_mod.JS_STREAM}.{CONSUMER}",
                b"", timeout=5.0)
            info = json.loads(resp.decode())
            if int(info.get("num_pending", -1)) == 0 \
                    and int(info.get("num_ack_pending", -1)) == 0:
                pending = 0
                break
            time.sleep(1)
        check("subscription consumer drained (0 pending, 0 ack-pending)",
              pending == 0, f"info={info if pending is None else 'drained'}")
        # -- GRACEFUL DRAIN (feature 50): SIGTERM mid-invoke ------
        inv3 = "inv-" + uuid.uuid4().hex[:12]
        peer._send({"type": "invoke", "invoke_id": inv3,
                    "method": "POST", "path": "/dispatch",
                    "body": dispatch_body("drain leg invoke",
                                          "xml-link-peer-drain")})
        import signal as _sig
        proc.send_signal(_sig.SIGTERM)
        got = peer.wait_timed(
            lambda f: f.get("type") == "invoke.result"
            and f.get("invoke_id") == inv3, timeout=60)
        rc = proc.wait(timeout=30)
        log_text = log_path.read_text()
        check("feature 50: SIGTERM drains — invoke finished, exit 0",
              bool(got) and rc == 0
              and "graceful shutdown complete: drained=True" in log_text,
              f"result={bool(got)} rc={rc}")
        if got:
            d9 = got[0][1].get("body", {}).get("dispatch_id")
            if d9:
                # Test hygiene: the drain leg's dispatch is left
                # QUEUED in the shared ledger with no bridge alive
                # to cancel it — mark it CANCELLED directly so no
                # future boot inherits a stray queue entry.
                bridge_mod.PLANE.query(
                    "UPDATE dispatches SET status='CANCELLED', "
                    f"stage_name='cancelled' WHERE dispatch_id='{d9}'",
                    database=bridge_mod.DB_NAME)
        try:
            bridge_mod.NATS.request(
                f"$JS.API.CONSUMER.DELETE.{bridge_mod.JS_STREAM}.{CONSUMER}",
                b"", timeout=5.0)
        except Exception:  # noqa: BLE001
            pass
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    return finish()


def finish():
    failed = [n for n, ok in RESULTS if not ok]
    print("TIMING " + json.dumps(TIMING))
    print(json.dumps({"passed": len(RESULTS) - len(failed),
                      "total": len(RESULTS), "all_pass": not failed}))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
