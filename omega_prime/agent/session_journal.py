"""JSONL journals for the PA-9 session-engine logs (Wave 6 wiring).

Wave 5 ported pa-core's session-engine *mechanics* into the core
(`DecisionLog`, `CompactionTraceLog` — append-only, in-memory) and
deliberately left the host side behind them to this wave: the JSONL
journals that make those logs durable. This module is that host side.

Each journal is an append-only JSONL file: one JSON object per line,
in exactly the record shape the in-memory log serves, so a journal
replays into a fresh log without translation. Writing is
append-and-flush per record (a crash loses at most the record in
flight); replay tolerates a torn final line (the partial record a
crash interrupted) and refuses a corrupt line anywhere else — a
journal that cannot be trusted is not silently half-read.

The classes wrap the core logs (Rust or fallback, via
`omega_prime.native`), so the mechanics — sequence numbers, the
trace log's 1024-entry bound — stay the core's; this module adds
only persistence.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from omega_prime.native import CompactionTraceLog, DecisionLog


class JournalCorruptError(ValueError):
    """A journal line before the final line is not a valid record."""


def _read_journal(path: Path) -> list[dict]:
    """Read a journal's records. A torn final line (crash mid-append)
    is dropped; corruption anywhere else raises."""
    if not path.is_file():
        return []
    lines = path.read_text(encoding="utf-8").splitlines()
    records: list[dict] = []
    for index, line in enumerate(lines):
        if not line.strip():
            continue
        try:
            record = json.loads(line)
        except ValueError:
            if index == len(lines) - 1:
                break  # torn tail: the append a crash interrupted
            raise JournalCorruptError(
                f"{path}: line {index + 1} is not valid JSON"
            ) from None
        if not isinstance(record, dict):
            raise JournalCorruptError(f"{path}: line {index + 1} is not an object")
        records.append(record)
    return records


class _JsonlAppender:
    def __init__(self, path: str | Path) -> None:
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)

    def append(self, record: dict) -> None:
        line = json.dumps(record, separators=(",", ":"), default=str)
        with self.path.open("a", encoding="utf-8") as handle:
            handle.write(line + "\n")
            handle.flush()


class JsonlDecisionLog:
    """A `DecisionLog` persisted to a JSONL journal.

    Same protocol as the core log (`record` / `query` / `len`); every
    record is journaled before it is served, and opening an existing
    journal replays it — sequence numbers continue from the journal,
    never restart (the log is append-only across processes too).
    """

    def __init__(self, path: str | Path) -> None:
        self._journal = _JsonlAppender(path)
        self._log = DecisionLog()
        for record in _read_journal(self._journal.path):
            seq = self._log.record(record["kind"], record.get("detail"))
            if seq != record.get("seq"):
                raise JournalCorruptError(
                    f"{self._journal.path}: replayed seq {seq} != journaled "
                    f"{record.get('seq')}"
                )

    @property
    def path(self) -> Path:
        return self._journal.path

    def record(self, kind: str, detail: Any) -> int:
        seq = self._log.record(kind, detail)
        written = self._log.query()[-1]
        self._journal.append(written)
        return seq

    def query(self, kind: Any = None) -> list:
        return self._log.query(kind)

    def __len__(self) -> int:
        return len(self._log)


class JsonlCompactionTraceLog:
    """A `CompactionTraceLog` persisted to a JSONL journal.

    The core log is bounded (1024 entries, oldest evicted); the
    journal is not — it is the durable record, and replay restores
    the log's live window from the journal's tail.
    """

    def __init__(self, path: str | Path) -> None:
        self._journal = _JsonlAppender(path)
        self._log = CompactionTraceLog()
        for record in _read_journal(self._journal.path):
            self._log.trace(record["phase"], record.get("detail"))

    @property
    def path(self) -> Path:
        return self._journal.path

    def trace(self, phase: str, detail: Any) -> None:
        self._log.trace(phase, detail)
        self._journal.append(self._log.entries()[-1])

    def entries(self) -> list:
        return self._log.entries()

    def __len__(self) -> int:
        return len(self._log)


__all__ = [
    "JournalCorruptError",
    "JsonlCompactionTraceLog",
    "JsonlDecisionLog",
]
