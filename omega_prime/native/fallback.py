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
