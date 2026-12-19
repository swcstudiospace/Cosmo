"""Fan-out coordinator: decompose a commission into Swarm subtasks and
run host seats onto them in parallel.

Omega Prime's own logic owns the decomposition and the record; the host
owns the seats. ``spawn`` is injected by the host (a ``delegate_task``
batch runner, an engine dispatch, a Muse subagent spawner): Swarm never
spawns seats and neither does this module — it dispatches each unit into
the Task Store under the commission's correlation, drives the lifecycle
transitions from each seat's actual progress, ingests each seat's
result, and closes with the X6 verify verdict.

Decomposition is continuous, not one-off: after each round, an optional
``expand`` callable sees the landed results and may return follow-up
units (a rework unit for a failed seat, a deeper split of a finished
one), which are dispatched and run in the next round, up to
``MAX_ROUNDS``.

Concurrency is bounded and honest: at most ``max_parallel`` seats run at
once (default ``DEFAULT_MAX_PARALLEL``; hard ceiling
``FANOUT_HARD_CEILING``, the Omp-parity width). Units beyond the bound
queue for the next round — they never fail for lack of a seat. Every
Swarm failure is recorded on the unit's outcome and surfaced in the
manifest; a Swarm failure never blocks the commission's own work.
"""

from __future__ import annotations

import time
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from typing import Any

RESULT_STATES = ("IN_PROGRESS", "IN_REVIEW", "FAILED", "BLOCKED")

DEFAULT_MAX_PARALLEL = 4
FANOUT_HARD_CEILING = 10
MAX_ROUNDS = 8


def fan_out(
    client: Any,
    *,
    correlation_id: str,
    prefix: str,
    units: list[dict[str, Any]],
    spawn: Callable[[dict[str, Any]], Any],
    max_parallel: int = DEFAULT_MAX_PARALLEL,
    expand: Callable[[list[dict[str, Any]]], list[dict[str, Any]]] | None = None,
) -> dict[str, Any]:
    """Run ``units`` as a Swarm-recorded parallel fan-out.

    Each unit is a dict with ``suffix``, ``capability``, ``agent_id``,
    ``title`` and ``goal`` (plus optional ``acceptance``/``depends_on``
    naming sibling suffixes). ``spawn(unit)`` runs one seat and returns
    its result (a string summary or a ``task.result``-shaped dict).
    Returns the run manifest: per-unit outcomes with seat start/finish
    timestamps (the overlap evidence), the round count, and the verify
    verdict.
    """
    if not callable(spawn):
        raise ValueError("spawn must be a callable seat spawner")
    bound = max(1, min(int(max_parallel), FANOUT_HARD_CEILING))
    manifest: dict[str, Any] = {
        "correlation_id": correlation_id,
        "prefix": prefix,
        "max_parallel": bound,
        "rounds": 0,
        "units": [],
        "errors": [],
    }
    pending = list(units)
    completed: dict[str, dict[str, Any]] = {}
    while pending and manifest["rounds"] < MAX_ROUNDS:
        manifest["rounds"] += 1
        # A failed dependency blocks its dependents: they are recorded
        # as blocked, never run against an unsatisfied edge.
        blocked = [
            unit
            for unit in pending
            if any(
                dep in completed and completed[dep]["state"] == "FAILED"
                for dep in unit.get("depends_on") or []
            )
        ]
        for unit in blocked:
            pending.remove(unit)
            manifest["errors"].append(
                {"suffix": unit.get("suffix"), "error": "dependency failed"}
            )
        ready = [
            unit
            for unit in pending
            if all(dep in completed for dep in unit.get("depends_on") or [])
        ]
        if not ready:
            for unit in pending:
                manifest["errors"].append(
                    {"suffix": unit.get("suffix"), "error": "dependencies never landed"}
                )
            break
        for unit in ready:
            pending.remove(unit)
        outcomes = _run_round(client, correlation_id, prefix, ready, spawn, bound)
        for outcome in outcomes:
            manifest["units"].append(outcome)
            completed[outcome["suffix"]] = outcome
        if expand is not None:
            try:
                follow = expand(outcomes) or []
            except Exception as exc:  # record-only: expansion never blocks
                manifest["errors"].append({"error": f"expand failed: {exc}"})
                follow = []
            pending.extend(follow)
    for unit in pending:
        manifest["errors"].append(
            {"suffix": unit.get("suffix"), "error": "round limit reached"}
        )
    try:
        manifest["verify"] = client.verify(correlation_id)
    except Exception as exc:  # record-only
        manifest["verify"] = {"error": str(exc)}
    return manifest


def _run_round(client, correlation_id, prefix, units, spawn, bound):
    with ThreadPoolExecutor(max_workers=bound) as pool:
        return list(
            pool.map(
                lambda unit: _run_unit(client, correlation_id, prefix, unit, spawn),
                units,
            )
        )


def _run_unit(client, correlation_id, prefix, unit, spawn):
    outcome: dict[str, Any] = {
        "suffix": unit.get("suffix"),
        "agent_id": unit.get("agent_id"),
        "task_id": None,
        "state": "FAILED",
        "seat_started_at": None,
        "seat_finished_at": None,
        "errors": [],
    }

    def record(fn, *args, **kwargs):
        try:
            result = fn(*args, **kwargs)
        except Exception as exc:  # record-only: Swarm never blocks the seat
            outcome["errors"].append(str(exc))
            return None
        if isinstance(result, dict) and (
            "error" in result or result.get("status") == "fail"
        ):
            outcome["errors"].append(
                str(result.get("error") or result.get("status"))
            )
            return None
        return result

    try:
        dispatch_kwargs = {
            "correlation_id": correlation_id,
            "task_suffix": unit["suffix"],
            "prefix": prefix,
            "capability": unit["capability"],
            "agent_id": unit["agent_id"],
            "title": unit["title"],
            "acceptance": unit.get("acceptance") or [],
            "depends_on": [
                f"{prefix}-{dep}" for dep in unit.get("depends_on") or []
            ],
        }
    except (KeyError, TypeError) as exc:  # malformed unit: recorded, not raised
        outcome["errors"].append(f"malformed unit: {exc}")
        return outcome
    dispatched = record(client.dispatch, **dispatch_kwargs)
    if dispatched is None:
        return outcome
    outcome["task_id"] = f"{prefix}-{unit['suffix']}"
    claimed = record(
        client.transition, outcome["task_id"], "CLAIMED", "seat claimed the unit"
    )
    if claimed is not None:
        record(client.transition, outcome["task_id"], "IN_PROGRESS", "seat started")
    outcome["seat_started_at"] = time.time()
    try:
        result = spawn(unit)
        payload = {"state": "IN_REVIEW"}
        if isinstance(result, dict):
            payload.update(result)
            if payload.get("state") not in RESULT_STATES:
                outcome["errors"].append(
                    f"seat state {payload.get('state')!r} is not a "
                    "task.result v1 state; recorded as IN_REVIEW"
                )
                payload["state"] = "IN_REVIEW"
        elif isinstance(result, str):
            payload["summary_md"] = result
        outcome["state"] = payload["state"]
    except Exception as exc:
        payload = {"state": "FAILED", "error": str(exc)}
        outcome["state"] = "FAILED"
        outcome["errors"].append(str(exc))
    outcome["seat_finished_at"] = time.time()
    outcome["recorded"] = record(client.ingest, outcome["task_id"], payload) is not None
    return outcome


__all__ = [
    "DEFAULT_MAX_PARALLEL",
    "FANOUT_HARD_CEILING",
    "MAX_ROUNDS",
    "fan_out",
]
