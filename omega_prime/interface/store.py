"""Durable ledger for interface-owned records (contract §1.2, §4).

The production ledger is the plane (Databend via the tunnels); this
SQLite-backed ledger is the service's local durable store with the
same record classes and single-writer discipline, used where the
service runs embedded and in tests. Plane reachability is enforced
separately by the service's fail-closed health gate (§11): when the
plane is required and unreachable, dispatch acceptance refuses before
any write is acknowledged.
"""

import json
import sqlite3
import threading
import time


class SqliteLedger:
    def __init__(self, path: str):
        self.path = path
        self._lock = threading.Lock()
        self._db = sqlite3.connect(path, check_same_thread=False)
        self._db.row_factory = sqlite3.Row
        with self._lock, self._db:
            self._db.executescript(
                """
                CREATE TABLE IF NOT EXISTS dispatches(
                    dispatch_id TEXT PRIMARY KEY, record TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS idempotency(
                    key TEXT PRIMARY KEY, dispatch_id TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS events(
                    dispatch_id TEXT NOT NULL, seq INTEGER NOT NULL,
                    record TEXT NOT NULL, PRIMARY KEY(dispatch_id, seq));
                CREATE TABLE IF NOT EXISTS hitl(
                    hitl_id TEXT PRIMARY KEY, record TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS receipts(record TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS refusals(record TEXT NOT NULL);
                """
            )

    # -- dispatches -------------------------------------------------
    def put_dispatch(self, record: dict) -> None:
        with self._lock, self._db:
            self._db.execute(
                "INSERT OR REPLACE INTO dispatches VALUES (?,?)",
                (record["dispatch_id"], json.dumps(record)),
            )
            if record.get("idempotency_key"):
                self._db.execute(
                    "INSERT OR IGNORE INTO idempotency VALUES (?,?)",
                    (record["idempotency_key"], record["dispatch_id"]),
                )

    def get_dispatch(self, dispatch_id: str):
        row = self._db.execute(
            "SELECT record FROM dispatches WHERE dispatch_id=?", (dispatch_id,)
        ).fetchone()
        return json.loads(row["record"]) if row else None

    def by_idempotency(self, key: str):
        row = self._db.execute(
            "SELECT dispatch_id FROM idempotency WHERE key=?", (key,)
        ).fetchone()
        return self.get_dispatch(row["dispatch_id"]) if row else None

    def all_dispatches(self) -> list:
        return [
            json.loads(r["record"])
            for r in self._db.execute("SELECT record FROM dispatches ORDER BY rowid")
        ]

    # -- events -------------------------------------------------------
    def append_event(self, dispatch_id: str, record: dict) -> int:
        with self._lock, self._db:
            row = self._db.execute(
                "SELECT COALESCE(MAX(seq),0)+1 AS n FROM events WHERE dispatch_id=?",
                (dispatch_id,),
            ).fetchone()
            seq = int(row["n"])
            record = {**record, "seq": seq}
            self._db.execute(
                "INSERT INTO events VALUES (?,?,?)",
                (dispatch_id, seq, json.dumps(record)),
            )
            return seq

    def events(self, dispatch_id: str) -> list:
        return [
            json.loads(r["record"])
            for r in self._db.execute(
                "SELECT record FROM events WHERE dispatch_id=? ORDER BY seq",
                (dispatch_id,),
            )
        ]

    # -- hitl ---------------------------------------------------------
    def put_hitl(self, record: dict) -> None:
        with self._lock, self._db:
            self._db.execute(
                "INSERT OR REPLACE INTO hitl VALUES (?,?)",
                (record["hitl_id"], json.dumps(record)),
            )

    def get_hitl(self, hitl_id: str):
        row = self._db.execute(
            "SELECT record FROM hitl WHERE hitl_id=?", (hitl_id,)
        ).fetchone()
        return json.loads(row["record"]) if row else None

    def hitl_for_dispatch(self, dispatch_id: str) -> list:
        return [
            json.loads(r["record"])
            for r in self._db.execute("SELECT record FROM hitl")
            if json.loads(r["record"])["dispatch_id"] == dispatch_id
        ]

    # -- receipts / refusals -------------------------------------------
    def add_receipt(self, record: dict) -> None:
        with self._lock, self._db:
            self._db.execute("INSERT INTO receipts VALUES (?)", (json.dumps(record),))

    def receipts(self) -> list:
        return [json.loads(r["record"]) for r in self._db.execute("SELECT record FROM receipts")]

    def add_refusal(self, record: dict) -> None:
        with self._lock, self._db:
            self._db.execute("INSERT INTO refusals VALUES (?)", (json.dumps(record),))

    def refusals(self) -> list:
        return [json.loads(r["record"]) for r in self._db.execute("SELECT record FROM refusals")]


def now_ts() -> float:
    return time.time()
