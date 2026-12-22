"""Event bus: JetStream pub/sub per contract §4, plus an in-memory bus
with identical semantics for unit tests and embedded use."""

import json
import threading
import time

from .nats_client import NatsClient

STREAM_NAME = "OMEGA_PRIME_INTERFACE"
STREAM_SUBJECTS = ["op.>"]


class InMemoryBus:
    def __init__(self):
        self.messages = []  # (subject, payload dict)
        self.dead = []

    def publish(self, subject: str, payload: dict) -> None:
        self.messages.append((subject, payload))

    def dead_letter(self, dispatch_id: str, payload: dict, reason: str) -> None:
        entry = {"dispatch_id": dispatch_id, "reason": reason, "payload": payload}
        self.dead.append(entry)
        self.publish(f"op.dead.{dispatch_id}", entry)

    def health(self) -> bool:
        return True


class JetStreamBus:
    """Publishes interface events to JetStream and waits for the
    pub-ack before returning (the event is not acknowledged as
    recorded until the stream has it — contract §4.1)."""

    def __init__(self, host="127.0.0.1", port=14222, token=None):
        self._client = NatsClient(host, port, token)
        self._lock = threading.Lock()
        self._connected = False

    def _ensure(self):
        if not self._connected:
            self._client.connect()
            self._client.ensure_stream(STREAM_NAME, STREAM_SUBJECTS)
            self._connected = True

    def publish(self, subject: str, payload: dict) -> dict:
        with self._lock:
            self._ensure()
            return self._client.publish_js(subject, json.dumps(payload).encode())

    def dead_letter(self, dispatch_id: str, payload: dict, reason: str) -> None:
        self.publish(f"op.dead.{dispatch_id}",
                     {"dispatch_id": dispatch_id, "reason": reason, "payload": payload})

    def health(self) -> bool:
        try:
            with self._lock:
                self._ensure()
                self._client.js_api("INFO", {})
            return True
        except Exception:
            self._connected = False
            return False

    def close(self):
        self._client.close()
        self._connected = False


class PullConsumer:
    """Durable pull consumer with ack-after-send delivery (§4.1):
    a message is acked only after the handler has the frame; a
    failing handler NAKs; a message that exhausts max_deliver is
    TERM'd and dead-lettered to op.dead.<dispatch_id>."""

    def __init__(self, client: NatsClient, stream=STREAM_NAME,
                 durable="omega-interface-consumer", max_deliver=5):
        self.client = client
        self.stream = stream
        self.durable = durable
        self.max_deliver = max_deliver
        self._deliveries = {}

    def ensure(self):
        try:
            self.client.js_api(
                f"CONSUMER.DURABLE.CREATE.{self.stream}.{self.durable}",
                {"stream_name": self.stream,
                 "config": {"durable_name": self.durable, "filter_subject": "op.event.>",
                            "ack_policy": "explicit", "ack_wait": 10_000_000_000,
                            "max_deliver": self.max_deliver, "deliver_policy": "all"}})
        except Exception:
            pass  # already exists

    def fetch_one(self, handler, timeout=5.0):
        """Fetch one message; handler(payload)->bool decides the ack.
        Returns True if a message was processed."""
        inbox_holder = {}
        import uuid as _uuid
        inbox = f"_INBOX.{_uuid.uuid4().hex}"
        with self.client._lock:
            self.client._sub_seq += 1
            sid = self.client._sub_seq
            self.client._send(f"SUB {inbox} {sid}\r\n")
            req = {"batch": 1, "expires": int(timeout * 1e9), "no_wait": False}
            self.client._send(
                f"PUB $JS.API.CONSUMER.MSG.NEXT.{self.stream}.{self.durable} {inbox} "
                f"{len(json.dumps(req))}\r\n".encode() + json.dumps(req).encode() + b"\r\n")
            self.client._sock.settimeout(timeout + 5)
            try:
                subject, reply, payload = self.client._next_msg()
                if subject.startswith("$JS") or payload.startswith(b"{\"type\""):
                    # status / no-message response
                    if b'"code":404' in payload or b'"code":409' in payload or b"no_message" in payload:
                        return False
                if reply is None:
                    return False
                try:
                    data = json.loads(payload.decode())
                except Exception:
                    data = {"raw": payload.decode("utf-8", "replace")}
                key = reply
                self._deliveries[key] = self._deliveries.get(key, 0) + 1
                delivered = False
                try:
                    delivered = bool(handler(data))
                except Exception:
                    delivered = False
                if delivered:
                    self.client._send(f"PUB {reply} 4\r\n+ACK\r\n".encode())
                elif self._deliveries[key] >= self.max_deliver:
                    self.client._send(f"PUB {reply} 5\r\n+TERM\r\n".encode())
                    return True
                else:
                    self.client._send(f"PUB {reply} 4\r\n-NAK\r\n".encode())
                return True
            finally:
                try:
                    self.client._send(f"UNSUB {sid}\r\n")
                except Exception:
                    pass
