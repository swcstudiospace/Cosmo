"""Transcript observability stats (Wave 5 row E-7, Evot direct port).

Evot records a run's shape as a family of typed stat events riding
the transcript: each event has a stable ``kind`` string (for
serialization, grep and jq), converts to a flat transcript item
(``{"kind": ..., "data": {...}}``), and decodes back — with unknown
kinds and schema mismatches decoding to ``None``, never an error, so
a newer writer never breaks an older reader.

This is the direct Python port of that family (``stats.rs``), plus a
small in-memory log with the aggregations a run report needs.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

KIND_LLM_CALL_STARTED = "llm_call_started"
KIND_LLM_CALL_RETRY = "llm_call_retry"
KIND_LLM_CALL_COMPLETED = "llm_call_completed"
KIND_TOOL_FINISHED = "tool_finished"
KIND_COMPACTION_STARTED = "context_compaction_started"
KIND_COMPACTION_COMPLETED = "context_compaction_completed"
KIND_RUN_FINISHED = "run_finished"


@dataclass(frozen=True)
class LlmCallStarted:
    turn: int
    attempt: int
    model: str
    message_count: int = 0
    system_prompt_tokens: int = 0
    tool_definition_tokens: int = 0

    kind = KIND_LLM_CALL_STARTED


@dataclass(frozen=True)
class LlmCallRetry:
    turn: int
    attempt: int
    max_retries: int
    delay_ms: int
    error: str

    kind = KIND_LLM_CALL_RETRY


@dataclass(frozen=True)
class LlmCallCompleted:
    turn: int
    attempt: int
    usage: dict[str, Any] = field(default_factory=dict)
    error: str | None = None
    context_window: int = 0
    stop_reason: str = ""

    kind = KIND_LLM_CALL_COMPLETED


@dataclass(frozen=True)
class ToolFinished:
    tool_call_id: str
    tool_name: str
    result_tokens: int = 0
    duration_ms: int = 0
    is_error: bool = False

    kind = KIND_TOOL_FINISHED


@dataclass(frozen=True)
class ContextCompactionStarted:
    reason: str
    message_count: int = 0
    estimated_tokens: int = 0
    budget_tokens: int = 0
    context_window: int = 0
    will_retry: bool = False

    kind = KIND_COMPACTION_STARTED


@dataclass(frozen=True)
class ContextCompactionCompleted:
    reason: str
    result: str = ""
    context_window: int = 0
    will_retry: bool = False

    kind = KIND_COMPACTION_COMPLETED


@dataclass(frozen=True)
class RunFinished:
    usage: dict[str, Any] = field(default_factory=dict)
    turn_count: int = 0
    duration_ms: int = 0
    transcript_count: int = 0

    kind = KIND_RUN_FINISHED


StatsEvent = (
    LlmCallStarted
    | LlmCallRetry
    | LlmCallCompleted
    | ToolFinished
    | ContextCompactionStarted
    | ContextCompactionCompleted
    | RunFinished
)

_CLASSES: dict[str, type] = {
    KIND_LLM_CALL_STARTED: LlmCallStarted,
    KIND_LLM_CALL_RETRY: LlmCallRetry,
    KIND_LLM_CALL_COMPLETED: LlmCallCompleted,
    KIND_TOOL_FINISHED: ToolFinished,
    KIND_COMPACTION_STARTED: ContextCompactionStarted,
    KIND_COMPACTION_COMPLETED: ContextCompactionCompleted,
    KIND_RUN_FINISHED: RunFinished,
}

_REQUIRED: dict[str, tuple[str, ...]] = {
    KIND_LLM_CALL_STARTED: ("turn", "attempt", "model"),
    KIND_LLM_CALL_RETRY: ("turn", "attempt", "max_retries", "delay_ms", "error"),
    KIND_LLM_CALL_COMPLETED: ("turn", "attempt"),
    KIND_TOOL_FINISHED: ("tool_call_id", "tool_name"),
    KIND_COMPACTION_STARTED: ("reason",),
    KIND_COMPACTION_COMPLETED: ("reason",),
    KIND_RUN_FINISHED: (),
}


def kind_str(event: StatsEvent) -> str:
    return event.kind


def to_item(event: StatsEvent) -> dict[str, Any]:
    """Flatten to the transcript item shape: ``kind`` + ``data``."""
    data = {
        name: getattr(event, name)
        for name in event.__dataclass_fields__
    }
    return {"kind": event.kind, "data": data}


def try_from_item(item: Any) -> StatsEvent | None:
    """Decode an item back to its typed event. ``None`` for non-stat
    items, unknown kinds, or schema mismatches — a reader must never
    fail on a stat it does not understand."""
    if not isinstance(item, dict):
        return None
    cls = _CLASSES.get(item.get("kind"))
    if cls is None:
        return None
    data = item.get("data")
    if not isinstance(data, dict):
        return None
    if any(name not in data for name in _REQUIRED[item["kind"]]):
        return None
    known = {name: data[name] for name in cls.__dataclass_fields__ if name in data}
    try:
        return cls(**known)
    except TypeError:
        return None


class StatsLog:
    """An append-only run of stat events with report aggregations."""

    def __init__(self) -> None:
        self._events: list[StatsEvent] = []

    def record(self, event: StatsEvent) -> None:
        self._events.append(event)

    def record_item(self, item: Any) -> bool:
        event = try_from_item(item)
        if event is None:
            return False
        self._events.append(event)
        return True

    def events(self, kind: str | None = None) -> list[StatsEvent]:
        if kind is None:
            return list(self._events)
        return [event for event in self._events if event.kind == kind]

    def items(self) -> list[dict[str, Any]]:
        return [to_item(event) for event in self._events]

    def summary(self) -> dict[str, Any]:
        completed = self.events(KIND_LLM_CALL_COMPLETED)
        tools = self.events(KIND_TOOL_FINISHED)
        usage: dict[str, Any] = {}
        for event in self.events(KIND_RUN_FINISHED):
            usage = event.usage  # type: ignore[attr-defined]
        if not usage:
            for event in completed:
                for key, value in event.usage.items():  # type: ignore[attr-defined]
                    if isinstance(value, (int, float)):
                        usage[key] = usage.get(key, 0) + value
        return {
            "llm_calls": len(completed),
            "llm_retries": len(self.events(KIND_LLM_CALL_RETRY)),
            "llm_errors": sum(1 for e in completed if e.error),  # type: ignore[attr-defined]
            "tool_calls": len(tools),
            "tool_errors": sum(1 for t in tools if t.is_error),  # type: ignore[attr-defined]
            "compactions": len(self.events(KIND_COMPACTION_STARTED)),
            "usage": usage,
        }

    def __len__(self) -> int:
        return len(self._events)
