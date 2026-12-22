"""Orchestration patterns (Wave 6: rows PA-10, PA-11, PA-13).

All three rows are **Pattern only** in the port matrix: Omega Prime
already owns the live machinery (apscheduler for scheduling,
`refine.py` / `autonomous.py` for refinement and autonomous work,
the telemetry package for traces). What transfers from prime-agent
is the *shape discipline* those subsystems use, recorded here as the
reference a future change is checked against:

- **PA-10 (`pa-core` cron)** — a schedule is a descriptor, not a
  callback: name, cadence, and the heartbeat contract (a job that
  misses its heartbeat window is *reported*, never silently
  restarted — the RLM heartbeat is a liveness proof, and a proof
  cannot be forged by the thing it proves).
- **PA-11 (refinement + autonomous)** — the planner/executor split
  with a ranking gate between them: a plan is ranked before it is
  executed, and an unranked plan does not run. Omega Prime's
  `refine.py` earn rule is the same discipline on the proposal side.
- **PA-13 (telemetry + factory)** — traces travel as envelopes with
  the run's identity on the outside (never dug out of payloads), and
  an agent factory spec names its model, tools and budget *before*
  construction — a factory that discovers its spec at build time
  cannot be reviewed.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass(frozen=True)
class ScheduleDescriptor:
    """One scheduled job as data (PA-10)."""

    name: str
    interval_s: float
    heartbeat_window_s: float

    def heartbeat_missed(self, *, last_beat_at: float, now: float) -> bool:
        """The liveness verdict: a beat older than the window means
        the job is *reported missed* — the pattern's whole point is
        that nothing here restarts it."""
        return now - last_beat_at > self.heartbeat_window_s


@dataclass(frozen=True)
class RankedPlan:
    """A plan that has passed the ranking gate (PA-11). Execution
    accepts only this type: an unranked plan cannot be handed to an
    executor by construction."""

    steps: tuple[str, ...]
    rank: float
    ranked_by: str


def rank_plan(steps: list[str], *, score: float, ranked_by: str) -> RankedPlan:
    if not steps:
        raise ValueError("a plan with no steps cannot be ranked")
    return RankedPlan(steps=tuple(steps), rank=score, ranked_by=ranked_by)


@dataclass(frozen=True)
class TraceEnvelope:
    """One trace as it travels (PA-13): identity outside, payload
    inside."""

    run_id: str
    kind: str
    payload: dict[str, Any] = field(default_factory=dict)

    def to_item(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "kind": self.kind, "payload": self.payload}


@dataclass(frozen=True)
class AgentSpec:
    """A factory spec (PA-13): everything construction needs, named
    up front and reviewable as data."""

    name: str
    model: str
    tools: tuple[str, ...] = ()
    max_iterations: int = 90

    def __post_init__(self) -> None:
        if self.max_iterations < 1:
            raise ValueError(f"{self.name}: max_iterations must be >= 1")


__all__ = [
    "AgentSpec",
    "RankedPlan",
    "ScheduleDescriptor",
    "TraceEnvelope",
    "rank_plan",
]
