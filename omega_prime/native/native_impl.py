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
