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
import json as _json
import math as _math
import time as _time
from collections import deque
from pathlib import Path as _Path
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


# ---------------------------------------------------------------------------
# O-4: tool-argument validation (mirror of omega-core's schema_validate.rs
# + dispatch.rs). The error vocabulary is shared byte-for-byte with the
# Rust side; the conformance suite diffs the two.
# ---------------------------------------------------------------------------

def _json_type(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "boolean"
    if isinstance(value, int):
        return "integer"
    if isinstance(value, float):
        return "integer" if value.is_integer() else "number"
    if isinstance(value, str):
        return "string"
    if isinstance(value, list):
        return "array"
    return "object"


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _fmt_num(value: Any) -> str:
    if isinstance(value, float):
        return repr(value)
    return str(value)


def _type_matches(expected: str, value: Any) -> bool:
    if expected == "integer":
        return _json_type(value) == "integer"
    if expected == "number":
        return _is_number(value)
    return _json_type(value) == expected


def _validate_schema(schema: Any, value: Any, path: str, keep_root: bool) -> None:
    """Raise ValueError with the shared message on the first failure."""
    if not isinstance(schema, dict):
        if schema is False:
            raise ValueError(f"{path}: value is not allowed")
        return

    if "type" in schema:
        expected = schema["type"]
        if isinstance(expected, str):
            names = [expected]
        elif isinstance(expected, list):
            names = [n for n in expected if isinstance(n, str)]
        else:
            names = []
        if names and not any(_type_matches(n, value) for n in names):
            raise ValueError(
                f"{path}: expected {' or '.join(names)}, got {_json_type(value)}"
            )

    if "const" in schema and schema["const"] != value:
        raise ValueError(f"{path}: value does not equal the const value")

    if isinstance(schema.get("enum"), list) and not any(
        option == value for option in schema["enum"]
    ):
        raise ValueError(f"{path}: value is not one of the allowed values")

    if isinstance(schema.get("allOf"), list):
        for sub in schema["allOf"]:
            _validate_schema(sub, value, path, False)
    if isinstance(schema.get("anyOf"), list) and not any(
        _try_validate(sub, value, path) for sub in schema["anyOf"]
    ):
        raise ValueError(f"{path}: value does not match any of the anyOf schemas")
    if isinstance(schema.get("oneOf"), list):
        matches = sum(1 for sub in schema["oneOf"] if _try_validate(sub, value, path))
        if matches != 1:
            raise ValueError(
                f"{path}: value does not match exactly one of the oneOf schemas"
            )
    if "not" in schema and _try_validate(schema["not"], value, path):
        raise ValueError(f"{path}: value matches the forbidden schema")

    if _is_number(value):
        if _is_number(schema.get("minimum")) and value < schema["minimum"]:
            raise ValueError(
                f"{path}: value is less than minimum {_fmt_num(schema['minimum'])}"
            )
        if _is_number(schema.get("maximum")) and value > schema["maximum"]:
            raise ValueError(
                f"{path}: value is greater than maximum {_fmt_num(schema['maximum'])}"
            )
        if _is_number(schema.get("exclusiveMinimum")) and value <= schema["exclusiveMinimum"]:
            raise ValueError(
                f"{path}: value is not greater than exclusiveMinimum "
                f"{_fmt_num(schema['exclusiveMinimum'])}"
            )
        if _is_number(schema.get("exclusiveMaximum")) and value >= schema["exclusiveMaximum"]:
            raise ValueError(
                f"{path}: value is not less than exclusiveMaximum "
                f"{_fmt_num(schema['exclusiveMaximum'])}"
            )

    if isinstance(value, str):
        if isinstance(schema.get("minLength"), int) and len(value) < schema["minLength"]:
            raise ValueError(f"{path}: string shorter than minLength {schema['minLength']}")
        if isinstance(schema.get("maxLength"), int) and len(value) > schema["maxLength"]:
            raise ValueError(f"{path}: string longer than maxLength {schema['maxLength']}")

    if isinstance(value, list):
        if isinstance(schema.get("minItems"), int) and len(value) < schema["minItems"]:
            raise ValueError(f"{path}: fewer than minItems {schema['minItems']} items")
        if isinstance(schema.get("maxItems"), int) and len(value) > schema["maxItems"]:
            raise ValueError(f"{path}: more than maxItems {schema['maxItems']} items")
        item_schema = schema.get("items")
        if isinstance(item_schema, (dict, bool)):
            for index, item in enumerate(value):
                _validate_schema(item_schema, item, f"{path}[{index}]", False)

    if isinstance(value, dict):
        if isinstance(schema.get("required"), list):
            for key in schema["required"]:
                if isinstance(key, str) and key not in value:
                    raise ValueError(f"{path}: missing required property '{key}'")
        properties = schema.get("properties")
        if isinstance(properties, dict):
            for key in sorted(properties):
                if key in value:
                    _validate_schema(properties[key], value[key], f"{path}.{key}", False)
        if "additionalProperties" in schema:
            additional = schema["additionalProperties"]
            known = set(properties) if isinstance(properties, dict) else set()
            for key in sorted(value):
                if key in known:
                    continue
                if additional is False:
                    if not (keep_root and path == "$"):
                        raise ValueError(f"{path}: unknown property '{key}'")
                elif additional is True:
                    continue
                else:
                    _validate_schema(additional, value[key], f"{path}.{key}", False)


def _try_validate(schema: Any, value: Any, path: str) -> bool:
    try:
        _validate_schema(schema, value, path, False)
    except ValueError:
        return False
    return True


_SENTINEL_KEYS = ("__parseError", "__rawJson")


def _strip_sentinels(args: Any) -> Any:
    if isinstance(args, dict) and any(k in args for k in _SENTINEL_KEYS):
        return {k: v for k, v in args.items() if k not in _SENTINEL_KEYS}
    return args


def validate_tool_arguments(
    schema: Any, args: Any, lenient: bool = False, source: str = "parsed"
) -> Any:
    """oh-my-pi's `validateAgentToolArguments`, mirrored from the core."""
    if source not in ("parsed", "payload"):
        raise ValueError(f"unknown argument source: '{source}'")
    if source == "parsed" and isinstance(args, dict) and "__parseError" in args:
        detail = args["__parseError"]
        if not isinstance(detail, str):
            detail = "unknown parse error"
        raise ValueError(f"malformed tool arguments: {detail}")
    try:
        _validate_schema(schema, args, "$", lenient)
    except ValueError:
        if not lenient:
            raise
        return _strip_sentinels(args)
    return _strip_sentinels(args)


# ---------------------------------------------------------------------------
# O-4: wire helpers (mirror of dispatch.rs)
# ---------------------------------------------------------------------------

def _canonical_json(value: Any) -> str:
    import json

    if isinstance(value, dict):
        parts = []
        for key in sorted(value):
            parts.append(
                json.dumps(key, ensure_ascii=False)
                + ":"
                + _canonical_json(value[key])
            )
        return "{" + ",".join(parts) + "}"
    if isinstance(value, list):
        return "[" + ",".join(_canonical_json(item) for item in value) + "]"
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def wire_content_hash(value: Any) -> str:
    data = _canonical_json(value).encode("utf-8")
    digest = 0xCBF29CE484222325
    for byte in data:
        digest ^= byte
        digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    if digest == 0:
        return "0"
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    out = ""
    while digest > 0:
        out = digits[digest % 36] + out
        digest //= 36
    return out


_TOOL_SCHEMA_KEYS = (
    "name",
    "strict",
    "deferLoading",
    "native",
    "customFormat",
    "customWireName",
    "parameters",
)


def same_tool_schemas(left: Any, right: Any) -> bool:
    if not isinstance(left, list) or not isinstance(right, list):
        return False
    if len(left) != len(right):
        return False
    for a, b in zip(left, right, strict=True):
        if not isinstance(a, dict) or not isinstance(b, dict):
            return False
        for key in _TOOL_SCHEMA_KEYS:
            if a.get(key) != b.get(key):
                return False
    return True


def join_additional_context(values: Any) -> str | None:
    seen: set[str] = set()
    kept: list[str] = []
    for value in values if isinstance(values, list) else []:
        if not isinstance(value, str) or not value.strip():
            continue
        key = value.strip()
        if key in seen:
            continue
        seen.add(key)
        kept.append(value)
    return "\n\n".join(kept) if kept else None


# ---------------------------------------------------------------------------
# O-2: pause gate + live steering channel (mirrors of the core state
# machines in pause_gate.rs / live_steer.rs)
# ---------------------------------------------------------------------------

class FallbackPauseGate:
    def __init__(self) -> None:
        import time

        self._time = time.time
        self._user_paused = False
        self._holds = 0
        self._engaged_at: float | None = None
        self._transitions: list[bool] = []

    def _engage(self) -> None:
        if self._engaged_at is None:
            self._engaged_at = self._time()
            self._transitions.append(True)

    def _release_if_unheld(self) -> None:
        if not self.paused() and self._engaged_at is not None:
            self._engaged_at = None
            self._transitions.append(False)

    def paused(self) -> bool:
        return self._user_paused or self._holds > 0

    def user_paused(self) -> bool:
        return self._user_paused

    def holds(self) -> int:
        return self._holds

    def paused_at(self) -> float | None:
        return self._engaged_at if self.paused() else None

    def pause(self) -> bool:
        if self._user_paused:
            return False
        self._user_paused = True
        self._engage()
        return True

    def resume(self) -> float | None:
        if not self._user_paused:
            return None
        self._user_paused = False
        duration = None if self._engaged_at is None else self._time() - self._engaged_at
        self._release_if_unheld()
        return duration

    def hold(self) -> None:
        self._holds += 1
        self._engage()

    def release_hold(self) -> bool:
        if self._holds == 0:
            return False
        self._holds -= 1
        self._release_if_unheld()
        return True

    def transitions(self) -> list[bool]:
        return list(self._transitions)


class FallbackLiveSteerChannel:
    def __init__(self) -> None:
        self._queue: list[str] = []
        self._accepted: list[str] = []
        self._deferred: list[str] = []
        self._outstanding: tuple[int, list[str]] | None = None
        self._next_claim = 1

    def enqueue(self, messages: list[str]) -> None:
        self._queue.extend(messages)

    def queued_len(self) -> int:
        return len(self._queue)

    def accepted_len(self) -> int:
        return len(self._accepted)

    def deferred_len(self) -> int:
        return len(self._deferred)

    def can_claim(self) -> bool:
        return not self._deferred and self._outstanding is None

    def begin_claim(self) -> tuple[int, list[str]] | None:
        if not self.can_claim() or not self._queue:
            return None
        batch = self._queue
        self._queue = []
        claim = self._next_claim
        self._next_claim += 1
        self._outstanding = (claim, list(batch))
        return (claim, batch)

    def _settle(self, claim: int, delivered: bool) -> bool:
        if self._outstanding is None:
            return False
        outstanding_id, batch = self._outstanding
        if outstanding_id != claim:
            return False
        self._outstanding = None
        (self._accepted if delivered else self._deferred).extend(batch)
        return True

    def accept(self, claim: int) -> bool:
        return self._settle(claim, True)

    def reject(self, claim: int) -> bool:
        return self._settle(claim, False)

    def take_accepted(self) -> list[str]:
        out, self._accepted = self._accepted, []
        return out

    def take_deferred(self) -> list[str]:
        out, self._deferred = self._deferred, []
        return out


# ---------------------------------------------------------------------------
# O-1: turn cycle (mirror of turn_cycle.rs)
# ---------------------------------------------------------------------------

class FallbackTurnCycle:
    def __init__(self) -> None:
        self._phase = "needs_model"
        self._pending = 0
        self._started = 0
        self._settled = 0
        self._skipped = 0
        self._turns = 0
        self._rounds = 0
        self._aborting = False

    def phase(self) -> str:
        return self._phase

    def turns(self) -> int:
        return self._turns

    def tool_rounds(self) -> int:
        return self._rounds

    def skipped_tools(self) -> int:
        return self._skipped

    def is_terminal(self) -> bool:
        return self._phase in ("stopped", "aborted")

    def action(self, gate_engaged: bool = False) -> str:
        if self._phase == "needs_model":
            return "parked" if gate_engaged else "call_model"
        if self._phase == "in_model":
            return "call_model"
        if self._phase == "in_tools":
            if self._aborting:
                return "run_tool" if self._started > self._settled else "aborted"
            if gate_engaged and self._started == self._settled:
                return "parked"
            return "run_tool"
        if self._phase == "at_boundary":
            return "boundary"
        if self._phase == "stopped":
            return "stop"
        return "aborted"

    def model_started(self) -> None:
        if self._phase != "needs_model":
            raise RuntimeError(f"model_started in phase {self._phase}")
        self._phase = "in_model"

    def model_done(self, tool_calls: int) -> None:
        if self._phase != "in_model":
            raise RuntimeError(f"model_done in phase {self._phase}")
        self._turns += 1
        if self._aborting:
            self._phase = "aborted"
        elif tool_calls > 0:
            self._pending = tool_calls
            self._started = 0
            self._settled = 0
            self._phase = "in_tools"
        else:
            self._phase = "at_boundary"

    def boundary(
        self, steering_pending: bool = False, followup_pending: bool = False
    ) -> str:
        if self._phase != "at_boundary":
            raise RuntimeError(f"boundary in phase {self._phase}")
        if self._aborting:
            self._phase = "aborted"
            return "stop"
        if steering_pending or followup_pending:
            self._phase = "needs_model"
            return "continue"
        self._phase = "stopped"
        return "stop"

    def tool_started(self) -> None:
        if self._phase != "in_tools":
            raise RuntimeError(f"tool_started in phase {self._phase}")
        if self._aborting:
            raise RuntimeError("tool_started after abort: unstarted calls are skipped")
        if self._started >= self._pending:
            raise RuntimeError("tool_started beyond the round's call count")
        self._started += 1

    def tool_done(self) -> None:
        if self._phase != "in_tools":
            raise RuntimeError(f"tool_done in phase {self._phase}")
        if self._settled >= self._started:
            raise RuntimeError("tool_done with no started call outstanding")
        self._settled += 1
        if self._aborting:
            if self._settled == self._started:
                self._skipped += self._pending - self._started
                self._phase = "aborted"
        elif self._settled == self._pending:
            self._rounds += 1
            self._phase = "needs_model"

    def abort(self) -> None:
        if self._phase in ("stopped", "aborted"):
            return
        if self._phase in ("needs_model", "at_boundary"):
            self._aborting = True
            self._phase = "aborted"
        else:
            self._aborting = True


# ---------------------------------------------------------------------------
# O-4: dispatch round (mirror of dispatch.rs)
# ---------------------------------------------------------------------------

class _CallState:
    __slots__ = ("call", "dispatched", "settled", "verdict")

    def __init__(self, call: dict[str, Any]) -> None:
        self.call = call
        self.verdict: tuple[bool, Any] | None = None
        self.dispatched = False
        self.settled: dict[str, Any] | None = None


class FallbackDispatchRound:
    def __init__(
        self,
        calls: list[dict[str, Any]],
        max_parallel: int = 1,
        timeout_ms: int | None = None,
    ) -> None:
        if max_parallel < 1:
            raise ValueError("max_parallel must be a positive int")
        self._states: list[_CallState] = []
        seen: set[str] = set()
        for raw in calls:
            call = self._normalize_call(raw)
            if call["call_id"] in seen:
                raise ValueError(f"duplicate call_id: '{call['call_id']}'")
            seen.add(call["call_id"])
            self._states.append(_CallState(call))
        self._max_parallel = max_parallel
        self._timeout_ms = timeout_ms

    @staticmethod
    def _normalize_call(raw: Any) -> dict[str, Any]:
        if not isinstance(raw, dict):
            raise ValueError("tool call must be a dict")
        for key in ("call_id", "name"):
            if not isinstance(raw.get(key), str):
                raise ValueError(f"tool call requires a '{key}' string")
        source = raw.get("source", "parsed")
        if source not in ("parsed", "payload"):
            raise ValueError(f"unknown argument source: '{source}'")
        return {
            "call_id": raw["call_id"],
            "name": raw["name"],
            "arguments": raw.get("arguments"),
            "schema": raw.get("schema"),
            "lenient": bool(raw.get("lenient", False)),
            "source": source,
        }

    def _position(self, call_id: str) -> int | None:
        for index, state in enumerate(self._states):
            if state.call["call_id"] == call_id:
                return index
        return None

    def validate_all(self) -> list[dict[str, Any]]:
        out = []
        for state in self._states:
            if state.verdict is None:
                try:
                    args = validate_tool_arguments(
                        state.call["schema"],
                        state.call["arguments"],
                        state.call["lenient"],
                        state.call["source"],
                    )
                    state.verdict = (True, args)
                except ValueError as exc:
                    state.verdict = (False, str(exc))
                    state.settled = {
                        "call_id": state.call["call_id"],
                        "name": state.call["name"],
                        "outcome": "invalid",
                        "result": None,
                        "error": str(exc),
                        "elapsed_ms": 0,
                    }
            ok, payload = state.verdict
            out.append(
                {
                    "call_id": state.call["call_id"],
                    "ok": ok,
                    "args": payload if ok else None,
                    "error": None if ok else payload,
                }
            )
        return out

    def validated_args(self, call_id: str) -> Any:
        index = self._position(call_id)
        if index is None:
            return None
        verdict = self._states[index].verdict
        return verdict[1] if verdict and verdict[0] else None

    def in_flight(self) -> int:
        return sum(1 for s in self._states if s.dispatched and s.settled is None)

    def pending_count(self) -> int:
        return sum(
            1
            for s in self._states
            if s.verdict and s.verdict[0] and not s.dispatched and s.settled is None
        )

    def next_batch(self) -> list[str]:
        slots = self._max_parallel - self.in_flight()
        out = []
        for state in self._states:
            if slots <= 0:
                break
            if (
                state.verdict
                and state.verdict[0]
                and not state.dispatched
                and state.settled is None
            ):
                state.dispatched = True
                out.append(state.call["call_id"])
                slots -= 1
        return out

    def _settle_inner(
        self,
        call_id: str,
        outcome: str,
        result: Any,
        error: str | None,
        elapsed_ms: int,
    ) -> dict[str, Any]:
        index = self._position(call_id)
        if index is None:
            raise ValueError(f"unknown call_id: '{call_id}'")
        state = self._states[index]
        if state.verdict is None:
            raise RuntimeError(f"call '{call_id}' has not been validated")
        if not state.verdict[0]:
            raise RuntimeError(f"call '{call_id}' is invalid and cannot settle")
        if state.settled is not None:
            raise RuntimeError(f"call '{call_id}' is already settled")
        if not state.dispatched:
            raise RuntimeError(f"call '{call_id}' has not been dispatched")
        if self._timeout_ms is not None and elapsed_ms > self._timeout_ms:
            outcome, result = "timeout", None
            error = (
                f"tool call timed out after {self._timeout_ms} ms "
                f"(took {elapsed_ms} ms)"
            )
        state.settled = {
            "call_id": state.call["call_id"],
            "name": state.call["name"],
            "outcome": outcome,
            "result": result,
            "error": error,
            "elapsed_ms": elapsed_ms,
        }
        return dict(state.settled)

    def settle(self, call_id: str, result: Any, elapsed_ms: int = 0) -> dict[str, Any]:
        return self._settle_inner(call_id, "ok", result, None, elapsed_ms)

    def fail(self, call_id: str, error: str, elapsed_ms: int = 0) -> dict[str, Any]:
        return self._settle_inner(call_id, "error", None, error, elapsed_ms)

    def abort(self, call_id: str, reason: str = "aborted") -> bool:
        index = self._position(call_id)
        if index is None:
            return False
        state = self._states[index]
        if not (state.verdict and state.verdict[0]) or state.settled is not None:
            return False
        state.settled = {
            "call_id": state.call["call_id"],
            "name": state.call["name"],
            "outcome": "aborted",
            "result": None,
            "error": reason,
            "elapsed_ms": 0,
        }
        return True

    def abort_all(self, reason: str = "aborted") -> int:
        count = 0
        for state in self._states:
            if self.abort(state.call["call_id"], reason):
                count += 1
        return count

    def is_complete(self) -> bool:
        return all(s.settled is not None for s in self._states)

    def assemble(self) -> list[dict[str, Any]]:
        if not self.is_complete():
            raise RuntimeError("dispatch round is not complete")
        return [dict(s.settled) for s in self._states]  # type: ignore[arg-type]

    def summary(self) -> dict[str, Any]:
        counts = {"ok": 0, "error": 0, "timeout": 0, "aborted": 0, "invalid": 0}
        settled = 0
        total_elapsed = 0
        for state in self._states:
            if state.settled is not None:
                settled += 1
                total_elapsed += state.settled["elapsed_ms"]
                counts[state.settled["outcome"]] += 1
        return {
            "total": len(self._states),
            "settled": settled,
            **counts,
            "total_elapsed_ms": total_elapsed,
        }


# ---------------------------------------------------------------------------
# O-5: diff + edit primitives (mirrors of primitives/diff.rs, edit.rs)
# ---------------------------------------------------------------------------

def _line_tokens(text: str) -> list[str]:
    tokens = []
    start = 0
    for index, ch in enumerate(text):
        if ch == "\n":
            tokens.append(text[start : index + 1])
            start = index + 1
    if start < len(text):
        tokens.append(text[start:])
    return tokens


def _intern(old: list[str], new: list[str]) -> tuple[list[int], list[int]]:
    ids: dict[str, int] = {}

    def assign(token: str) -> int:
        if token not in ids:
            ids[token] = len(ids)
        return ids[token]

    return [assign(t) for t in old], [assign(t) for t in new]


def _myers_ops(old: list[int], new: list[int]) -> list[str]:
    n, m = len(old), len(new)
    if n == 0 and m == 0:
        return []
    if n == 0:
        return ["insert"] * m
    if m == 0:
        return ["delete"] * n
    max_d = n + m
    offset = max_d
    width = 2 * max_d + 1
    v = [0] * width
    v[offset + 1] = 0
    trace: list[list[int]] = []
    found_d = None
    for d in range(max_d + 1):
        trace.append(list(v))
        k = -d
        while k <= d:
            if k == -d or (k != d and v[k - 1 + offset] < v[k + 1 + offset]):
                x = v[k + 1 + offset]
            else:
                x = v[k - 1 + offset] + 1
            y = x - k
            while x < n and y < m and old[x] == new[y]:
                x += 1
                y += 1
            v[k + offset] = x
            if x >= n and y >= m:
                found_d = d
                break
            k += 2
        if found_d is not None:
            break
    assert found_d is not None
    ops: list[str] = []
    x, y = n, m
    for d in range(found_d, 0, -1):
        prev_v = trace[d]
        k = x - y
        if k == -d or (k != d and prev_v[k - 1 + offset] < prev_v[k + 1 + offset]):
            prev_k = k + 1
        else:
            prev_k = k - 1
        prev_x = prev_v[prev_k + offset]
        prev_y = prev_x - prev_k
        while x > prev_x and y > prev_y:
            ops.append("equal")
            x -= 1
            y -= 1
        if x == prev_x:
            ops.append("insert")
            y -= 1
        else:
            ops.append("delete")
            x -= 1
    while x > 0 and y > 0:
        ops.append("equal")
        x -= 1
        y -= 1
    ops.reverse()
    return ops


def diff_changes(old: str, new: str) -> list[dict[str, Any]]:
    old_tokens = _line_tokens(old)
    new_tokens = _line_tokens(new)
    old_ids, new_ids = _intern(old_tokens, new_tokens)
    ops = _myers_ops(old_ids, new_ids)
    changes: list[dict[str, Any]] = []
    oi = ni = 0
    for op in ops:
        if changes and changes[-1]["_op"] == op:
            change = changes[-1]
        else:
            change = {"value": "", "count": 0, "added": op == "insert",
                      "removed": op == "delete", "_op": op}
            changes.append(change)
        if op == "insert":
            change["value"] += new_tokens[ni]
            ni += 1
        elif op == "delete":
            change["value"] += old_tokens[oi]
            oi += 1
        else:
            change["value"] += new_tokens[ni]
            oi += 1
            ni += 1
        change["count"] += 1
    for change in changes:
        del change["_op"]
    return changes


def structured_patch(old: str, new: str, context: int = 3) -> list[dict[str, Any]]:
    old_tokens = _line_tokens(old)
    new_tokens = _line_tokens(new)
    old_ids, new_ids = _intern(old_tokens, new_tokens)
    ops = _myers_ops(old_ids, new_ids)
    # Per-line ops with positions: (kind, old_index, new_index)
    lines: list[tuple[str, int | None, int | None]] = []
    oi = ni = 0
    for op in ops:
        if op == "insert":
            lines.append((op, None, ni))
            ni += 1
        elif op == "delete":
            lines.append((op, oi, None))
            oi += 1
        else:
            lines.append((op, oi, ni))
            oi += 1
            ni += 1
    changed = [i for i, line in enumerate(lines) if line[0] != "equal"]
    if not changed:
        return []
    groups: list[tuple[int, int]] = []
    start = end = changed[0]
    for index in changed[1:]:
        if index - end - 1 > 2 * context:
            groups.append((start, end))
            start = index
        end = index
    groups.append((start, end))

    hunks = []
    for group_start, group_end in groups:
        frm = max(0, group_start - context)
        to = min(group_end + context, len(lines) - 1)
        window = lines[frm : to + 1]
        old_count = sum(1 for line in window if line[1] is not None)
        new_count = sum(1 for line in window if line[2] is not None)
        if window[0][1] is not None:
            old_before = window[0][1]
        else:
            old_before = sum(1 for line in lines[:frm] if line[1] is not None)
        if window[0][2] is not None:
            new_before = window[0][2]
        else:
            new_before = sum(1 for line in lines[:frm] if line[2] is not None)
        old_start = old_before if old_count == 0 else old_before + 1
        new_start = new_before if new_count == 0 else new_before + 1
        body = []
        for kind, old_index, new_index in window:
            if kind == "equal":
                token, row_kind = old_tokens[old_index], "context"  # type: ignore[index]
            elif kind == "delete":
                token, row_kind = old_tokens[old_index], "removed"  # type: ignore[index]
            else:
                token, row_kind = new_tokens[new_index], "added"  # type: ignore[index]
            if token.endswith("\n"):
                body.append({"kind": row_kind, "text": token[:-1]})
            else:
                body.append({"kind": row_kind, "text": token})
                body.append({"kind": "no_newline", "text": None})
        hunks.append(
            {
                "old_start": old_start,
                "old_lines": old_count,
                "new_start": new_start,
                "new_lines": new_count,
                "lines": body,
            }
        )
    return hunks


def _range_text(start: int, count: int) -> str:
    return f"{start}" if count == 1 else f"{start},{count}"


def unified_diff(
    old: str, new: str, context: int = 3, old_label: str = "a", new_label: str = "b"
) -> str:
    hunks = structured_patch(old, new, context)
    if not hunks:
        return ""
    out = [f"--- {old_label}\n+++ {new_label}\n"]
    prefix = {"context": " ", "removed": "-", "added": "+"}
    for hunk in hunks:
        out.append(
            f"@@ -{_range_text(hunk['old_start'], hunk['old_lines'])} "
            f"+{_range_text(hunk['new_start'], hunk['new_lines'])} @@\n"
        )
        for line in hunk["lines"]:
            if line["kind"] == "no_newline":
                out.append("\\ No newline at end of file\n")
            else:
                out.append(f"{prefix[line['kind']]}{line['text']}\n")
    return "".join(out)


def _detect_line_ending(content: str) -> str:
    lf = content.find("\n")
    if lf == -1:
        return "lf"
    crlf = content.find("\r\n")
    if crlf != -1 and crlf < lf:
        return "crlf"
    return "lf"


def apply_edit(content: str, old_text: str, new_text: str) -> str:
    if not old_text:
        raise ValueError("edit target must be non-empty")
    ending = _detect_line_ending(content)
    normalized = content.replace("\r\n", "\n")
    target = old_text.replace("\r\n", "\n")
    replacement = new_text.replace("\r\n", "\n")
    count = 0
    from_index = 0
    while True:
        found = normalized.find(target, from_index)
        if found == -1:
            break
        count += 1
        from_index = found + 1
    if count == 0:
        raise ValueError("edit target not found")
    if count > 1:
        raise ValueError(f"edit target is not unique: {count} matches")
    edited = normalized.replace(target, replacement, 1)
    return edited if ending == "lf" else edited.replace("\n", "\r\n")


# ---------------------------------------------------------------------------
# Wave 5 surfaces — pure-Python mirrors of the Rust modules, same
# protocol and same outputs (outcomes and error messages
# byte-identical). Rows: O-6 compact, E-2/PA-6 retry, E-4 spill,
# PA-6 sse, PA-4 abort, PA-2/PA-3 response, PA-9 session engine,
# E-3 tool registry.
# ---------------------------------------------------------------------------

# -- O-6: compaction mechanics -------------------------------------------

SUPERSEDED_NOTICE = "[Superseded by a newer read of this file]"
USELESS_NOTICE = "[Uneventful result elided]"
MIN_PRUNE_TOKENS = 50
MESSAGE_OVERHEAD_TOKENS = 4


def estimate_text_tokens(text: str) -> int:
    return -(-len(text) // 4)


def _content_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        out = []
        for block in content:
            if not isinstance(block, dict):
                continue
            kind = block.get("type")
            if kind == "text":
                out.append(block.get("text", ""))
            elif kind == "toolCall":
                out.append(block.get("name", ""))
                if "arguments" in block:
                    out.append(
                        _json.dumps(
                            block["arguments"],
                            sort_keys=True,
                            separators=(",", ":"),
                            ensure_ascii=False,
                        )
                    )
            elif kind == "thinking":
                out.append(block.get("thinking", ""))
        return "".join(out)
    return ""


def compact_count_message(message: Any) -> int:
    content = message.get("content") if isinstance(message, dict) else None
    return estimate_text_tokens(_content_text(content)) + MESSAGE_OVERHEAD_TOKENS


def _calculate_context_tokens(usage: dict) -> int:
    get = lambda key: usage.get(key, 0) or 0  # noqa: E731
    if "contextTokens" in usage and usage["contextTokens"] is not None:
        return max(0, usage["contextTokens"])
    orch = usage.get("orchestration") or {}
    orch_total = (
        (orch.get("input", 0) or 0)
        + (orch.get("output", 0) or 0)
        + (orch.get("cacheRead", 0) or 0)
    )
    total = get("totalTokens")
    raw = total if total != 0 else get("input") + get("output") + get("cacheRead") + get("cacheWrite")
    return max(0, raw - orch_total)


def compact_calculate_context_tokens(usage: Any) -> int:
    return _calculate_context_tokens(usage)


def _has_context_token_usage(usage: dict) -> bool:
    if usage.get("contextTokens") is not None:
        return usage["contextTokens"] > 0
    get = lambda key: usage.get(key, 0) or 0  # noqa: E731
    return (
        get("input") + get("cacheRead") + get("cacheWrite") > 0
        or _calculate_context_tokens(usage) > get("output")
    )


def _is_usage_anchor(message: Any) -> bool:
    if not isinstance(message, dict) or message.get("role") != "assistant":
        return False
    if message.get("stopReason") in ("aborted", "error"):
        return False
    usage = message.get("usage")
    return isinstance(usage, dict) and _has_context_token_usage(usage)


def _find_usage_anchor(messages: list, from_index: int = 0, skip_pruned: bool = False):
    rewrite_at = float("-inf")
    if skip_pruned:
        for message in messages:
            if (
                isinstance(message, dict)
                and message.get("role") == "toolResult"
                and message.get("prunedAt") is not None
            ):
                rewrite_at = max(rewrite_at, message["prunedAt"])
    for index in range(len(messages) - 1, from_index - 1, -1):
        message = messages[index]
        if not _is_usage_anchor(message):
            continue
        if (message.get("timestamp") or 0) <= rewrite_at:
            continue
        return index, _calculate_context_tokens(message["usage"])
    return None


def compact_estimate_transcript(messages: Any) -> int:
    anchor = _find_usage_anchor(list(messages), 0, False)
    if anchor is not None:
        index, tokens = anchor
        total = max(0, tokens)
        for message in list(messages)[index + 1 :]:
            total += compact_count_message(message)
        return total
    return sum(compact_count_message(m) for m in messages)


def compact_slice(messages: Any, budget: int) -> list:
    kept: list = []
    total = 0
    for message in reversed(list(messages)):
        count = compact_count_message(message)
        if kept and total + count > budget:
            break
        total += count
        kept.append(message)
    kept.reverse()
    return kept


def _tool_call_index(messages: list) -> dict:
    index: dict = {}
    for message in messages:
        if not isinstance(message, dict) or message.get("role") != "assistant":
            continue
        content = message.get("content")
        if not isinstance(content, list):
            continue
        for block in content:
            if isinstance(block, dict) and block.get("type") == "toolCall" and block.get("id"):
                index[block["id"]] = (block.get("name", ""), block.get("arguments"))
    return index


def _replace_text_content(message: dict, notice: str) -> None:
    message["content"] = [{"type": "text", "text": notice}]
    message["pruned"] = True


def _prune_superseded(messages: list, read_tools: list) -> tuple[list, int]:
    import copy

    calls = _tool_call_index(messages)
    newest_for_key: dict[str, int] = {}
    for position, message in enumerate(messages):
        if not isinstance(message, dict) or message.get("role") != "toolResult":
            continue
        call_id = message.get("toolCallId")
        if call_id not in calls:
            continue
        name, args = calls[call_id]
        if name not in read_tools:
            continue
        newest_for_key[f"{name}:{wire_content_hash(args)}"] = position
    out = copy.deepcopy(messages)
    pruned = 0
    for position, message in enumerate(out):
        if not isinstance(message, dict) or message.get("role") != "toolResult":
            continue
        call_id = message.get("toolCallId")
        if call_id not in calls:
            continue
        name, args = calls[call_id]
        if name not in read_tools:
            continue
        if newest_for_key.get(f"{name}:{wire_content_hash(args)}") != position:
            _replace_text_content(message, SUPERSEDED_NOTICE)
            pruned += 1
    return out, pruned


_UNEVENTFUL = ("", "ok", "done", "success", "no output", "(no output)")


def _prune_useless(messages: list) -> tuple[list, int]:
    import copy

    out = copy.deepcopy(messages)
    pruned = 0
    for message in out:
        if not isinstance(message, dict) or message.get("role") != "toolResult":
            continue
        if compact_count_message(message) < MIN_PRUNE_TOKENS:
            continue
        text = _content_text(message.get("content"))
        if text.strip().lower() in _UNEVENTFUL:
            _replace_text_content(message, USELESS_NOTICE)
            pruned += 1
    return out, pruned


def compact_prune(messages: Any, read_tools: Any = None) -> dict:
    tools = list(read_tools) if read_tools is not None else ["read"]
    pruned_messages, superseded = _prune_superseded(list(messages), tools)
    pruned_messages, useless = _prune_useless(pruned_messages)
    return {"messages": pruned_messages, "superseded": superseded, "useless": useless}


class FallbackMessageTokenCache:
    """Memoized per-message token counts, keyed by content hash."""

    def __init__(self) -> None:
        self._counts: dict[str, int] = {}

    def count(self, message: Any) -> int:
        key = wire_content_hash(message)
        if key not in self._counts:
            self._counts[key] = compact_count_message(message)
        return self._counts[key]

    def invalidate(self, message: Any) -> bool:
        return self._counts.pop(wire_content_hash(message), None) is not None

    def __len__(self) -> int:
        return len(self._counts)


# -- E-2 / PA-6: retry machinery ------------------------------------------

_INITIAL_DELAY_MS = 2000.0
_BACKOFF_MULTIPLIER = 2.0
_MAX_DELAY_MS = 30_000.0


def retry_delay_ms(max_retries: int, attempt: int, sample: float = 0.5) -> int:
    exponent = min(max(0, attempt - 1), 2**31 - 1)
    base_ms = _INITIAL_DELAY_MS * _BACKOFF_MULTIPLIER**exponent
    capped_ms = min(base_ms, _MAX_DELAY_MS)
    jitter = 0.8 + min(1.0, max(0.0, sample)) * 0.4
    return int(capped_ms * jitter)


def retry_schedule(max_retries: int, samples: Any) -> list[int]:
    return [retry_delay_ms(max_retries, i + 1, s) for i, s in enumerate(samples)]


_NON_OVERFLOW_PHRASES = ("rate limit", "too many requests", "throttl")

_OVERFLOW_PHRASES = (
    "context overflow",
    "prompt is too long",
    "request_too_large",
    "request too large",
    "request exceeds the maximum size",
    "input is too long",
    "exceeds the context window",
    "maximum context length",
    "exceeds the maximum number of tokens allowed",
    "input token count",
    "maximum prompt length",
    "reduce the length of the messages",
    "exceeds the maximum allowed input length",
    "is longer than the model's context length",
    "exceeds the limit of",
    "prompt token count of",
    "exceeds the available context size",
    "greater than the context length",
    "context window exceeds limit",
    "context window exceeded",
    "exceeded model token limit",
    "too large for model with",
    "model_context_window_exceeded",
    "prompt too long",
    "prompt exceeds max length",
    "range of input length should be",
    "but the configured context size is",
    "context length exceeded",
    "context_length_exceeded",
    "too many tokens",
    "token limit exceeded",
)


def is_context_overflow_message(message: str) -> bool:
    lower = message.lower()
    if any(p in lower for p in _NON_OVERFLOW_PHRASES):
        return False
    return any(p in lower for p in _OVERFLOW_PHRASES)


def _is_context_overflow(status: Any, message: str) -> bool:
    if status == 413:
        return True
    if status == 400 and message.strip() == "":
        return True
    return is_context_overflow_message(message)


def _has_retryable_http_status(message: str) -> bool:
    parts = message.split()
    i = 0
    while i < len(parts):
        part = parts[i]
        i += 1
        if part.lower() != "http":
            continue
        if i >= len(parts):
            return False
        token = parts[i]
        i += 1
        start = 0
        while start < len(token) and not token[start].isdigit():
            start += 1
        end = len(token)
        while end > start and not token[end - 1].isdigit():
            end -= 1
        digits = token[start:end]
        if len(digits) == 3 and digits.isdigit() and 500 <= int(digits) < 600:
            return True
    return False


def _is_retryable_api_message(message: str) -> bool:
    lower = message.lower()
    return (
        "rate limit" in lower
        or "overloaded" in lower
        or "try again" in lower
        or "temporarily unavailable" in lower
        or "timeout" in lower
        or "timed out" in lower
        or "internal server error" in lower
        or "server error" in lower
        or "server_error" in lower
        or "bad gateway" in lower
        or "service unavailable" in lower
        or "gateway timeout" in lower
        or "stream interrupted" in lower
        or "please retry" in lower
        or "upstream request failed" in lower
        or "upstream error" in lower
        or "empty response from provider" in lower
        or _has_retryable_http_status(lower)
    )


def classify_provider_error(status: Any, message: str, error_type: Any = None) -> str:
    if _is_context_overflow(status, message):
        return "context_overflow"
    if error_type == "rate_limit_error":
        return "rate_limited"
    if error_type == "overloaded_error":
        return "overloaded"
    if error_type in ("authentication_error", "permission_error"):
        return "auth"
    if error_type == "not_found_error":
        return "model_not_found"
    if error_type == "invalid_request_error":
        return "invalid_request"
    if status == 429:
        return "rate_limited"
    if status == 529:
        return "overloaded"
    if status in (401, 403):
        return "auth"
    if status == 404:
        return "model_not_found"
    if status == 408:
        return "transient"
    if isinstance(status, int) and 500 <= status < 600:
        return "transient"
    if isinstance(status, int) and 400 <= status < 500:
        return "invalid_request"
    return "transient" if _is_retryable_api_message(message) else "other"


def should_retry_error(error_class: str, message: str) -> bool:
    if error_class in ("transient", "quota_limited", "rate_limited", "overloaded"):
        return True
    if error_class in ("model_not_found", "invalid_request"):
        return False
    if error_class == "api":
        return not is_context_overflow_message(message) and _is_retryable_api_message(message)
    return False


def _days_from_civil(y: int, m: int, d: int) -> int:
    y = y - 1 if m <= 2 else y
    era = (y if y >= 0 else y - 399) // 400
    yoe = y - era * 400
    mp = (m + 9) % 12
    doy = (153 * mp + 2) // 5 + d - 1
    doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468


_MONTHS = {
    "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
    "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
}


def _parse_http_date(raw: str):
    parts = raw.split()
    if len(parts) < 6:
        return None
    try:
        day = int(parts[1])
        month = _MONTHS[parts[2].lower()]
        year = int(parts[3])
        h, m, s = (int(x) for x in parts[4].split(":")[:3])
    except (ValueError, KeyError, IndexError):
        return None
    days = _days_from_civil(year, month, day)
    return (days * 86400 + h * 3600 + m * 60 + s) * 1000


def parse_retry_after_ms(headers: Any, now_ms: int):
    items = list(headers.items()) if isinstance(headers, dict) else []

    def header_value(name: str):
        for key, value in items:
            if isinstance(key, str) and key.lower() == name:
                return value
        return None

    value = header_value("retry-after-ms")
    if value is not None:
        try:
            ms = float(value)
            if _math.isfinite(ms) and ms >= 0:
                return int(ms)
        except (TypeError, ValueError):
            pass
    raw = header_value("retry-after")
    if raw is None:
        return None
    try:
        seconds = float(raw)
        if _math.isfinite(seconds) and seconds >= 0:
            return int(seconds * 1000.0)
    except (TypeError, ValueError):
        pass
    date_ms = _parse_http_date(str(raw))
    if date_ms is None:
        return None
    return max(0, date_ms - now_ms)


# -- E-4: spill -------------------------------------------------------------

MAX_TOOL_RESULT_BYTES = 100_000
DEFAULT_PREVIEW_BYTES = 4_000


def _sanitize_key(key: str) -> str:
    return "".join(
        c if (c.isascii() and c.isalnum()) or c in "-_" else "_" for c in key
    )


def _make_preview(text: str, max_bytes: int) -> str:
    raw = text.encode()
    if len(raw) <= max_bytes:
        return text
    head = raw[:max_bytes].decode("utf-8", "ignore")
    cut = head.rfind("\n")
    return head[:cut] if cut >= 0 else head


class FallbackSpillStore:
    """Local filesystem spill (Evot `FsSpill`, synchronous mirror)."""

    def __init__(
        self,
        dir: str,
        threshold_bytes: Any = None,
        preview_bytes: Any = None,
    ) -> None:
        self._dir = _Path(dir)
        self._threshold = (
            MAX_TOOL_RESULT_BYTES if threshold_bytes is None else threshold_bytes
        )
        self._preview = DEFAULT_PREVIEW_BYTES if preview_bytes is None else preview_bytes

    def path_for_key(self, key: str) -> str:
        return str(self._dir / f"{_sanitize_key(key)}.txt")

    def spill_text(self, key: str, text: str) -> dict:
        path = _Path(self.path_for_key(key))
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        except OSError as exc:
            raise ValueError(f"spill io: {exc}") from exc
        return {
            "path": str(path),
            "size_bytes": len(text.encode()),
            "preview": _make_preview(text, self._preview),
        }

    def spill(self, key: str, text: str):
        if len(text.encode()) <= self._threshold:
            return None
        return self.spill_text(key, text)


# -- PA-6: SSE decoding ------------------------------------------------------


class FallbackSseDecoder:
    """Incremental SSE decoder (pa-ai `SseDecoder` mirror)."""

    def __init__(self) -> None:
        self._event = None
        self._data: list[str] = []
        self._raw: list[str] = []
        self._buffer = ""

    def _flush(self):
        if self._event is None and not self._data:
            return None
        event = {"event": self._event, "data": "\n".join(self._data), "raw": self._raw}
        self._event = None
        self._data = []
        self._raw = []
        return event

    def _decode_line(self, line: str):
        if line == "":
            return self._flush()
        self._raw.append(line)
        if line.startswith(":"):
            return None
        if ":" in line:
            name, value = line.split(":", 1)
            if value.startswith(" "):
                value = value[1:]
        else:
            name, value = line, ""
        if name == "event":
            self._event = value
        elif name == "data":
            self._data.append(value)
        return None

    def push_text(self, text: str) -> list:
        index = len(self._buffer)
        if self._buffer.endswith("\r"):
            index -= 1
        self._buffer += text
        events = []
        line_start = 0
        while index < len(self._buffer):
            char = self._buffer[index]
            nxt = self._buffer[index + 1] if index + 1 < len(self._buffer) else None
            if char == "\r" and nxt == "\n":
                break_len = 2
            elif char == "\r" and nxt is None:
                break
            elif char in ("\r", "\n"):
                break_len = 1
            else:
                index += 1
                continue
            event = self._decode_line(self._buffer[line_start:index])
            if event is not None:
                events.append(event)
            index += break_len
            line_start = index
        self._buffer = self._buffer[line_start:]
        return events

    def finish(self) -> list:
        events = []
        if self._buffer:
            line = self._buffer
            self._buffer = ""
            if line.endswith("\r"):
                line = line[:-1]
            event = self._decode_line(line)
            if event is not None:
                events.append(event)
        flushed = self._flush()
        if flushed is not None:
            events.append(flushed)
        return events


# -- PA-4: abort --------------------------------------------------------------

ABORT_ERROR_MESSAGE = "Request was aborted"


class FallbackAbortFlag:
    """A sticky, idempotent abort signal (pa-agent `AbortSignal`)."""

    def __init__(self) -> None:
        self._aborted = False

    def abort(self) -> None:
        self._aborted = True

    def is_aborted(self) -> bool:
        return self._aborted

    def check(self) -> None:
        if self._aborted:
            raise ValueError(ABORT_ERROR_MESSAGE)


def settle_post_turn(error: Any, signal_aborted: bool) -> str:
    if error is None:
        return "completed"
    if signal_aborted and error == ABORT_ERROR_MESSAGE:
        return "aborted"
    return "error"


def aborted_assistant_message(partial: Any, api: str, provider: str, model: str) -> dict:
    partial = partial if isinstance(partial, dict) else {}

    def pick(key: str, fallback: str):
        return partial.get(key, fallback)

    return {
        "role": "assistant",
        "content": partial.get("content", [{"type": "text", "text": ""}]),
        "api": pick("api", api),
        "provider": pick("provider", provider),
        "model": pick("model", model),
        "responseModel": None,
        "responseId": None,
        "diagnostics": None,
        "usage": partial.get(
            "usage",
            {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0, "totalTokens": 0},
        ),
        "stopReason": "aborted",
        "stopReasonRaw": None,
        "errorMessage": ABORT_ERROR_MESSAGE,
    }


# -- PA-2 / PA-3: response assembly + tool pairing ----------------------------


class FallbackResponseAssembler:
    """Accumulates one streamed assistant response into a message."""

    def __init__(self) -> None:
        self._blocks: list[dict] = []
        self._open: Any = None
        self._stop_reason = None
        self._usage = None
        self._error_message = None
        self._started = False
        self._finished = False

    def _open_block(self, block: dict) -> None:
        self._blocks.append(block)
        self._open = block

    def _append_text(self, kind: str, delta: str) -> None:
        if self._open is not None and self._open.get("type") == kind:
            key = "text" if kind == "text" else "thinking"
            self._open[key] += delta
            return
        key = "text" if kind == "text" else "thinking"
        self._open_block({"type": kind, key: delta})

    def push(self, event: Any) -> None:
        kind = event.get("type", "") if isinstance(event, dict) else ""
        delta = event.get("delta", "") if isinstance(event, dict) else ""
        if kind == "start":
            self._started = True
        elif kind == "text_start":
            self._open_block({"type": "text", "text": ""})
        elif kind == "text_delta":
            self._append_text("text", delta)
        elif kind == "text_end":
            self._open = None
        elif kind == "thinking_start":
            self._open_block({"type": "thinking", "thinking": ""})
        elif kind == "thinking_delta":
            self._append_text("thinking", delta)
        elif kind == "thinking_end":
            self._open = None
        elif kind == "toolcall_start":
            self._open_block(
                {
                    "type": "toolCall",
                    "id": event.get("id", ""),
                    "name": event.get("name", ""),
                    "_args_text": "",
                }
            )
        elif kind == "toolcall_delta":
            if self._open is not None and self._open.get("type") == "toolCall":
                self._open["_args_text"] += delta
        elif kind == "toolcall_end":
            self._open = None
        elif kind == "done":
            self._stop_reason = event.get("stop_reason")
            if "usage" in event:
                self._usage = event["usage"]
            self._finished = True
        elif kind == "error":
            self._stop_reason = event.get("stop_reason", "error")
            self._error_message = event.get("error_message")
            self._finished = True

    def _block_value(self, block: dict) -> dict:
        if block["type"] == "toolCall":
            raw = block.get("_args_text", "")
            try:
                arguments = _json.loads(raw)
            except (ValueError, TypeError):
                arguments = raw
            return {
                "type": "toolCall",
                "id": block["id"],
                "name": block["name"],
                "arguments": arguments,
            }
        return dict(block)

    def _message(self, stop_reason: Any) -> dict:
        message: dict[str, Any] = {
            "role": "assistant",
            "content": [self._block_value(b) for b in self._blocks],
        }
        if stop_reason is not None:
            message["stopReason"] = stop_reason
        if self._usage is not None:
            message["usage"] = self._usage
        if self._error_message is not None:
            message["errorMessage"] = self._error_message
        return message

    def partial(self) -> dict:
        return self._message(None)

    def finish(self) -> dict:
        return self._message(self._stop_reason if self._stop_reason else "stop")

    def tool_calls(self) -> list:
        return [
            self._block_value(b) for b in self._blocks if b.get("type") == "toolCall"
        ]

    def is_finished(self) -> bool:
        return self._finished


def validate_tool_pairing(calls: Any, results: Any) -> list[str]:
    problems: list[str] = []
    call_ids: list[str] = []
    for call in calls:
        call_id = call.get("id", "")
        if call_id in call_ids:
            problems.append(f"duplicate tool call id: {call_id}")
        else:
            call_ids.append(call_id)
    answered: list[str] = []
    for result in results:
        call_id = result.get("toolCallId", "")
        if call_id not in call_ids:
            problems.append(f"orphan tool result for call: {call_id}")
        elif call_id in answered:
            problems.append(f"duplicate tool result for call: {call_id}")
        else:
            answered.append(call_id)
    for call_id in call_ids:
        if call_id not in answered:
            problems.append(f"missing tool result for call: {call_id}")
    return problems


def make_tool_result_message(
    tool_call_id: str,
    tool_name: str,
    text: str,
    is_error: bool = False,
    timestamp: float = 0.0,
) -> dict:
    return {
        "role": "toolResult",
        "toolCallId": tool_call_id,
        "toolName": tool_name,
        "content": [{"type": "text", "text": text}],
        "isError": is_error,
        "timestamp": timestamp,
    }


# -- PA-9: session engine ------------------------------------------------------

MAX_INBOX_ITEMS = 512
MAX_INBOX_BYTES = 4 * 1024 * 1024


class FallbackSessionInbox:
    """The bounded session inbox (pa-core `SessionInbox` mechanics)."""

    def __init__(self) -> None:
        self._items: list[dict] = []
        self._next_number = 1
        self._total_bytes = 0

    def push(self, kind: str, text: str, arrived_at_ms: int = 0) -> dict:
        if len(self._items) >= MAX_INBOX_ITEMS:
            raise RuntimeError(f"inbox full: item limit {MAX_INBOX_ITEMS} reached")
        if self._total_bytes + len(text.encode()) > MAX_INBOX_BYTES:
            raise RuntimeError(f"inbox full: byte limit {MAX_INBOX_BYTES} reached")
        item = {
            "id": f"inbox-{self._next_number}",
            "kind": kind,
            "text": text,
            "arrived_at_ms": arrived_at_ms,
            "read": False,
        }
        self._next_number += 1
        self._total_bytes += len(text.encode())
        self._items.append(item)
        return dict(item)

    def read(self, kind: Any = None) -> list:
        out = []
        for item in self._items:
            if item["read"]:
                continue
            if kind is not None and item["kind"] != kind:
                continue
            item["read"] = True
            out.append(dict(item))
        return out

    def waiting(self) -> list:
        return [dict(item) for item in self._items if not item["read"]]

    def waiting_ids(self) -> list:
        return [item["id"] for item in self._items if not item["read"]]

    def is_waiting(self, id: str) -> bool:
        return any(item["id"] == id and not item["read"] for item in self._items)

    def remove_kind(self, kind: str) -> int:
        before = len(self._items)
        self._total_bytes -= sum(
            len(item["text"].encode()) for item in self._items if item["kind"] == kind
        )
        self._items = [item for item in self._items if item["kind"] != kind]
        return before - len(self._items)

    def __len__(self) -> int:
        return len(self._items)


class FallbackTurnBoundaryLog:
    """Turn-boundary bookkeeping: one open boundary at a time."""

    def __init__(self) -> None:
        self._boundaries: list[dict] = []
        self._next_turn = 1

    def begin_turn(self, at: float) -> int:
        turn = self._next_turn
        self._next_turn += 1
        self._boundaries.append(
            {"turn": turn, "started_at": at, "ended_at": None, "message_count": 0}
        )
        return turn

    def end_turn(self, at: float, message_count: int) -> bool:
        for boundary in reversed(self._boundaries):
            if boundary["ended_at"] is None:
                boundary["ended_at"] = at
                boundary["message_count"] = message_count
                return True
        return False

    def current_turn(self):
        for boundary in reversed(self._boundaries):
            if boundary["ended_at"] is None:
                return boundary["turn"]
        return None

    def boundaries(self) -> list:
        return [dict(b) for b in self._boundaries]


class FallbackAutoRetry:
    """The session auto-retry decision + event surface (pa-core)."""

    def __init__(self, max_attempts: int) -> None:
        self._max_attempts = max_attempts
        self._attempt = 0

    def record_failure(self, error_message: str, delay_ms: int, backup_model: Any = None):
        if self._attempt >= self._max_attempts:
            return None
        self._attempt += 1
        reason = (
            {"kind": "backup", "backup_model": backup_model}
            if backup_model is not None
            else {"kind": "quick"}
        )
        return {
            "type": "auto_retry_start",
            "attempt": self._attempt,
            "max_attempts": self._max_attempts,
            "delay_ms": delay_ms,
            "error_message": error_message,
            "reason": reason,
        }

    def record_end(
        self,
        aborted: bool,
        success: bool,
        final_error: Any = None,
        restored_model: Any = None,
    ) -> dict:
        return {
            "type": "auto_retry_end",
            "aborted": aborted,
            "success": success,
            "attempt": self._attempt,
            "final_error": None if success else final_error,
            "restored_model": restored_model,
        }

    def attempt(self) -> int:
        return self._attempt

    def reset(self) -> None:
        self._attempt = 0


class FallbackDecisionLog:
    """Append-only decision records (pa-core decision mechanics)."""

    def __init__(self) -> None:
        self._records: list[dict] = []
        self._next_seq = 1

    def record(self, kind: str, detail: Any) -> int:
        seq = self._next_seq
        self._next_seq += 1
        self._records.append(
            {"seq": seq, "kind": kind, "detail": detail, "at": _time.time()}
        )
        return seq

    def query(self, kind: Any = None) -> list:
        return [
            dict(r) for r in self._records if kind is None or r["kind"] == kind
        ]

    def __len__(self) -> int:
        return len(self._records)


def goal_continuation_decision(
    owned: bool,
    trigger: str,
    owes_continuation: bool,
    work_unsettled: bool,
    mint_succeeds: bool,
    last_turn_failed: bool,
) -> dict:
    if not owned:
        return {"decision": "not_owned", "drop_failed_pair": False}
    if trigger == "owed_retry" and not owes_continuation:
        return {"decision": "nothing_owed", "drop_failed_pair": False}
    if work_unsettled:
        return {"decision": "owed", "drop_failed_pair": False}
    if mint_succeeds:
        return {"decision": "minted", "drop_failed_pair": last_turn_failed}
    return {"decision": "not_minted", "drop_failed_pair": last_turn_failed}


SESSION_FORKED_CUSTOM_TYPE = "session_forked"


def fork_notice_message(active_log: str, origin_log: str) -> dict:
    active = active_log.replace("\\", "/")
    origin = origin_log.replace("\\", "/")
    return {
        "customType": SESSION_FORKED_CUSTOM_TYPE,
        "content": (
            '<harness_notice kind="session_forked">\n'
            f"This session was forked from {origin}.\n"
            "Current active conversation log (supersedes any earlier "
            f"conversation log path): {active}\n"
            "</harness_notice>"
        ),
        "display": False,
        "details": {
            "activeConversationLog": active,
            "originConversationLog": origin,
        },
    }


def branch_has_notice(entries: Any, active_log: str) -> bool:
    active = active_log.replace("\\", "/")
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        if entry.get("customType") != SESSION_FORKED_CUSTOM_TYPE:
            continue
        details = entry.get("details") or {}
        if details.get("activeConversationLog") == active:
            return True
    return False


class FallbackSemanticEdgeLog:
    """The semantic-edge recorder's event vocabulary, in memory."""

    def __init__(self, session_id: str) -> None:
        self._session_id = session_id
        self._events: list[dict] = []
        self._turn_retry_prepared = False
        self._last_request_id = None

    def record_session_registered(
        self, parent_session_id: Any = None, spawned_by_request_id: Any = None
    ) -> None:
        event: dict[str, Any] = {
            "type": "session_registered",
            "session_id": self._session_id,
        }
        if parent_session_id is not None:
            event["parent_session_id"] = parent_session_id
        if spawned_by_request_id is not None:
            event["spawned_by_request_id"] = spawned_by_request_id
        self._events.append(event)

    def record_request_started(self, request_id: str) -> None:
        self._last_request_id = request_id
        if self._turn_retry_prepared:
            self._turn_retry_prepared = False
            return
        self._events.append(
            {
                "type": "request_started",
                "request_id": request_id,
                "session_id": self._session_id,
            }
        )

    def record_request_finished(self, request_id: str) -> None:
        self._events.append({"type": "request_finished", "request_id": request_id})

    def record_request_failed(self, request_id: str) -> None:
        self._events.append({"type": "request_failed", "request_id": request_id})

    def prepare_turn_retry(self) -> None:
        self._turn_retry_prepared = True

    def clear_turn_retry(self) -> None:
        self._turn_retry_prepared = False

    def record_child_returned(self, child_session_id: str) -> None:
        self._events.append(
            {
                "type": "child_returned",
                "session_id": self._session_id,
                "child_session_id": child_session_id,
                "request_id": self._last_request_id,
            }
        )

    def record_child_cancelled(self, child_session_id: str, reason: str) -> None:
        self._events.append(
            {
                "type": "child_cancelled",
                "session_id": self._session_id,
                "child_session_id": child_session_id,
                "request_id": self._last_request_id,
                "reason": reason,
            }
        )

    def events(self) -> list:
        return [dict(e) for e in self._events]

    def last_committed_request_id(self):
        return self._last_request_id


class FallbackCompactionTraceLog:
    """The compaction trace sink as a bounded in-memory log."""

    def __init__(self) -> None:
        self._entries: deque = deque(maxlen=1024)

    def trace(self, phase: str, detail: Any) -> None:
        self._entries.append({"phase": phase, "detail": detail, "at": _time.time()})

    def entries(self) -> list:
        return [dict(e) for e in self._entries]

    def __len__(self) -> int:
        return len(self._entries)


# -- E-3: tool registry mechanics ----------------------------------------------


def _resolve_name(definition: dict, model: str) -> str:
    if "claude" in model.lower() and definition.get("claude_name"):
        return definition["claude_name"]
    return definition["name"]


def resolve_tool_refs(text: str, tools: Any, model: str) -> str:
    if "{{" not in text:
        return text
    out: list[str] = []
    rest = text
    while True:
        start = rest.find("{{")
        if start == -1:
            break
        out.append(rest[:start])
        after = rest[start + 2 :]
        end = after.find("}}")
        if end == -1:
            out.append("{{")
            rest = after
            break
        key = after[:end].strip()
        resolved = key
        for tool in tools:
            if tool.get("name") == key:
                resolved = _resolve_name(tool, model)
                break
        out.append(resolved)
        rest = after[end + 2 :]
    out.append(rest)
    return "".join(out)


def normalize_aliases(input: Any, aliases: Any) -> Any:
    if not isinstance(input, dict):
        return input
    normalized = dict(input)
    items = aliases.items() if isinstance(aliases, dict) else aliases
    for canonical, alt_names in items:
        if canonical in normalized:
            continue
        for alt in alt_names:
            if alt in normalized:
                normalized[canonical] = normalized.pop(alt)
                break
    return normalized


def _floor_head(text: str, max_bytes: int) -> str:
    return text.encode()[:max_bytes].decode("utf-8", "ignore")


def _ceil_tail(text: str, max_bytes: int) -> str:
    raw = text.encode()
    if len(raw) <= max_bytes:
        return text
    tail = raw[len(raw) - max_bytes :]
    while tail and 0x80 <= tail[0] < 0xC0:
        tail = tail[1:]
    return tail.decode("utf-8", "ignore")


def truncate_error(text: str) -> str:
    max_bytes, half = 10_000, 5_000
    raw = text.encode()
    if len(raw) <= max_bytes:
        return text
    head = _floor_head(text, half)
    tail = _ceil_tail(text, half)
    truncated = len(raw) - len(head.encode()) - len(tail.encode())
    return f"{head}\n\n... [{truncated} characters truncated] ...\n\n{tail}"


def truncate_tool_text(text: str, max_bytes: int) -> str:
    raw = text.encode()
    if len(raw) <= max_bytes:
        return text
    half = max_bytes // 2
    head = _floor_head(text, half)
    tail = _ceil_tail(text, half)
    omitted = len(raw) - len(head.encode()) - len(tail.encode())
    return f"{head}\n\n... [{omitted} bytes truncated] ...\n\n{tail}"


def cap_tool_result_content(content: Any, max_bytes: int) -> list:
    content = list(content)
    is_text = lambda b: isinstance(b, dict) and b.get("type") == "text"  # noqa: E731
    total = sum(len(b.get("text", "").encode()) for b in content if is_text(b))
    if total <= max_bytes:
        return content
    if max_bytes == 0:
        return [b for b in content if not is_text(b)]
    merged_parts: list[str] = []
    first_text_idx = None
    for i, block in enumerate(content):
        if is_text(block):
            if first_text_idx is None:
                first_text_idx = i
            if merged_parts:
                merged_parts.append("\n")
            merged_parts.append(block.get("text", ""))
    truncated = truncate_tool_text("".join(merged_parts), max_bytes)
    result = []
    text_emitted = False
    for i, block in enumerate(content):
        if is_text(block):
            if i == first_text_idx and not text_emitted:
                result.append({"type": "text", "text": truncated})
                text_emitted = True
        else:
            result.append(block)
    return result


class FallbackToolRegistry:
    """Canonical-name tool registry with per-model presented names."""

    def __init__(self, definitions: Any = None) -> None:
        self._tools: list[dict] = []
        for definition in definitions or []:
            self.register(definition)

    def register(self, definition: Any) -> None:
        definition = dict(definition)
        for i, existing in enumerate(self._tools):
            if existing["name"] == definition["name"]:
                self._tools[i] = definition
                return
        self._tools.append(definition)

    def get(self, name: str):
        for tool in self._tools:
            if tool["name"] == name:
                return self._definition_value(tool)
        return None

    def find_presented(self, presented: str, model: str):
        for tool in self._tools:
            if tool["name"] == presented or _resolve_name(tool, model) == presented:
                return self._definition_value(tool)
        return None

    @staticmethod
    def _definition_value(tool: dict) -> dict:
        value = {"name": tool["name"], "description": tool.get("description", "")}
        if tool.get("claude_name"):
            value["claude_name"] = tool["claude_name"]
        return value

    def names(self) -> list:
        return [t["name"] for t in self._tools]

    def definitions(self) -> list:
        return [self._definition_value(t) for t in self._tools]

    def resolve_tool_refs(self, text: str, model: str) -> str:
        return resolve_tool_refs(text, self._tools, model)

    def normalize_arguments(self, tool_name: str, args: Any) -> Any:
        for tool in self._tools:
            if tool["name"] == tool_name:
                return normalize_aliases(args, tool.get("aliases", {}))
        return args

    def __len__(self) -> int:
        return len(self._tools)


class FallbackSpeculativeLedger:
    """Single-shot speculative result ledger (O-3).

    Mirrors `omega_core::SpeculativeLedger` (and the semantics the
    harness's `SpeculativeCache` has always had): a prepared result is
    stored under its execution fingerprint and committed exactly once;
    anything never committed is discarded with the ledger.
    """

    def __init__(self) -> None:
        self._entries: dict[str, tuple[str, bool, bool]] = {}

    def store(
        self, fingerprint: str, content: str, is_error: bool, useless: bool
    ) -> None:
        self._entries[fingerprint] = (content, bool(is_error), bool(useless))

    def commit(self, fingerprint: str) -> tuple[str, bool, bool] | None:
        return self._entries.pop(fingerprint, None)

    def contains(self, fingerprint: str) -> bool:
        return fingerprint in self._entries

    def clear(self) -> None:
        self._entries.clear()

    def __len__(self) -> int:
        return len(self._entries)


class FallbackOutputBudget:
    """Per-turn output budget (O-3): the Python mirror of
    `omega_core::OutputBudget`, with `budget.py`'s charging semantics
    (Unicode code points, accrual past the cap)."""

    def __init__(self, max_chars: int) -> None:
        if max_chars < 0:
            raise ValueError(f"max_chars must be >= 0, got {max_chars}")
        self._max_chars = max_chars
        self._used = 0

    def add(self, text: str) -> bool:
        self._used += len(text)
        return self._used <= self._max_chars

    def add_count(self, count: int) -> bool:
        self._used += count
        return self._used <= self._max_chars

    @property
    def max_chars(self) -> int:
        return self._max_chars

    @property
    def used(self) -> int:
        return self._used

    @property
    def remaining(self) -> int:
        return max(0, self._max_chars - self._used)

    @property
    def exceeded(self) -> bool:
        return self._used > self._max_chars
