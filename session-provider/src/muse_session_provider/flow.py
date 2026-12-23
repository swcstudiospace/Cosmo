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
