"""Core wiring (Wave 6): the ported machinery, attached to the bot.

Waves 3-5 built the Rust core and the Python ports behind
`omega_prime.native` and the `omega_prime.agent` modules, and proved
them in conformance suites — but a port nobody calls is inventory,
not capability. This module is where the production agent acquires
them:

`attach_core(agent, ...)` builds the session's **core bundle** and
attaches the pieces the loop path consumes:

- `agent.core_bundle` — a `CoreBundle`: the native session inbox,
  the decision API over the session's decision log (JSONL-journaled
  when the session has a directory), the compaction trace log (also
  journaled), the auto-retry policy, the turn-boundary log, the
  auto-refine trigger, and the capability fragment naming which
  engine (rust | python) serves this process.
- `agent.approval_gate` — the H-2 `ApprovalGate`. Yolo enablement
  is governed by the owner's H-2 ruling (2026-12-23, Option B:
  "Enable yolo under my control, per-surface in code"): this module
  is the ONE named surface that may enable it, through
  `attach_core(..., yolo_owner_approved=True)` written literally in
  code at a call site. The shipped default is **off**, every shipped
  call site keeps the default, and no environment variable, config
  file, session datum, or HITL answer can set the flag — the
  parameter exists only here, as a code-level argument. The tool
  round consults the gate for the tools the host names as gated
  (`agent.approval_gated_tools`); a prompt or deny outcome becomes
  the round's `approval required` refusal row, which the loop
  already recognises as an approval refusal. Ungated tools never
  touch the gate.

Two more wirings live where the mechanics already had callers, and
are recorded here so the map is complete: `harness.SpeculativeCache`
and `budget.OutputBudget` now delegate to the core's O-3 classes
(Wave 6), and `OmegaPrimeAgent.run` runs the H-7 compression family
over the transcript when a context budget is configured.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any

from omega_prime import native
from omega_prime.agent.approval import ApprovalGate
from omega_prime.agent.auto_refine_trigger import AutoRefineTrigger
from omega_prime.agent.decision_api import DecisionApi
from omega_prime.agent.session_journal import (
    JsonlCompactionTraceLog,
    JsonlDecisionLog,
)


@dataclass
class CoreBundle:
    """The session's core-backed machinery, one of each."""

    inbox: Any  # native SessionInbox
    decisions: DecisionApi
    trace_log: Any  # native CompactionTraceLog or its JSONL journal
    auto_retry: Any  # native AutoRetry
    turn_boundaries: Any  # native TurnBoundaryLog
    refine_trigger: AutoRefineTrigger
    capabilities: dict


def attach_core(
    agent: Any,
    *,
    session_dir: str | None = None,
    session_key: str = "",
    auto_retry_max_attempts: int = 3,
    yolo_owner_approved: bool = False,
) -> CoreBundle:
    """Build the core bundle for one agent session and attach it.

    With a `session_dir`, the decision log and compaction trace log
    are JSONL-journaled under it (`decision-log.jsonl`,
    `compaction-trace.jsonl`) so the PA-9 host journals survive the
    process; without one they are the core's in-memory logs.

    `yolo_owner_approved` is the H-2 owner ruling's named surface
    (2026-12-23, Option B): a call site may pass `True` — literally,
    in code — to construct this session's approval gate with the
    yolo bypass enabled. The default is `False` and every shipped
    call site keeps it. The flag is deliberately *not* read from the
    environment, a config file, session data, or any other runtime
    input, and `OmegaPrimeAgent` does not forward it from its loop
    options: code at a named surface is the only route in.
    """
    if session_dir is not None:
        base = Path(session_dir)
        decision_log: Any = JsonlDecisionLog(base / "decision-log.jsonl")
        trace_log: Any = JsonlCompactionTraceLog(base / "compaction-trace.jsonl")
    else:
        decision_log = native.DecisionLog()
        trace_log = native.CompactionTraceLog()
    bundle = CoreBundle(
        inbox=native.SessionInbox(),
        decisions=DecisionApi(decision_log, session_key=session_key),
        trace_log=trace_log,
        auto_retry=native.AutoRetry(auto_retry_max_attempts),
        turn_boundaries=native.TurnBoundaryLog(),
        refine_trigger=AutoRefineTrigger(),
        capabilities=native.capability_fragment(),
    )
    agent.core_bundle = bundle
    agent.approval_gate = ApprovalGate(yolo_owner_approved=yolo_owner_approved)
    return bundle


__all__ = ["CoreBundle", "attach_core"]
