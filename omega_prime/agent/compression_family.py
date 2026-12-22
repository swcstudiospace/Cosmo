"""Compression family (Wave 5 row H-7, hermes-agent port).

Hermes compresses a conversation as a *family* of cooperating
passes, cheapest first: prune what is provably dead (superseded reads,
uneventful results), micro-compact what is merely stale, and only
then spend a summarizer on what remains. Omega Prime already owns the
summarize-side planner (``compaction_planner.plan_compaction``,
Evot-pattern, landed before this programme) — **this family composes
with it and does not replace it**:

1. **Prune** — the O-6 mechanics in the core (native or fallback via
   ``omega_prime.native.compact_prune``): superseded reads and
   uneventful results are replaced by notices, in place, no model
   involved.
2. **Plan** — the pruned transcript goes to ``plan_compaction``,
   whose ``CompactionPlan`` decides whether a summarizer pass is owed
   and over which range.
3. **Events** — both stages emit the E-7 stat shapes
   (``context_compaction_started`` / ``context_compaction_completed``)
   so a run's compression history is observable in the transcript.

The planner stays the single decision-maker for summarization; this
module owns the ordering, the prune stage, and the event surface.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from omega_prime.agent import observability_stats as stats
from omega_prime.agent.compaction_planner import CompactionPlan, plan_compaction
from omega_prime.native import compact_prune


@dataclass(frozen=True)
class CompressionOutcome:
    """One family pass: the (possibly pruned) messages, the planner's
    decision over them, and what the prune stage reclaimed."""

    messages: list
    plan: CompactionPlan
    superseded: int
    useless: int


def micro_compact(
    messages: list, read_tools: list[str] | None = None
) -> tuple[list, int, int]:
    """The prune stage alone: superseded + uneventful replacement via
    the core's compaction mechanics (identical on both engines)."""
    result = compact_prune(list(messages), read_tools)
    return result["messages"], result["superseded"], result["useless"]


def compress_family(
    messages: list,
    *,
    budget_tokens: int,
    keep_recent: int = 4,
    read_tools: list[str] | None = None,
    emit: Callable[[stats.StatsEvent], None] | None = None,
) -> CompressionOutcome:
    """Run the family: prune first, plan second, events around both.

    The started event reports the pre-prune estimate; the completed
    event reports the planner's verdict as its result (``"planned"``
    when a summarizer pass is owed, ``"within_budget"`` otherwise).
    """
    from omega_prime.native import compact_estimate_transcript

    estimated = compact_estimate_transcript(list(messages))
    if emit is not None:
        emit(
            stats.ContextCompactionStarted(
                reason="budget",
                message_count=len(messages),
                estimated_tokens=estimated,
                budget_tokens=budget_tokens,
                will_retry=False,
            )
        )
    pruned, superseded, useless = micro_compact(messages, read_tools)
    plan = plan_compaction(pruned, budget_tokens=budget_tokens, keep_recent=keep_recent)
    if emit is not None:
        emit(
            stats.ContextCompactionCompleted(
                reason="budget",
                result="planned" if plan.should_compact else "within_budget",
                will_retry=False,
            )
        )
    return CompressionOutcome(
        messages=pruned, plan=plan, superseded=superseded, useless=useless
    )
