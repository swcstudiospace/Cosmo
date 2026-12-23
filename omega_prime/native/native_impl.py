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


# ---------------------------------------------------------------------------
# Wave 5 adapters (O-6, E-2/PA-6, E-4, PA-6/PA-4/PA-2/PA-3, PA-9, E-3)
# ---------------------------------------------------------------------------


class NativeMessageTokenCache:
    """The Rust message token cache (O-6) via the shim."""

    def __init__(self) -> None:
        self._cache = _native.MessageTokenCache()

    def count(self, message: Any) -> int:
        return self._cache.count(message)

    def invalidate(self, message: Any) -> bool:
        return self._cache.invalidate(message)

    def __len__(self) -> int:
        return len(self._cache)


def compact_count_message(message: Any) -> int:
    return _native.compact_count_message(message)


def compact_estimate_transcript(messages: Any) -> int:
    return _native.compact_estimate_transcript(messages)


def compact_calculate_context_tokens(usage: Any) -> int:
    return _native.compact_calculate_context_tokens(usage)


def compact_slice(messages: Any, budget: int) -> list:
    return _native.compact_slice(messages, budget)


def compact_prune(messages: Any, read_tools: Any = None) -> dict:
    return _native.compact_prune(messages, read_tools)


def retry_delay_ms(max_retries: int, attempt: int, sample: float = 0.5) -> int:
    return _native.retry_delay_ms(max_retries, attempt, sample)


def retry_schedule(max_retries: int, samples: Any) -> list[int]:
    return _native.retry_schedule(max_retries, list(samples))


def classify_provider_error(status: Any, message: str, error_type: Any = None) -> str:
    return _native.classify_provider_error(status, message, error_type)


def should_retry_error(error_class: str, message: str) -> bool:
    return _native.should_retry_error(error_class, message)


def is_context_overflow_message(message: str) -> bool:
    return _native.is_context_overflow_message(message)


def parse_retry_after_ms(headers: Any, now_ms: int) -> Any:
    return _native.parse_retry_after_ms(headers, now_ms)


class NativeSpillStore:
    """The Rust filesystem spill (E-4) via the shim."""

    def __init__(
        self,
        dir: str,
        threshold_bytes: Any = None,
        preview_bytes: Any = None,
    ) -> None:
        self._spill = _native.SpillStore(dir, threshold_bytes, preview_bytes)

    def spill(self, key: str, text: str) -> Any:
        return self._spill.spill(key, text)

    def spill_text(self, key: str, text: str) -> dict:
        return self._spill.spill_text(key, text)

    def path_for_key(self, key: str) -> str:
        return self._spill.path_for_key(key)


class NativeSseDecoder:
    """The Rust SSE decoder (PA-6) via the shim."""

    def __init__(self) -> None:
        self._decoder = _native.SseDecoder()

    def push_text(self, text: str) -> list:
        return self._decoder.push_text(text)

    def finish(self) -> list:
        return self._decoder.finish()


class NativeAbortFlag:
    """The Rust abort flag (PA-4) via the shim."""

    def __init__(self) -> None:
        self._flag = _native.AbortFlag()

    def abort(self) -> None:
        self._flag.abort()

    def is_aborted(self) -> bool:
        return self._flag.is_aborted()

    def check(self) -> None:
        self._flag.check()


def settle_post_turn(error: Any, signal_aborted: bool) -> str:
    return _native.settle_post_turn(error, signal_aborted)


def aborted_assistant_message(partial: Any, api: str, provider: str, model: str) -> dict:
    return _native.aborted_assistant_message(partial, api, provider, model)


class NativeResponseAssembler:
    """The Rust response assembler (PA-2) via the shim."""

    def __init__(self) -> None:
        self._assembler = _native.ResponseAssembler()

    def push(self, event: Any) -> None:
        self._assembler.push(event)

    def partial(self) -> dict:
        return self._assembler.partial()

    def finish(self) -> dict:
        return self._assembler.finish()

    def tool_calls(self) -> list:
        return self._assembler.tool_calls()

    def is_finished(self) -> bool:
        return self._assembler.is_finished()


def validate_tool_pairing(calls: Any, results: Any) -> list[str]:
    return _native.validate_tool_pairing(calls, results)


def make_tool_result_message(
    tool_call_id: str,
    tool_name: str,
    text: str,
    is_error: bool = False,
    timestamp: float = 0.0,
) -> dict:
    return _native.make_tool_result_message(
        tool_call_id, tool_name, text, is_error, timestamp
    )


class NativeSessionInbox:
    """The Rust session inbox (PA-9) via the shim."""

    def __init__(self) -> None:
        self._inbox = _native.SessionInbox()

    def push(self, kind: str, text: str, arrived_at_ms: int = 0) -> dict:
        return self._inbox.push(kind, text, arrived_at_ms)

    def read(self, kind: Any = None) -> list:
        return self._inbox.read(kind)

    def waiting(self) -> list:
        return self._inbox.waiting()

    def waiting_ids(self) -> list:
        return self._inbox.waiting_ids()

    def is_waiting(self, id: str) -> bool:
        return self._inbox.is_waiting(id)

    def remove_kind(self, kind: str) -> int:
        return self._inbox.remove_kind(kind)

    def __len__(self) -> int:
        return len(self._inbox)


class NativeTurnBoundaryLog:
    """The Rust turn-boundary log (PA-9) via the shim."""

    def __init__(self) -> None:
        self._log = _native.TurnBoundaryLog()

    def begin_turn(self, at: float) -> int:
        return self._log.begin_turn(at)

    def end_turn(self, at: float, message_count: int) -> bool:
        return self._log.end_turn(at, message_count)

    def current_turn(self) -> Any:
        return self._log.current_turn()

    def boundaries(self) -> list:
        return self._log.boundaries()


class NativeAutoRetry:
    """The Rust auto-retry surface (PA-9) via the shim."""

    def __init__(self, max_attempts: int) -> None:
        self._retry = _native.AutoRetry(max_attempts)

    def record_failure(
        self, error_message: str, delay_ms: int, backup_model: Any = None
    ) -> Any:
        return self._retry.record_failure(error_message, delay_ms, backup_model)

    def record_end(
        self,
        aborted: bool,
        success: bool,
        final_error: Any = None,
        restored_model: Any = None,
    ) -> dict:
        return self._retry.record_end(aborted, success, final_error, restored_model)

    def attempt(self) -> int:
        return self._retry.attempt()

    def reset(self) -> None:
        self._retry.reset()


class NativeDecisionLog:
    """The Rust decision log (PA-9) via the shim."""

    def __init__(self) -> None:
        self._log = _native.DecisionLog()

    def record(self, kind: str, detail: Any) -> int:
        return self._log.record(kind, detail)

    def query(self, kind: Any = None) -> list:
        return self._log.query(kind)

    def __len__(self) -> int:
        return len(self._log)


def goal_continuation_decision(
    owned: bool,
    trigger: str,
    owes_continuation: bool,
    work_unsettled: bool,
    mint_succeeds: bool,
    last_turn_failed: bool,
) -> dict:
    return _native.goal_continuation_decision(
        owned,
        trigger,
        owes_continuation,
        work_unsettled,
        mint_succeeds,
        last_turn_failed,
    )


def fork_notice_message(active_log: str, origin_log: str) -> dict:
    return _native.fork_notice_message(active_log, origin_log)


def branch_has_notice(entries: Any, active_log: str) -> bool:
    return _native.branch_has_notice(entries, active_log)


class NativeSemanticEdgeLog:
    """The Rust semantic-edge log (PA-9) via the shim."""

    def __init__(self, session_id: str) -> None:
        self._log = _native.SemanticEdgeLog(session_id)

    def record_session_registered(
        self, parent_session_id: Any = None, spawned_by_request_id: Any = None
    ) -> None:
        self._log.record_session_registered(parent_session_id, spawned_by_request_id)

    def record_request_started(self, request_id: str) -> None:
        self._log.record_request_started(request_id)

    def record_request_finished(self, request_id: str) -> None:
        self._log.record_request_finished(request_id)

    def record_request_failed(self, request_id: str) -> None:
        self._log.record_request_failed(request_id)

    def prepare_turn_retry(self) -> None:
        self._log.prepare_turn_retry()

    def clear_turn_retry(self) -> None:
        self._log.clear_turn_retry()

    def record_child_returned(self, child_session_id: str) -> None:
        self._log.record_child_returned(child_session_id)

    def record_child_cancelled(self, child_session_id: str, reason: str) -> None:
        self._log.record_child_cancelled(child_session_id, reason)

    def events(self) -> list:
        return self._log.events()

    def last_committed_request_id(self) -> Any:
        return self._log.last_committed_request_id()


class NativeCompactionTraceLog:
    """The Rust compaction trace log (PA-9) via the shim."""

    def __init__(self) -> None:
        self._log = _native.CompactionTraceLog()

    def trace(self, phase: str, detail: Any) -> None:
        self._log.trace(phase, detail)

    def entries(self) -> list:
        return self._log.entries()

    def __len__(self) -> int:
        return len(self._log)


class NativeSpeculativeLedger:
    """The Rust speculative ledger (O-3) via the shim."""

    def __init__(self) -> None:
        self._ledger = _native.SpeculativeLedger()

    def store(
        self, fingerprint: str, content: str, is_error: bool, useless: bool
    ) -> None:
        self._ledger.store(fingerprint, content, is_error, useless)

    def commit(self, fingerprint: str) -> tuple[str, bool, bool] | None:
        return self._ledger.commit(fingerprint)

    def contains(self, fingerprint: str) -> bool:
        return self._ledger.contains(fingerprint)

    def clear(self) -> None:
        self._ledger.clear()

    def __len__(self) -> int:
        return len(self._ledger)


class NativeOutputBudget:
    """The Rust output budget (O-3) via the shim."""

    def __init__(self, max_chars: int) -> None:
        self._budget = _native.OutputBudget(max_chars)

    def add(self, text: str) -> bool:
        return self._budget.add(text)

    def add_count(self, count: int) -> bool:
        return self._budget.add_count(count)

    @property
    def max_chars(self) -> int:
        return self._budget.max_chars

    @property
    def used(self) -> int:
        return self._budget.used

    @property
    def remaining(self) -> int:
        return self._budget.remaining

    @property
    def exceeded(self) -> bool:
        return self._budget.exceeded


class NativeToolRegistry:
    """The Rust tool registry (E-3) via the shim."""

    def __init__(self, definitions: Any = None) -> None:
        self._registry = _native.ToolRegistry(definitions)

    def register(self, definition: Any) -> None:
        self._registry.register(definition)

    def get(self, name: str) -> Any:
        return self._registry.get(name)

    def find_presented(self, presented: str, model: str) -> Any:
        return self._registry.find_presented(presented, model)

    def names(self) -> list:
        return self._registry.names()

    def definitions(self) -> list:
        return self._registry.definitions()

    def resolve_tool_refs(self, text: str, model: str) -> str:
        return self._registry.resolve_tool_refs(text, model)

    def normalize_arguments(self, tool_name: str, args: Any) -> Any:
        return self._registry.normalize_arguments(tool_name, args)

    def __len__(self) -> int:
        return len(self._registry)


def truncate_error(text: str) -> str:
    return _native.truncate_error(text)


def truncate_tool_text(text: str, max_bytes: int) -> str:
    return _native.truncate_tool_text(text, max_bytes)


def cap_tool_result_content(content: Any, max_bytes: int) -> list:
    return _native.cap_tool_result_content(content, max_bytes)
