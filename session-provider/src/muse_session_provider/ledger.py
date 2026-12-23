"""Ledger interface (census I-1): the provider's Databend leg behind a
protocol + adapter. The Plane client itself stays host-side in W2
(Q-4); PlaneLedgerAdapter wraps it and delegates, so provider code
holds the adapter wherever bridge.py held PLANE."""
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

from .config import DB_PASSWORD_FILE


@runtime_checkable
class Ledger(Protocol):
    """The slice of the plane the provider depends on (I-1)."""

    def query(self, sql, database=None): ...
    def rows(self, sql, database=None): ...
    def ensure(self): ...


class PlaneLedgerAdapter:
    """Ledger over the host-side Plane (Databend) client.

    Attribute reads/writes delegate to the wrapped client (plane_check
    sets PLANE.last_error, callers read PLANE.ok), so the adapter is a
    drop-in PLANE for the extracted provider code.
    """

    def __init__(self, client):
        object.__setattr__(self, "_client", client)

    def __getattr__(self, name):
        return getattr(object.__getattribute__(self, "_client"), name)

    def __setattr__(self, name, value):
        if name == "_client":
            object.__setattr__(self, name, value)
        else:
            setattr(object.__getattribute__(self, "_client"), name, value)

    # The Ledger protocol, explicit. A None database means "the
    # client's own default" (Plane.rows/query default to DB_NAME) —
    # it is never forwarded as an explicit None.
    def query(self, sql, database=None):
        if database is None:
            return self._client.query(sql)
        return self._client.query(sql, database=database)

    def rows(self, sql, database=None):
        if database is None:
            return self._client.rows(sql)
        return self._client.rows(sql, database=database)

    def ensure(self):
        return self._client.ensure()


def _db_password():
    if DB_PASSWORD_FILE:
        return Path(DB_PASSWORD_FILE).read_text().strip()
    return os.environ.get("KBRIDGE_DB_PASSWORD", "")


def sql_escape(s):
    return str(s).replace("\\", "\\\\").replace("'", "''")

