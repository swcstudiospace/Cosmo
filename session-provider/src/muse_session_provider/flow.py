"""Flow interface (census I-2): the provider's JetStream leg behind a
protocol + adapter. The Nats client stays host-side in W2 (Q-4);
NatsFlowAdapter wraps it and delegates."""
import base64
import collections
import hashlib
import json
import os
import queue
import re
import socket
import ssl
import struct
import threading
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as _xml_escape
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import urllib.request
import urllib.error


from typing import Protocol, runtime_checkable


@runtime_checkable
class FlowPublisher(Protocol):
    """The slice of the flow the provider depends on (I-2)."""

    def js_publish(self, subject, payload): ...
    def request(self, *args, **kwargs): ...
    def stream_state(self): ...


def redact_payload(p):
    """Flow-copy redaction (feature 48): credential-shaped keys and
    sk- value shapes never ride the flow copy."""
    if isinstance(p, dict):
        return {k: ("***" if re.search(r"password|token|secret|api_?key",
                                        str(k), re.I)
                    else redact_payload(v)) for k, v in p.items()}
    if isinstance(p, list):
        return [redact_payload(v) for v in p]
    if isinstance(p, str):
        return re.sub(r"sk-[A-Za-z0-9_-]+", "[REDACTED]", p)
    return p


class EventQueues:
    """Per-dispatch queues with fair round-robin drains (feature 49)."""

    def __init__(self):
        self.q = {}
        self.order = []

    def put(self, did, item):
        if did not in self.q:
            self.q[did] = []
            self.order.append(did)
        self.q[did].append(item)

    def get_round(self, n):
        out = []
        idx = {d: 0 for d in self.order}
        while len(out) < n:
            progressed = False
            for d in self.order:
                if len(out) >= n:
                    break
                if idx[d] < len(self.q[d]):
                    out.append(self.q[d][idx[d]])
                    idx[d] += 1
                    progressed = True
            if not progressed:
                break
        return out


class FlowTracker:
    """Ordering guard + consumer health notes (features 18/46)."""

    def __init__(self):
        self.seq = {}
        self.gaps = 0
        self.redeliveries = 0
        self.consumer_state = "up"

    def note_pulled(self, item):
        d, s = item["dispatch_id"], item["seq"]
        prev = self.seq.get(d)
        if prev is not None:
            if s <= prev:
                self.redeliveries += 1
                return
            if s > prev + 1:
                self.gaps += 1
        self.seq[d] = s

    def note_consumer_failure(self, exc):
        self.consumer_state = "degraded"

    def note_consumer_ok(self):
        self.consumer_state = "up"

    def status(self):
        return {"ordering_gaps": self.gaps,
                "redeliveries": self.redeliveries,
                "consumer_state": self.consumer_state}


class NatsFlowAdapter:
    """FlowPublisher over the host-side Nats client (drop-in NATS)."""

    def __init__(self, client):
        object.__setattr__(self, "_client", client)

    def __getattr__(self, name):
        return getattr(object.__getattribute__(self, "_client"), name)

    def __setattr__(self, name, value):
        if name == "_client":
            object.__setattr__(self, name, value)
        else:
            setattr(object.__getattribute__(self, "_client"), name, value)

    def js_publish(self, subject, payload):
        return self._client.js_publish(subject, payload)

    def stream_state(self):
        return self._client.stream_state()
