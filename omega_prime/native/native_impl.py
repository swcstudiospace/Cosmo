"""Native implementations of the native-core protocol.

Thin adapters over ``omega_prime._native`` (the PyO3 shim over the
Rust core): same dict-shaped protocol as
``omega_prime/native/fallback.py``, so a caller cannot tell — and
must not need to tell — which engine served a run beyond the recorded
capability fingerprint.
"""

from __future__ import annotations

from typing import Any

from omega_prime import _native


class NativeScriptedModel:
    """The Rust scripted model (PA-5), driven inside the core."""

    def __init__(self, script: Any) -> None:
        self._model = _native.ScriptedModel(script)

    def run(self, item: dict[str, Any]) -> Any:
        return self._model.run(item)

    __call__ = run

    def seen(self) -> list[str]:
        return self._model.seen()


class NativeLoopEngine:
    """The loop-engine protocol over the Rust core via the shim."""

    def __init__(
        self,
        runner: Any = None,
        *,
        run_id: str | None = None,
        max_consecutive_steers: int = 3,
        allowed_steer_origins: Any = ("operator", "host"),
        steer_token: str | None = None,
    ) -> None:
        self._engine = _native.LoopEngine(
            runner=self._translate(runner),
            run_id=run_id,
            max_consecutive_steers=max_consecutive_steers,
            allowed_steer_origins=list(allowed_steer_origins),
            steer_token=steer_token,
        )
        self._items: dict[str, dict[str, Any]] = {}

    @staticmethod
    def _translate(runner: Any) -> Any:
        if isinstance(runner, NativeScriptedModel):
            return runner._model
        return runner

    def set_runner(self, runner: Any) -> None:
        self._engine.set_runner(self._translate(runner))

    def _track(self, item: dict[str, Any]) -> dict[str, Any]:
        self._items[item["item_id"]] = item
        return item

    def _track_all(self, items: list[dict[str, Any]]) -> list[dict[str, Any]]:
        for item in items:
            self._items[item["item_id"]] = item
        return items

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
        item = self._engine.submit(
            text, kind=kind, origin=origin, steer_token=steer_token, item_id=item_id
        )
        return self._track(item)

    def run_next(self) -> dict[str, Any] | None:
        item = self._engine.run_next()
        return None if item is None else self._track(item)

    def drain(self) -> list[dict[str, Any]]:
        return self._track_all(self._engine.drain())

    def resume(self) -> list[dict[str, Any]]:
        return self._track_all(self._engine.resume())

    def pause(self) -> None:
        self._engine.pause()

    def finish(self, reason: str = "completed") -> dict[str, Any]:
        finished, cancelled = self._engine.finish(reason)
        return {"finished": finished, "cancelled": self._track_all(cancelled)}

    def cancel_all(self, reason: str = "cancelled") -> list[dict[str, Any]]:
        return self._track_all(self._engine.cancel_all(reason))

    def poll_events(
        self, after_seq: int = 0, max: int | None = None
    ) -> list[dict[str, Any]]:
        return self._engine.poll_events(after_seq, max)

    @property
    def state(self) -> str:
        return self._engine.state()

    @property
    def run_id(self) -> str:
        return self._engine.run_id()

    @property
    def finish_reason(self) -> str | None:
        return self._engine.finish_reason()

    def pending_len(self) -> int:
        return self._engine.pending_len()

    def events_cursor(self) -> int:
        return self._engine.events_cursor()

    def item(self, item_id: str) -> dict[str, Any] | None:
        return self._items.get(item_id)


class NativeEventLog:
    """The Rust ordered event log (R3) via the shim."""

    def __init__(self, capacity: int | None = None) -> None:
        self._log = _native.EventLog(capacity)

    def append(self, event: dict[str, Any]) -> int:
        return self._log.append(event)

    def drain(
        self, after_seq: int = 0, max: int | None = None
    ) -> list[dict[str, Any]]:
        return self._log.drain(after_seq, max)

    def cursor(self) -> int:
        return self._log.cursor()

    def dropped_count(self) -> int:
        return self._log.dropped_count()

    def __len__(self) -> int:
        return len(self._log)


class NativePauseGate:
    """The Rust pause gate (O-2) via the shim."""

    def __init__(self) -> None:
        self._gate = _native.PauseGate()

    def pause(self) -> bool:
        return self._gate.pause()

    def resume(self) -> float | None:
        return self._gate.resume()

    def hold(self) -> None:
        self._gate.hold()

    def release_hold(self) -> bool:
        return self._gate.release_hold()

    def paused(self) -> bool:
        return self._gate.paused()

    def user_paused(self) -> bool:
        return self._gate.user_paused()

    def holds(self) -> int:
        return self._gate.holds()

    def paused_at(self) -> float | None:
        return self._gate.paused_at()

    def transitions(self) -> list[bool]:
        return self._gate.transitions()


class NativeLiveSteerChannel:
    """The Rust live steering channel (O-2) via the shim."""

    def __init__(self) -> None:
        self._channel = _native.LiveSteerChannel()

    def enqueue(self, messages: list[str]) -> None:
        self._channel.enqueue(list(messages))

    def begin_claim(self) -> tuple[int, list[str]] | None:
        claim = self._channel.begin_claim()
        return None if claim is None else (claim[0], list(claim[1]))

    def accept(self, claim: int) -> bool:
        return self._channel.accept(claim)

    def reject(self, claim: int) -> bool:
        return self._channel.reject(claim)

    def can_claim(self) -> bool:
        return self._channel.can_claim()

    def queued_len(self) -> int:
        return self._channel.queued_len()

    def accepted_len(self) -> int:
        return self._channel.accepted_len()

    def deferred_len(self) -> int:
        return self._channel.deferred_len()

    def take_accepted(self) -> list[str]:
        return self._channel.take_accepted()

    def take_deferred(self) -> list[str]:
        return self._channel.take_deferred()


class NativeTurnCycle:
    """The Rust turn-cycle driver (O-1) via the shim."""

    def __init__(self) -> None:
        self._cycle = _native.TurnCycle()

    def action(self, gate_engaged: bool = False) -> str:
        return self._cycle.action(gate_engaged)

    def phase(self) -> str:
        return self._cycle.phase()

    def model_started(self) -> None:
        self._cycle.model_started()

    def model_done(self, tool_calls: int) -> None:
        self._cycle.model_done(tool_calls)

    def boundary(
        self, steering_pending: bool = False, followup_pending: bool = False
    ) -> str:
        return self._cycle.boundary(steering_pending, followup_pending)

    def tool_started(self) -> None:
        self._cycle.tool_started()

    def tool_done(self) -> None:
        self._cycle.tool_done()

    def abort(self) -> None:
        self._cycle.abort()

    def turns(self) -> int:
        return self._cycle.turns()

    def tool_rounds(self) -> int:
        return self._cycle.tool_rounds()

    def skipped_tools(self) -> int:
        return self._cycle.skipped_tools()

    def is_terminal(self) -> bool:
        return self._cycle.is_terminal()


class NativeDispatchRound:
    """The Rust dispatch round (O-4) via the shim."""

    def __init__(
        self,
        calls: list[dict[str, Any]],
        max_parallel: int = 1,
        timeout_ms: int | None = None,
    ) -> None:
        self._round = _native.DispatchRound(
            calls, max_parallel=max_parallel, timeout_ms=timeout_ms
        )

    def validate_all(self) -> list[dict[str, Any]]:
        return self._round.validate_all()

    def validated_args(self, call_id: str) -> Any:
        return self._round.validated_args(call_id)

    def next_batch(self) -> list[str]:
        return self._round.next_batch()

    def settle(self, call_id: str, result: Any, elapsed_ms: int = 0) -> dict[str, Any]:
        return self._round.settle(call_id, result, elapsed_ms)

    def fail(self, call_id: str, error: str, elapsed_ms: int = 0) -> dict[str, Any]:
        return self._round.fail(call_id, error, elapsed_ms)

    def abort(self, call_id: str, reason: str = "aborted") -> bool:
        return self._round.abort(call_id, reason)

    def abort_all(self, reason: str = "aborted") -> int:
        return self._round.abort_all(reason)

    def in_flight(self) -> int:
        return self._round.in_flight()

    def pending_count(self) -> int:
        return self._round.pending_count()

    def is_complete(self) -> bool:
        return self._round.is_complete()

    def assemble(self) -> list[dict[str, Any]]:
        return self._round.assemble()

    def summary(self) -> dict[str, Any]:
        return self._round.summary()


def validate_tool_arguments(
    schema: Any, args: Any, lenient: bool = False, source: str = "parsed"
) -> Any:
    return _native.validate_arguments(schema, args, lenient, source)


def same_tool_schemas(left: Any, right: Any) -> bool:
    return _native.same_tool_schemas(left, right)


def wire_content_hash(value: Any) -> str:
    return _native.content_hash(value)


def join_additional_context(values: Any) -> str | None:
    return _native.join_additional_context(values)


def diff_changes(old: str, new: str) -> list[dict[str, Any]]:
    return _native.diff_changes(old, new)


def structured_patch(old: str, new: str, context: int = 3) -> list[dict[str, Any]]:
    return _native.structured_patch(old, new, context)


def unified_diff(
    old: str, new: str, context: int = 3, old_label: str = "a", new_label: str = "b"
) -> str:
    return _native.unified_diff(old, new, context, old_label, new_label)


def apply_edit(content: str, old_text: str, new_text: str) -> str:
    return _native.apply_edit(content, old_text, new_text)
