"""Durable SQLite store for Grok Bot Session Provider dispatches and events."""

from __future__ import annotations

import json
import os
import sqlite3
import stat
import threading
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import PROVIDER_ID, PROVIDER_NAME

IN_FLIGHT_STATES = ("queued", "running", "waiting_hitl")
TERMINAL_STATES = ("completed", "failed", "cancelled")
UNDELIVERED_STAGES = ("queued", "webhook_retry")


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def _restrict_path(path: Path, mode: int) -> None:
    try:
        os.chmod(path, mode)
    except OSError:
        pass


class DispatchStore:
    """Thread-safe SQLite store for work orders, events, and HITL questions."""

    def __init__(self, db_path: Path):
        self.db_path = Path(db_path)
        parent = self.db_path.parent
        parent.mkdir(parents=True, exist_ok=True)
        _restrict_path(parent, 0o700)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._restrict_db_files()
        self._init_schema()
        self._restrict_db_files()

    def close(self) -> None:
        with self._lock:
            self._conn.close()
            self._restrict_db_files()

    def _restrict_db_files(self) -> None:
        for suffix in ("", "-wal", "-shm"):
            path = Path(str(self.db_path) + suffix)
            if path.exists() and not path.is_symlink():
                try:
                    st = os.lstat(path)
                except OSError:
                    continue
                if stat.S_ISREG(st.st_mode):
                    _restrict_path(path, 0o600)

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL")
            self._conn.execute("PRAGMA foreign_keys=ON")
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS dispatches (
                    dispatch_id TEXT PRIMARY KEY,
                    correlation_id TEXT NOT NULL,
                    idempotency_key TEXT NOT NULL UNIQUE,
                    provider TEXT NOT NULL,
                    plugin_id TEXT NOT NULL,
                    caller_json TEXT NOT NULL,
                    title TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    tier TEXT NOT NULL,
                    prompt TEXT NOT NULL,
                    arguments_json TEXT NOT NULL,
                    status TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    claimed_by TEXT NOT NULL DEFAULT '',
                    result_json TEXT,
                    error_code TEXT,
                    error_detail TEXT,
                    transient INTEGER NOT NULL DEFAULT 0,
                    webhook_attempts INTEGER NOT NULL DEFAULT 0,
                    webhook_delivered_at TEXT,
                    version INTEGER NOT NULL DEFAULT 1,
                    created_ts REAL NOT NULL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE INDEX IF NOT EXISTS idx_dispatches_status ON dispatches(status);
                CREATE INDEX IF NOT EXISTS idx_dispatches_created_ts ON dispatches(created_ts);
                CREATE INDEX IF NOT EXISTS idx_dispatches_correlation ON dispatches(correlation_id);

                CREATE TABLE IF NOT EXISTS events (
                    dispatch_id TEXT NOT NULL,
                    seq INTEGER NOT NULL,
                    event_class TEXT NOT NULL,
                    text TEXT,
                    payload_json TEXT NOT NULL,
                    ts TEXT NOT NULL,
                    PRIMARY KEY (dispatch_id, seq),
                    FOREIGN KEY (dispatch_id) REFERENCES dispatches(dispatch_id)
                );

                CREATE TABLE IF NOT EXISTS hitl_questions (
                    hitl_id TEXT PRIMARY KEY,
                    dispatch_id TEXT NOT NULL,
                    question TEXT NOT NULL,
                    choices_json TEXT NOT NULL,
                    status TEXT NOT NULL,
                    answer TEXT,
                    answered_by TEXT,
                    created_at TEXT NOT NULL,
                    answered_at TEXT,
                    FOREIGN KEY (dispatch_id) REFERENCES dispatches(dispatch_id)
                );
                """
            )
            self._conn.commit()
            self._restrict_db_files()

    def get_by_id(self, dispatch_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM dispatches WHERE dispatch_id = ?", (dispatch_id,)
            ).fetchone()
            if row is None:
                return None
            return self._row_to_dict(row)

    def get_by_idempotency_key(self, idempotency_key: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM dispatches WHERE idempotency_key = ?", (idempotency_key,)
            ).fetchone()
            if row is None:
                return None
            return self._row_to_dict(row)

    def arguments_for(self, dispatch_id: str) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT arguments_json FROM dispatches WHERE dispatch_id = ?",
                (dispatch_id,),
            ).fetchone()
            if row is None:
                return None
            parsed = json.loads(row["arguments_json"])
            return parsed if isinstance(parsed, dict) else {}

    def in_flight_count(self) -> int:
        with self._lock:
            placeholders = ",".join("?" for _ in IN_FLIGHT_STATES)
            row = self._conn.execute(
                f"SELECT COUNT(*) AS c FROM dispatches WHERE status IN ({placeholders})",
                IN_FLIGHT_STATES,
            ).fetchone()
            return int(row["c"]) if row else 0

    def hourly_count(self) -> int:
        cutoff = time.time() - 3600.0
        with self._lock:
            row = self._conn.execute(
                "SELECT COUNT(*) AS c FROM dispatches WHERE created_ts >= ? AND stage != 'webhook_unconfigured'",
                (cutoff,),
            ).fetchone()
            return int(row["c"]) if row else 0

    def list_undelivered(self) -> list[dict[str, Any]]:
        """Queued work orders whose webhook has not yet been delivered."""
        with self._lock:
            placeholders = ",".join("?" for _ in UNDELIVERED_STAGES)
            rows = self._conn.execute(
                f"""
                SELECT * FROM dispatches
                WHERE status = 'queued'
                  AND webhook_delivered_at IS NULL
                  AND stage IN ({placeholders})
                ORDER BY created_ts ASC
                """,
                UNDELIVERED_STAGES,
            ).fetchall()
            return [self._row_to_dict(row) for row in rows]

    def list_expired(self, ttl_s: float, now_ts: float | None = None) -> list[dict[str, Any]]:
        cutoff = (now_ts if now_ts is not None else time.time()) - ttl_s
        with self._lock:
            placeholders = ",".join("?" for _ in IN_FLIGHT_STATES)
            rows = self._conn.execute(
                f"""
                SELECT * FROM dispatches
                WHERE status IN ({placeholders}) AND created_ts <= ?
                ORDER BY created_ts ASC
                """,
                (*IN_FLIGHT_STATES, cutoff),
            ).fetchall()
            return [self._row_to_dict(row) for row in rows]

    def create_dispatch(
        self,
        *,
        correlation_id: str,
        idempotency_key: str,
        caller: dict[str, Any],
        title: str,
        reason: str,
        tier: str,
        prompt: str,
        arguments: dict[str, Any],
        status: str = "queued",
        stage: str = "queued",
        error_code: str | None = None,
        error_detail: str | None = None,
        transient: bool = False,
    ) -> tuple[dict[str, Any], bool]:
        """Insert a dispatch or return the existing one for idempotency_key.

        Returns (dispatch_dict, created_bool).
        """
        with self._lock:
            existing = self.get_by_idempotency_key(idempotency_key)
            if existing is not None:
                return existing, False

            dispatch_id = "gb-dsp-" + uuid.uuid4().hex[:12]
            now_iso = utc_now_iso()
            now_ts = time.time()
            self._conn.execute(
                """
                INSERT INTO dispatches (
                    dispatch_id, correlation_id, idempotency_key, provider, plugin_id,
                    caller_json, title, reason, tier, prompt, arguments_json,
                    status, stage, claimed_by, result_json, error_code, error_detail,
                    transient, webhook_attempts, webhook_delivered_at, version,
                    created_ts, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '', NULL, ?, ?, ?, 0, NULL, 1, ?, ?, ?)
                """,
                (
                    dispatch_id,
                    correlation_id,
                    idempotency_key,
                    PROVIDER_NAME,
                    PROVIDER_ID,
                    json.dumps(caller, sort_keys=True),
                    title,
                    reason,
                    tier,
                    prompt,
                    json.dumps(arguments, sort_keys=True),
                    status,
                    stage,
                    error_code,
                    error_detail,
                    1 if transient else 0,
                    now_ts,
                    now_iso,
                    now_iso,
                ),
            )
            self._append_event_locked(
                dispatch_id,
                f"dispatch.{status}",
                error_detail if error_detail else None,
                {"status": status, "stage": stage, "correlation_id": correlation_id},
            )
            self._conn.commit()
            self._restrict_db_files()
            created = self.get_by_id(dispatch_id)
            assert created is not None
            return created, True

    def update_dispatch(
        self,
        dispatch_id: str,
        *,
        status: str | None = None,
        stage: str | None = None,
        claimed_by: str | None = None,
        result: dict[str, Any] | None = None,
        error_code: str | None = None,
        error_detail: str | None = None,
        transient: bool | None = None,
        webhook_attempts: int | None = None,
        webhook_delivered_at: str | None = None,
        event_class: str | None = None,
        event_text: str | None = None,
        event_payload: dict[str, Any] | None = None,
        only_if_non_terminal: bool = False,
    ) -> dict[str, Any] | None:
        with self._lock:
            cur = self.get_by_id(dispatch_id)
            if cur is None:
                return None
            if only_if_non_terminal and cur["status"] in TERMINAL_STATES:
                return cur

            new_status = status if status is not None else cur["status"]
            new_stage = stage if stage is not None else cur["stage"]
            new_claimed = claimed_by if claimed_by is not None else cur["claimed_by"]
            new_result_json = (
                json.dumps(result, sort_keys=True)
                if result is not None
                else (json.dumps(cur["result"], sort_keys=True) if cur["result"] is not None else None)
            )
            new_err_code = error_code if error_code is not None else cur["error_code"]
            new_err_detail = error_detail if error_detail is not None else cur["error"]
            new_transient = (1 if transient else 0) if transient is not None else (1 if cur["transient"] else 0)
            new_attempts = webhook_attempts if webhook_attempts is not None else cur["webhook_attempts"]
            new_delivered = (
                webhook_delivered_at
                if webhook_delivered_at is not None
                else cur["webhook_delivered_at"]
            )
            new_version = cur["version"] + 1
            now_iso = utc_now_iso()

            self._conn.execute(
                """
                UPDATE dispatches
                SET status = ?, stage = ?, claimed_by = ?, result_json = ?,
                    error_code = ?, error_detail = ?, transient = ?,
                    webhook_attempts = ?, webhook_delivered_at = ?,
                    version = ?, updated_at = ?
                WHERE dispatch_id = ?
                """,
                (
                    new_status,
                    new_stage,
                    new_claimed,
                    new_result_json,
                    new_err_code,
                    new_err_detail,
                    new_transient,
                    new_attempts,
                    new_delivered,
                    new_version,
                    now_iso,
                    dispatch_id,
                ),
            )
            if event_class:
                self._append_event_locked(
                    dispatch_id,
                    event_class,
                    event_text,
                    event_payload or {"status": new_status, "stage": new_stage},
                )
            self._conn.commit()
            self._restrict_db_files()
            return self.get_by_id(dispatch_id)

    def append_event(
        self,
        dispatch_id: str,
        event_class: str,
        text: str | None = None,
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        with self._lock:
            ev = self._append_event_locked(dispatch_id, event_class, text, payload or {})
            self._conn.commit()
            return ev

    def _append_event_locked(
        self,
        dispatch_id: str,
        event_class: str,
        text: str | None,
        payload: dict[str, Any],
    ) -> dict[str, Any]:
        row = self._conn.execute(
            "SELECT COALESCE(MAX(seq), 0) AS max_seq FROM events WHERE dispatch_id = ?",
            (dispatch_id,),
        ).fetchone()
        seq = int(row["max_seq"]) + 1 if row else 1
        ts = utc_now_iso()
        self._conn.execute(
            """
            INSERT INTO events (dispatch_id, seq, event_class, text, payload_json, ts)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            (dispatch_id, seq, event_class, text, json.dumps(payload, sort_keys=True), ts),
        )
        return {
            "seq": seq,
            "event_class": event_class,
            "text": text,
            "payload": payload,
            "ts": ts,
        }

    def list_events(
        self, dispatch_id: str, after: int = 0, limit: int = 500
    ) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT seq, event_class, text, payload_json, ts
                FROM events
                WHERE dispatch_id = ? AND seq > ?
                ORDER BY seq ASC
                LIMIT ?
                """,
                (dispatch_id, max(0, after), max(1, min(limit, 1000))),
            ).fetchall()
            out = []
            for r in rows:
                out.append(
                    {
                        "seq": int(r["seq"]),
                        "event_class": r["event_class"],
                        "text": r["text"],
                        "payload": json.loads(r["payload_json"]),
                        "ts": r["ts"],
                    }
                )
            return out

    def create_question(
        self, dispatch_id: str, question: str, choices: list[str] | None = None
    ) -> dict[str, Any]:
        with self._lock:
            hitl_id = "gb-hitl-" + uuid.uuid4().hex[:10]
            now_iso = utc_now_iso()
            choices_list = list(choices or [])
            self._conn.execute(
                """
                INSERT INTO hitl_questions (
                    hitl_id, dispatch_id, question, choices_json, status, created_at
                ) VALUES (?, ?, ?, ?, 'pending', ?)
                """,
                (hitl_id, dispatch_id, question, json.dumps(choices_list), now_iso),
            )
            self._conn.commit()
            return {
                "hitl_id": hitl_id,
                "dispatch_id": dispatch_id,
                "question": question,
                "choices": choices_list,
                "status": "pending",
                "answer": None,
                "created_at": now_iso,
                "answered_at": None,
            }

    def answer_question(
        self, dispatch_id: str, hitl_id: str, answer: str, answered_by: str = "operator"
    ) -> dict[str, Any] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM hitl_questions WHERE hitl_id = ? AND dispatch_id = ?",
                (hitl_id, dispatch_id),
            ).fetchone()
            if row is None:
                return None
            if row["status"] != "pending":
                return self._hitl_row_to_dict(row)
            now_iso = utc_now_iso()
            self._conn.execute(
                """
                UPDATE hitl_questions
                SET status = 'answered', answer = ?, answered_by = ?, answered_at = ?
                WHERE hitl_id = ? AND dispatch_id = ?
                """,
                (answer, answered_by, now_iso, hitl_id, dispatch_id),
            )
            self._conn.commit()
            updated = self._conn.execute(
                "SELECT * FROM hitl_questions WHERE hitl_id = ? AND dispatch_id = ?",
                (hitl_id, dispatch_id),
            ).fetchone()
            return self._hitl_row_to_dict(updated) if updated else None

    def _active_question(self, dispatch_id: str) -> dict[str, Any] | None:
        row = self._conn.execute(
            """
            SELECT * FROM hitl_questions
            WHERE dispatch_id = ? AND status = 'pending'
            ORDER BY created_at DESC LIMIT 1
            """,
            (dispatch_id,),
        ).fetchone()
        return self._hitl_row_to_dict(row) if row else None

    def _hitl_row_to_dict(self, row: sqlite3.Row) -> dict[str, Any]:
        return {
            "hitl_id": row["hitl_id"],
            "dispatch_id": row["dispatch_id"],
            "question": row["question"],
            "choices": json.loads(row["choices_json"]),
            "status": row["status"],
            "answer": row["answer"],
            "answered_by": row["answered_by"],
            "created_at": row["created_at"],
            "answered_at": row["answered_at"],
        }

    def _row_to_dict(self, row: sqlite3.Row) -> dict[str, Any]:
        ev_count_row = self._conn.execute(
            "SELECT COUNT(*) AS c FROM events WHERE dispatch_id = ?", (row["dispatch_id"],)
        ).fetchone()
        question = (
            self._active_question(row["dispatch_id"])
            if row["status"] == "waiting_hitl"
            else None
        )
        arguments = json.loads(row["arguments_json"])
        if not isinstance(arguments, dict):
            arguments = {}
        return {
            "dispatch_id": row["dispatch_id"],
            "correlation_id": row["correlation_id"],
            "idempotency_key": row["idempotency_key"],
            "provider": row["provider"],
            "plugin_id": row["plugin_id"],
            "caller": json.loads(row["caller_json"]),
            "title": row["title"],
            "reason": row["reason"],
            "tier": row["tier"],
            "prompt": row["prompt"],
            "arguments": arguments,
            "status": row["status"],
            "stage": row["stage"],
            "claimed_by": row["claimed_by"],
            "result": json.loads(row["result_json"]) if row["result_json"] else None,
            "error_code": row["error_code"],
            "error": row["error_detail"],
            "transient": bool(row["transient"]),
            "webhook_attempts": int(row["webhook_attempts"]),
            "webhook_delivered_at": row["webhook_delivered_at"],
            "question": question,
            "events_count": int(ev_count_row["c"]) if ev_count_row else 0,
            "version": int(row["version"]),
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
            "created_ts": float(row["created_ts"]),
        }
