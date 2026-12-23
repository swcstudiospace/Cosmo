"""The auto-refine trigger (Wave 6 wiring, PA-9 host remainder).

pa-core's session engine carries an `auto_refine_trigger` surface:
refinement (Omega Prime's `refine.py`, the deterministic
evidence-backed pass) does not only run when a human asks — the
session engine fires it itself when the session's own signals say
the trajectory needs review. Wave 5 ported the session mechanics and
left this trigger — host policy, not engine mechanics — to Wave 6.

The trigger is a deterministic evaluator, in the estate's earn-rule
posture (no model in the decision):

- **Failure streak** — `failure_streak` consecutive failed turns at
  or above the threshold fires `auto:failure_streak`.
- **Dropped failed pair** — a goal-continuation decision (the core's
  PA-9 `goal_continuation_decision`) that drops a failed pair fires
  `auto:failed_pair`: the trajectory just lost work, and the refine
  pass is where the lesson is recorded.
- **Cooldown** — after a fire, `min_turn_gap` turns must pass before
  any signal fires again; a session that refines every turn is a
  session that never works. The cooldown is checked first and wins
  over every signal.

`evaluate` is pure over its inputs plus the trigger's own fire
history; the caller (the session host) owns acting on a fire —
building proposals and calling `refine(...)` with the returned
trigger name.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class RefineSignals:
    """One evaluation's view of the session."""

    turn_index: int
    failure_streak: int = 0
    goal_decision: dict | None = None


@dataclass(frozen=True)
class TriggerDecision:
    fire: bool
    trigger: str | None
    reason: str


class AutoRefineTrigger:
    def __init__(
        self, *, failure_streak: int = 3, min_turn_gap: int = 5
    ) -> None:
        if failure_streak < 1:
            raise ValueError("failure_streak must be >= 1")
        if min_turn_gap < 0:
            raise ValueError("min_turn_gap must be >= 0")
        self._failure_streak = failure_streak
        self._min_turn_gap = min_turn_gap
        self._last_fired_turn: int | None = None

    def evaluate(self, signals: RefineSignals) -> TriggerDecision:
        if (
            self._last_fired_turn is not None
            and signals.turn_index - self._last_fired_turn < self._min_turn_gap
        ):
            return TriggerDecision(
                fire=False,
                trigger=None,
                reason=(
                    f"cooldown: {signals.turn_index - self._last_fired_turn} "
                    f"turns since the last fire (< {self._min_turn_gap})"
                ),
            )
        decision = signals.goal_decision or {}
        if decision.get("drop_failed_pair"):
            return self._fire(
                signals.turn_index,
                "auto:failed_pair",
                "goal continuation dropped a failed pair",
            )
        if signals.failure_streak >= self._failure_streak:
            return self._fire(
                signals.turn_index,
                "auto:failure_streak",
                f"failure streak {signals.failure_streak} "
                f">= {self._failure_streak}",
            )
        return TriggerDecision(
            fire=False, trigger=None, reason="no signal at threshold"
        )

    def _fire(self, turn_index: int, trigger: str, reason: str) -> TriggerDecision:
        self._last_fired_turn = turn_index
        return TriggerDecision(fire=True, trigger=trigger, reason=reason)


__all__ = ["AutoRefineTrigger", "RefineSignals", "TriggerDecision"]
