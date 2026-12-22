"""Minimal raw-protocol NATS / JetStream client (contract §4).

The repo carries no NATS client library and the gate forbids new
unvetted dependencies, so this client speaks the wire protocol
directly over a socket — the same pattern the KanbanOS bridge's
proven raw client uses. It implements exactly what the interface
needs: CONNECT with token auth, PUB with JetStream pub-ack, JS API
requests, pull-consumer fetch, and +ACK / +NAK / +TERM replies.
"""

import json
import socket
import threading
import time
import uuid


class NatsError(Exception):
    pass


class NatsClient:
    def __init__(self, host="127.0.0.1", port=14222, token=None, timeout=10.0):
        self.host, self.port, self.token, self.timeout = host, port, token, timeout
        self._sock = None
        self._buf = b""
        self._lock = threading.Lock()
        self._inboxes = {}
        self._sub_seq = 0

    def connect(self):
        self._sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        self._sock.settimeout(self.timeout)
        line = self._read_line()
        if not line.startswith("INFO"):
            raise NatsError(f"no INFO from server: {line[:80]}")
        connect = {"verbose": False, "pedantic": False, "name": "omega-prime-interface",
                   "lang": "python", "version": "1.0.0", "headers": True}
        if self.token:
            connect["auth_token"] = self.token
        self._send(f"CONNECT {json.dumps(connect)}\r\n")
        return self

    def close(self):
        try:
            if self._sock:
                self._sock.close()
        finally:
            self._sock = None

    # -- wire helpers ---------------------------------------------------
    def _send(self, data):
        if isinstance(data, str):
            data = data.encode()
        self._sock.sendall(data)

    def _read_line(self) -> str:
        while b"\r\n" not in self._buf:
            chunk = self._sock.recv(65536)
            if not chunk:
                raise NatsError("connection closed")
            self._buf += chunk
        line, self._buf = self._buf.split(b"\r\n", 1)
        return line.decode("utf-8", "replace")

    def _read_n(self, n: int) -> bytes:
        while len(self._buf) < n + 2:
            chunk = self._sock.recv(65536)
            if not chunk:
                raise NatsError("connection closed")
            self._buf += chunk
        out, self._buf = self._buf[:n], self._buf[n + 2:]
        return out

    def _next_msg(self):
        """Return (subject, reply, payload) for the next MSG, answering PINGs."""
        while True:
            line = self._read_line()
            if line == "PING":
                self._send("PONG\r\n")
                continue
            if line.startswith("-ERR"):
                raise NatsError(line)
            if line.startswith("MSG "):
                parts = line.split(" ")
                subject, sid = parts[1], parts[2]
                if len(parts) == 4:
                    reply, size = None, int(parts[3])
                else:
                    reply, size = parts[3], int(parts[4])
                return subject, reply, self._read_n(size)
            if line.startswith("HMSG "):
                parts = line.split(" ")
                subject = parts[1]
                if len(parts) == 5:
                    reply, hsize, size = None, int(parts[3]), int(parts[4])
                else:
                    reply, hsize, size = parts[3], int(parts[4]), int(parts[5])
                raw = self._read_n(size)
                return subject, reply, raw[hsize:]

    # -- API --------------------------------------------------------------
    def request(self, subject: str, payload: bytes, timeout=None) -> bytes:
        with self._lock:
            self._sub_seq += 1
            sid = self._sub_seq
            inbox = f"_INBOX.{uuid.uuid4().hex}"
            self._send(f"SUB {inbox} {sid}\r\n")
            self._send(f"PUB {subject} {inbox} {len(payload)}\r\n".encode() + payload + b"\r\n")
            self._sock.settimeout(timeout or self.timeout)
            try:
                _, _, data = self._next_msg()
                return data
            finally:
                self._send(f"UNSUB {sid}\r\n")

    def js_api(self, route: str, body: dict) -> dict:
        raw = self.request(f"$JS.API.{route}", json.dumps(body).encode())
        out = json.loads(raw.decode())
        if out.get("type") == "io.nats.jetstream.api.v1.error_response" or "error" in out:
            err = out.get("error", {})
            raise NatsError(f"JS API {route}: {err.get('description', out)}")
        return out

    def publish_js(self, subject: str, payload: bytes) -> dict:
        """Publish and wait for the JetStream pub-ack (ack-after-publish)."""
        raw = self.request(subject, payload)
        return json.loads(raw.decode())

    def ensure_stream(self, name: str, subjects: list) -> dict:
        try:
            return self.js_api(f"STREAM.CREATE.{name}",
                               {"name": name, "subjects": subjects,
                                "storage": "file", "retention": "limits"})
        except NatsError:
            return self.js_api(f"STREAM.INFO.{name}", {})
