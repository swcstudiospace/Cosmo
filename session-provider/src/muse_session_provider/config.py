"""Provider configuration (census §6 config.py): every value is derived
from the environment exactly as bridge.py derived it — KBRIDGE_HOME,
KBRIDGE_RUN_DIR, KBRIDGE_PORT and the KBRIDGE_DB_* keys keep their
names, defaults and meanings byte-identical."""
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


AEDT = timezone(timedelta(hours=11))


BASE = Path(os.environ.get("KBRIDGE_HOME", Path.home() / "workspace" / "harness" / "kanbanos-bridge"))


RUN = Path(os.environ.get("KBRIDGE_RUN_DIR", str(BASE / "run")))


LOGS = BASE / "logs"


PORT = int(os.environ.get("KBRIDGE_PORT", "18743"))


TAILNET_IP = os.environ.get("KBRIDGE_TAILNET_IP", "").strip()


CONTRACT_VERSION = "1.0.0"


PROVIDER_ID = "muse-session-provider"


PLUGIN_ID = PROVIDER_ID


MAX_IN_FLIGHT = 3


MAX_PER_HOUR = 10


ROSTER = [
    {"tier": "ember", "role": "default"},
    {"tier": "wonder", "role": "escalation-only", "requires_reason": True},
    {"tier": "haiku", "role": "budget"},
    {"tier": "spark", "role": "budget"},
]


IN_FLIGHT_STATES = ("QUEUED", "CLAIMED", "RUNNING", "WAITING_HITL")


TERMINAL_STATES = ("COMPLETED", "FAILED", "CANCELLED")


STARTED_AT = time.time()


BRIDGE_VERSION = "1.4.1"


HITL_TIMEOUT_S = int(os.environ.get("KBRIDGE_HITL_TIMEOUT_S", "3600"))


HITL_STALE_S = int(os.environ.get("KBRIDGE_HITL_STALE_S", "900"))


XML_VALIDATE = os.environ.get("KBRIDGE_XML_VALIDATE", "1") == "1"


FLOW_LAGGED_PENDING = int(os.environ.get(
    "KBRIDGE_FLOW_LAGGED_PENDING", "500"))


MAX_PROMPT_BYTES = int(os.environ.get("KBRIDGE_MAX_PROMPT_BYTES", "65536"))


MAX_EVENT_BYTES = int(os.environ.get("KBRIDGE_MAX_EVENT_BYTES", "16384"))


MAX_STEER_BYTES = int(os.environ.get("KBRIDGE_MAX_STEER_BYTES", "16384"))


DB_URL = os.environ.get("KBRIDGE_DB_URL", "http://127.0.0.1:8000/v1/query")


DB_NAME = os.environ.get("KBRIDGE_DB_NAME", "kanbanos_bridge")


DB_USER = os.environ.get("KBRIDGE_DB_USER", "root")


DB_PASSWORD_FILE = os.environ.get("KBRIDGE_DB_PASSWORD_FILE", "")


DB_ROLE = os.environ.get("KBRIDGE_DB_ROLE", "")


