"""Pure-Python implementations of the native-core protocol.

The fallback is a supported configuration, not a degradation
(pyo3-contract.md §6): the loop-engine fallback *is* the landed
``RunHandle`` from ``omega_prime/agent/conversation_loop.py``, adapted
to the dict-shaped protocol the binding uses, and the event-log
fallback is a list-backed implementation of the same semantics the
Rust `EventLog` documents (sequence numbers from 1, bounded capacity
evicts the oldest and counts the drop).

Origin-default rule (shared with the Rust core): a steer submitted
without an origin label takes the credential-bound channel label —
``"operator"`` when allowed, else the first allowed origin — and a
prompt takes ``"untrusted"``. The token, never the label, authorizes.
"""

from __future__ import annotations

import builtins
from collections import deque
from typing import Any

from omega_prime.agent.conversation_loop import PromptItem, PromptStatus, RunHandle

_SCRIPTED_EXCEPTIONS: dict[str, type[Exception]] = {}


def _scripted_error(error_type: str, message: str) -> Exception:
    """Build an exception whose recorded name is ``error_type``.

    The Rust scripted model formats a fail step as the string
    ``"<type>: <message>"``; the Python handle records a raised
    exception as ``f"{type(exc).__name__}: {exc}"``. Raising a real
    exception class with the script's type name keeps the two records
    byte-identical.
    """
    cls = _SCRIPTED_EXCEPTIONS.get(error_type)
    if cls is None:
        candidate = getattr(builtins, error_type, None)
        if isinstance(candidate, type) and issubclass(candidate, Exception):
            cls = candidate
        else:
            cls = type(error_type, (Exception,), {})
        _SCRIPTED_EXCEPTIONS[error_type] = cls
    return cls(message)


class FallbackScriptedModel:
    """Deterministic model driver; the same script data the Rust
    `ScriptedModel` consumes (port matrix PA-5). Steps:
    ``{"do": "upper"}``, ``{"do": "identity"}``,
    ``{"do": "return", "value": ...}``,
    ``{"do": "fail", "type": ..., "message": ...}``.
    """

    def __init__(self, script: Any) -> None:
        if not isinstance(script, (list, tuple)):
            raise ValueError("invalid script: expected a list of steps")
        self._steps: deque = deque()
        for step in script:
            if not isinstance(step, dict) or step.get("do") not in (
                "upper",
                "identity",
                "return",
                "fail",
            ):
                raise ValueError(f"invalid script: bad step {step!r}")
            self._steps.append(step)
        self._seen: list[str] = []

    def run(self, item: Any) -> Any:
        text = item["text"] if isinstance(item, dict) else item.text
        self._seen.append(text)
        if not self._steps:
            raise _scripted_error("RuntimeError", "scripted model exhausted")
        step = self._steps.popleft()
        action = step["do"]
        if action == "upper":
            return text.upper()
        if action == "identity":
            return text
        if action == "return":
            return step.get("value")
        raise _scripted_error(
            str(step.get("type", "RuntimeError")), str(step.get("message", ""))
        )

    __call__ = run

    def seen(self) -> list[str]:
        return list(self._seen)


def item_dict(item: PromptItem) -> dict[str, Any]:
    """The contract payload shape for one item."""
    return {
        "text": item.text,
        "kind": item.kind,
        "item_id": item.item_id,
        "status": str(item.status),
        "result": item.result,
        "error": item.error,
        "submitted_at": item.submitted_at,
        "origin": item.origin,
    }


def _default_origin(kind: str, allowed: tuple[str, ...]) -> str:
    if kind == "steer":
        if "operator" in allowed:
            return "operator"
        if allowed:
            return sorted(allowed)[0]
    return "untrusted"


class FallbackLoopEngine:
    """The loop-engine protocol over the landed Python `RunHandle`."""

    def __init__(
        self,
        runner: Any = None,
        *,
        run_id: str | None = None,
        max_consecutive_steers: int = 3,
        allowed_steer_origins: Any = ("operator", "host"),
        steer_token: str | None = None,
    ) -> None:
        self._allowed = tuple(allowed_steer_origins)
        self._runner: Any = None
        self._handle = RunHandle(
            runner=None,
            run_id=run_id,
            allowed_steer_origins=self._allowed,
            max_consecutive_steers=max_consecutive_steers,
            steer_token=steer_token,
        )
        self._items: dict[str, PromptItem] = {}
        self.set_runner(runner)

    # -- runner plumbing -------------------------------------------------
    def _adapted_runner(self, item: PromptItem) -> Any:
        runner = self._runner
        if isinstance(runner, FallbackScriptedModel):
            return runner.run(item)
        return runner(item_dict(item))

    def set_runner(self, runner: Any) -> None:
        self._runner = runner
        self._handle.runner = None if runner is None else self._adapted_runner

    # -- protocol ---------------------------------------------------------
    def submit(
        self,
        text: str,
        *,
        kind: str = "prompt",
        origin: str | None = None,
        steer_token: str | None = None,
        item_id: str | None = None,
    ) -> dict[str, Any]:
        resolved = origin if origin is not None else _default_origin(kind, self._allowed)
        if item_id is None:
            item = self._handle.submit(
                text, kind=kind, origin=resolved, steer_token=steer_token
            )
        else:
            item = self._handle.submit(
                PromptItem(text=text, kind=kind, item_id=item_id, origin=resolved),
                origin=resolved,
                steer_token=steer_token,
            )
        self._items[item.item_id] = item
        return item_dict(item)

    def run_next(self) -> dict[str, Any] | None:
        item = self._handle.run_next()
        return None if item is None else item_dict(item)

    def drain(self) -> list[dict[str, Any]]:
        return [item_dict(item) for item in self._handle.drain()]

    def resume(self) -> list[dict[str, Any]]:
        return [item_dict(item) for item in self._handle.resume()]

    def pause(self) -> None:
        self._handle.pause()

    def finish(self, reason: str = "completed") -> dict[str, Any]:
        before = {i.item_id: i.status for i in self._items.values()}
        finished = self._handle.finish(reason)
        cancelled = [
            item_dict(item)
            for item in self._items.values()
            if item.status is PromptStatus.CANCELLED
            and before.get(item.item_id) is not PromptStatus.CANCELLED
        ]
        return {"finished": finished, "cancelled": cancelled}

    def cancel_all(self, reason: str = "cancelled") -> list[dict[str, Any]]:
        before = {i.item_id: i.status for i in self._items.values()}
        self._handle.queue.cancel_all(reason)
        return [
            item_dict(item)
            for item in self._items.values()
            if item.status is PromptStatus.CANCELLED
            and before.get(item.item_id) is not PromptStatus.CANCELLED
        ]

    def poll_events(
        self, after_seq: int = 0, max: int | None = None
    ) -> list[dict[str, Any]]:
        events = self._handle.events[after_seq:]
        if max is not None:
            events = events[:max]
        return [
            {
                "seq": after_seq + offset + 1,
                "kind": event.kind,
                "run_id": event.run_id,
                "detail": event.detail,
                "at": event.at,
            }
            for offset, event in enumerate(events)
        ]

    @property
    def state(self) -> str:
        return str(self._handle.state)

    @property
    def run_id(self) -> str:
        return self._handle.run_id

    @property
    def finish_reason(self) -> str | None:
        return self._handle.finish_reason

    def pending_len(self) -> int:
        return len(self._handle.queue)

    def events_cursor(self) -> int:
        return len(self._handle.events)

    def item(self, item_id: str) -> dict[str, Any] | None:
        found = self._items.get(item_id)
        return None if found is None else item_dict(found)


class FallbackEventLog:
    """List-backed event log with the Rust log's semantics."""

    def __init__(self, capacity: int | None = None) -> None:
        self._capacity = capacity or 0
        self._events: list[tuple[int, dict[str, Any]]] = []
        self._next_seq = 1
        self._dropped = 0

    def append(self, event: dict[str, Any]) -> int:
        seq = self._next_seq
        self._next_seq += 1
        if self._capacity > 0:
            while len(self._events) >= self._capacity:
                self._events.pop(0)
                self._dropped += 1
        self._events.append((seq, dict(event)))
        return seq

    def drain(
        self, after_seq: int = 0, max: int | None = None
    ) -> list[dict[str, Any]]:
        out = [
            {"seq": seq, **event} for seq, event in self._events if seq > after_seq
        ]
        if max is not None:
            out = out[:max]
        return out

    def cursor(self) -> int:
        return self._next_seq - 1

    def dropped_count(self) -> int:
        return self._dropped

    def __len__(self) -> int:
        return len(self._events)
