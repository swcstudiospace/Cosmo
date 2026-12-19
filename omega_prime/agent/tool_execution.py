"""Tool-call batch planning and execution with per-call error isolation.

MIT port from Hermes Agent, source files ``agent/tool_dispatch_helpers.py``
(``_plan_tool_batch_segments`` / ``_should_parallelize_tool_batch`` /
``_batch_admission``: the parallel-safe set, the never-parallel barrier set,
order-preserving segments, runs shorter than two demoted to sequential) and
``agent/tool_executor.py`` (``execute_tool_calls_concurrent`` — results are
appended in original call order — ``execute_tool_calls_sequential`` and
``execute_tool_calls_segmented``). © 2025 Nous Research, ported under the
MIT licence.

Adapted rather than copied where OP differs: Hermes classifies calls against
its live registry, MCP opt-ins and path-scope reservations, and executes
through ``AIAgent``. OP's roster invariant is a name -> callable map, so
admission here is by tool name against caller-supplied safe/barrier sets
(defaulting to Hermes' sets), execution goes through one injected executor
callable, and Hermes' path-scoped writer/reader overlap analysis is not
ported (an unlisted tool is a sequential barrier, which is the safe side of
that analysis). Every outcome is normalised into a result envelope: a tool
exception becomes that call's error result and never aborts the batch.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Any

# Hermes ``_NEVER_PARALLEL_TOOLS`` (tool_dispatch_helpers.py).
NEVER_PARALLEL_TOOLS = frozenset(
    {"clarify", "manage_connections", "manage_catalog", "setup_beat", "set_theme"}
)

# Hermes ``_PARALLEL_SAFE_TOOLS`` plus the stateless bridge lookups
# (``_PARALLEL_SAFE_BRIDGE_LOOKUPS``).
PARALLEL_SAFE_TOOLS = frozenset(
    {
        "connectors__execute",
        "image_generate",
        "read_file",
        "search_files",
        "session_search",
        "skill_view",
        "skills_list",
        "vision_analyze",
        "web_extract",
        "web_search",
        "tool_search",
        "tool_describe",
    }
)

Executor = Callable[[str, dict[str, Any]], Any]


@dataclass(frozen=True)
class ToolCall:
    """One normalised tool call, in OP or OpenAI function-call shape."""

    name: str
    arguments: dict[str, Any]
    call_id: str | None = None


@dataclass(frozen=True)
class ToolResult:
    """Result envelope for one call; ``ok=False`` carries ``error`` text."""

    name: str
    call_id: str | None
    ok: bool
    content: str
    error: str | None = None

    def to_dict(self) -> dict[str, Any]:
        result: dict[str, Any] = {
            "name": self.name,
            "tool_call_id": self.call_id,
            "ok": self.ok,
            "content": self.content,
        }
        if self.error is not None:
            result["error"] = self.error
        return result

    def to_message(self) -> dict[str, Any]:
        """The OP/Hermes tool-result message row for this outcome."""
        return {
            "role": "tool",
            "name": self.name,
            "tool_call_id": self.call_id,
            "content": self.content,
        }


def normalize_call(call: Any) -> ToolCall | None:
    """Normalise a dict/OpenAI-shaped call; ``None`` when it has no name.

    Accepts ``{"name": ..., "arguments": {...|json str}}``,
    ``{"function": {"name": ..., "arguments": ...}}``, and objects with a
    ``function`` attribute. Unparseable JSON arguments yield ``None`` here so
    the planner treats the call as a sequential barrier and the executor
    reports the problem instead of running it with invented arguments —
    callers that need the raw call preserved should use
    :func:`plan_tool_batch_segments` on the raw batch (it classifies by the
    same rules without dropping anything).
    """
    if isinstance(call, ToolCall):
        return call
    function: Any = None
    call_id: Any = None
    if isinstance(call, dict):
        function = (
            call.get("function") if isinstance(call.get("function"), dict) else call
        )
        call_id = call.get("id") or call.get("tool_call_id")
    else:
        function = getattr(call, "function", None)
        call_id = getattr(call, "id", None)
    if function is None:
        return None
    if isinstance(function, dict):
        name, raw_args = function.get("name"), function.get("arguments")
    else:
        name, raw_args = (
            getattr(function, "name", None),
            getattr(function, "arguments", None),
        )
    if not isinstance(name, str) or not name:
        return None
    arguments = _parse_arguments(raw_args)
    if arguments is None:
        return None
    return ToolCall(
        name=name,
        arguments=arguments,
        call_id=call_id if isinstance(call_id, str) else None,
    )


def _parse_arguments(raw: Any) -> dict[str, Any] | None:
    if isinstance(raw, dict):
        return raw
    if raw is None or raw == "":
        return {}
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
        except (ValueError, RecursionError):
            return None
        return parsed if isinstance(parsed, dict) else None
    return None


def _admission(
    call: Any,
    parallel_safe: frozenset[str],
    never_parallel: frozenset[str],
) -> bool:
    """True when *call* may join a parallel run (Hermes ``_batch_admission``)."""
    normalized = normalize_call(call)
    if normalized is None:
        return False
    return normalized.name in parallel_safe and normalized.name not in never_parallel


def plan_tool_batch_segments(
    tool_calls: Iterable[Any],
    *,
    parallel_safe: Iterable[str] | None = None,
    never_parallel: Iterable[str] | None = None,
) -> list[tuple[str, list[Any]]]:
    """Split a batch into ordered ``("parallel"|"sequential", calls)`` segments.

    Port of Hermes ``_plan_tool_batch_segments``: call order is preserved
    exactly (a later call never crosses an earlier barrier), anything not
    parallel-safe is a barrier, parallel runs shorter than two calls demote
    to sequential, and adjacent sequential calls merge into one segment.
    """
    safe = (
        frozenset(parallel_safe) if parallel_safe is not None else PARALLEL_SAFE_TOOLS
    )
    barrier = (
        frozenset(never_parallel)
        if never_parallel is not None
        else NEVER_PARALLEL_TOOLS
    )
    segments: list[tuple[str, list[Any]]] = []
    current: list[Any] = []

    def extend_sequential(calls: list[Any]) -> None:
        if segments and segments[-1][0] == "sequential":
            segments[-1][1].extend(calls)
        else:
            segments.append(("sequential", list(calls)))

    def close_parallel() -> None:
        nonlocal current
        if len(current) >= 2:
            segments.append(("parallel", current))
        elif current:
            extend_sequential(current)
        current = []

    for call in tool_calls:
        if _admission(call, safe, barrier):
            current.append(call)
        else:
            close_parallel()
            extend_sequential([call])
    close_parallel()
    return segments


def should_parallelize_tool_batch(
    tool_calls: list[Any],
    *,
    parallel_safe: Iterable[str] | None = None,
    never_parallel: Iterable[str] | None = None,
) -> bool:
    """True iff the whole batch plans as a single parallel segment."""
    if len(tool_calls) <= 1:
        return False
    segments = plan_tool_batch_segments(
        tool_calls, parallel_safe=parallel_safe, never_parallel=never_parallel
    )
    return len(segments) == 1 and segments[0][0] == "parallel"


def _raw_identity(call: Any) -> tuple[str, str | None]:
    """Best-effort (name, call_id) from a raw call normalize_call rejected."""
    function: Any = None
    call_id: Any = None
    if isinstance(call, ToolCall):
        return call.name, call.call_id
    if isinstance(call, dict):
        function = (
            call.get("function") if isinstance(call.get("function"), dict) else call
        )
        call_id = call.get("id") or call.get("tool_call_id")
    else:
        function = getattr(call, "function", None) or call
        call_id = getattr(call, "id", None) or getattr(call, "tool_call_id", None)
    name = (
        function.get("name")
        if isinstance(function, dict)
        else getattr(function, "name", None)
    )
    if not isinstance(name, str):
        name = ""
    return name, call_id if isinstance(call_id, str) else None


def _run_one(call: Any, executor: Executor) -> ToolResult:
    normalized = normalize_call(call)
    if normalized is None:
        raw_name, raw_id = _raw_identity(call)
        return ToolResult(
            name=raw_name,
            call_id=raw_id,
            ok=False,
            content="error: unparseable tool call",
            error="unparseable tool call",
        )
    try:
        value = executor(normalized.name, normalized.arguments)
    except Exception as exc:  # per-call isolation: the batch never aborts
        error = f"{type(exc).__name__}: {exc}"
        return ToolResult(
            name=normalized.name,
            call_id=normalized.call_id,
            ok=False,
            content=f"error: {error}",
            error=error,
        )
    content = value if isinstance(value, str) else ("" if value is None else str(value))
    if content.startswith("error:"):
        return ToolResult(
            name=normalized.name,
            call_id=normalized.call_id,
            ok=False,
            content=content,
            error=content[len("error:") :].strip(),
        )
    return ToolResult(
        name=normalized.name, call_id=normalized.call_id, ok=True, content=content
    )


def execute_tool_batch(
    tool_calls: Iterable[Any],
    executor: Executor,
    *,
    parallel_safe: Iterable[str] | None = None,
    never_parallel: Iterable[str] | None = None,
    max_workers: int = 8,
) -> list[ToolResult]:
    """Execute a batch segment by segment; results in original call order.

    Parallel segments run on a thread pool (Hermes ``_MAX_TOOL_WORKERS = 8``)
    and sequential segments run inline, exactly as Hermes'
    ``execute_tool_calls_segmented`` dispatches each segment. A raising
    executor yields that call's error envelope; later calls still run.
    """
    calls = list(tool_calls)
    segments = plan_tool_batch_segments(
        calls, parallel_safe=parallel_safe, never_parallel=never_parallel
    )
    results: list[ToolResult] = []
    for kind, segment in segments:
        if kind == "parallel" and len(segment) >= 2:
            with ThreadPoolExecutor(max_workers=min(max_workers, len(segment))) as pool:
                results.extend(pool.map(lambda call: _run_one(call, executor), segment))
        else:
            results.extend(_run_one(call, executor) for call in segment)
    return results


def make_tool_result_message(result: ToolResult) -> dict[str, Any]:
    """Tool-result message row for *result* (Hermes ``make_tool_result_message`` shape)."""
    return result.to_message()


__all__ = [
    "NEVER_PARALLEL_TOOLS",
    "PARALLEL_SAFE_TOOLS",
    "Executor",
    "ToolCall",
    "ToolResult",
    "execute_tool_batch",
    "make_tool_result_message",
    "normalize_call",
    "plan_tool_batch_segments",
    "should_parallelize_tool_batch",
]
