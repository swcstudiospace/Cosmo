"""Graph Phase State Loop (GPSL) finite-state machine.

Placement reasoning (Wave 1 census, ``evidence/w1/unit-c-repo-census.md``
section 2 and the consolidated seam map): no FSM exists in this repo today.
GPSL vocabulary lives only as dashboard display labels
(``omega_prime/dashboard/labels.py`` maps executor -> "executing" and
verifier -> "verifying") and as prompt text in
``omega_prime/prompts/_shared/core-directives.xml``, spread across at least
six incompatible state vocabularies (dashboard tasks, EventStream tasks,
cron dispositions, CI runner enums, engine HITL enums, SDLC idempotency
strings). The closest anchor, ``omega_prime/durable/workflows.py``, is a
checkpointed integer step counter, not a named-phase machine, so there is
no existing advance module to extend in place. This package is therefore
NEW and standalone: it introduces the canonical GPSL state set and a
legal-transition table as data, and no existing consumer is rewired onto
it in this wave (adoption is a later consolidation wave).

The machine models one phase / work-unit moving through the GSD loop:
planned -> dispatched -> executing -> verifying -> gated -> shipped, with
``blocked`` reachable from the working states and resumable.

Design rules:

- The legal-transition table (``TRANSITIONS``) is declarative data. Every
  edge carries an origin: ``"observed"`` edges are normative -- they are
  evidenced in the estate's actual practice (cited per edge) -- and
  ``"proposed"`` edges are explicitly marked, having no observed evidence.
- Gate verdicts are guards. A transition into ``gated`` requires that a
  verdict was produced; a transition into ``shipped`` requires the verdict
  to pass (driver score at the gate standard with green CI, or green CI
  under the recorded score-skip ruling). Guards are pure functions of
  their inputs: no I/O happens inside the machine.
- Every attempted transition emits a receipt -- accepted transitions and
  refusals alike -- appended to a run record the caller owns (the sink).
- The machine is deterministic and replayable: given the same event
  sequence and the same clock, the same final state and the same receipts
  result. Wall-clock time is only ever read through the injected clock.
"""

from __future__ import annotations

from collections.abc import Callable, MutableSequence
from dataclasses import dataclass, field
from datetime import UTC, datetime
from enum import StrEnum
from typing import Any

__all__ = [
    "EDGES_BY_PAIR",
    "TRANSITIONS",
    "Edge",
    "GPSLError",
    "GateVerdict",
    "GuardRefusedError",
    "IllegalTransitionError",
    "PhaseMachine",
    "State",
    "TransitionReceipt",
]


class State(StrEnum):
    """The canonical GPSL states (ROADMAP Wave 6 set)."""

    PLANNED = "planned"
    DISPATCHED = "dispatched"
    EXECUTING = "executing"
    VERIFYING = "verifying"
    GATED = "gated"
    SHIPPED = "shipped"
    BLOCKED = "blocked"


@dataclass(frozen=True)
class GateVerdict:
    """A gate verdict, consumed by guards as a pure value.

    ``score`` is the driver review score on the estate's 5-point scale
    (``None`` when no score was produced). ``ci`` is the CI state:
    ``"green"``, ``"red"``, ``"pending"`` or ``"unknown"``.
    ``score_skipped`` records that the estate's score-skip ruling applies
    (merge on all-green CI without a score); it never rescues red CI.
    """

    score: float | None = None
    ci: str = "unknown"
    score_skipped: bool = False
    score_required: float = 5.0

    def is_passing(self) -> bool:
        """True when this verdict may pass the gate into ``shipped``."""
        if self.ci != "green":
            return False
        if self.score_skipped:
            return True
        return self.score is not None and self.score >= self.score_required

    def to_dict(self) -> dict[str, Any]:
        return {
            "score": self.score,
            "ci": self.ci,
            "score_skipped": self.score_skipped,
            "score_required": self.score_required,
        }


def _guard_verdict_present(verdict: GateVerdict | None) -> bool:
    """Entering ``gated`` requires that verification produced a verdict."""
    return verdict is not None


def _guard_gate_passing(verdict: GateVerdict | None) -> bool:
    """Entering ``shipped`` requires a passing gate verdict."""
    return verdict is not None and verdict.is_passing()


#: Guard registry: name -> pure predicate over the supplied verdict.
GUARDS: dict[str, Callable[[GateVerdict | None], bool]] = {
    "verdict_present": _guard_verdict_present,
    "gate_passing": _guard_gate_passing,
}


@dataclass(frozen=True)
class Edge:
    """One legal transition. ``origin`` is ``observed`` or ``proposed``."""

    from_state: State
    to_state: State
    guard: str | None = None
    origin: str = "observed"
    evidence: str = ""


# The legal-transition table, as data. Observed edges are normative and
# cite their evidence; proposed edges are marked PROPOSED in ``origin``
# and in the evidence text.
TRANSITIONS: tuple[Edge, ...] = (
    Edge(
        State.PLANNED,
        State.DISPATCHED,
        evidence="desk_lead intake creates a ticket with status 'dispatched' "
        "(omega_prime/routines/desk_lead.py); GSD plan -> dispatch practice",
    ),
    Edge(
        State.PLANNED,
        State.BLOCKED,
        origin="proposed",
        evidence="PROPOSED: no observed planned -> blocked edge; dashboard "
        "queued work can sit blocked, but the flip is not recorded in code",
    ),
    Edge(
        State.DISPATCHED,
        State.EXECUTING,
        evidence="dashboard labels map the executor role to 'executing' "
        "(omega_prime/dashboard/labels.py); dispatched tickets are picked "
        "up by an executor",
    ),
    Edge(
        State.DISPATCHED,
        State.BLOCKED,
        evidence="desk_lead flips a dispatched ticket to 'blocked' when "
        "there is no dispatcher or the dispatcher reports blocked "
        "(omega_prime/routines/desk_lead.py)",
    ),
    Edge(
        State.EXECUTING,
        State.VERIFYING,
        evidence="core-directives phase loop: execute, then 'Verify: run "
        "gates' (omega_prime/prompts/_shared/core-directives.xml); "
        "dashboard labels map the verifier role to 'verifying'",
    ),
    Edge(
        State.EXECUTING,
        State.BLOCKED,
        evidence="dashboard blocks set 'blocked' on working tasks "
        "(omega_prime/dashboard/blocks.py); cron dispositions record "
        "'blocked' inline (omega_prime/cron/scheduler.py)",
    ),
    Edge(
        State.VERIFYING,
        State.GATED,
        guard="verdict_present",
        evidence="verification produces a gate verdict (review score + CI "
        "state) which the merge gate then evaluates; sdlc review handler "
        "consumes the score (omega_prime/sdlc_events/handlers.py)",
    ),
    Edge(
        State.VERIFYING,
        State.EXECUTING,
        evidence="core-directives: 'on failure dispatch fix-ups and "
        "re-verify' -- a failed verification returns work to executing",
    ),
    Edge(
        State.VERIFYING,
        State.BLOCKED,
        evidence="sdlc review handler maps a below-standard review score "
        "to 'blocked' (omega_prime/sdlc_events/handlers.py: score >= 5 "
        "-> working, else blocked)",
    ),
    Edge(
        State.GATED,
        State.SHIPPED,
        guard="gate_passing",
        evidence="merge gate practice: a phase ships only at the gate "
        "standard (driver 5/5 + green CI, or green CI under the "
        "score-skip ruling)",
    ),
    Edge(
        State.GATED,
        State.EXECUTING,
        evidence="core-directives fix-up loop: gate findings are fixed by "
        "returning to execution, then re-verified and re-gated",
    ),
    Edge(
        State.GATED,
        State.BLOCKED,
        origin="proposed",
        evidence="PROPOSED: a gate that can only be cleared by an owner "
        "decision plausibly blocks, but no such edge is recorded in code",
    ),
    Edge(
        State.BLOCKED,
        State.EXECUTING,
        evidence="blocked work resumes to working/executing when its "
        "block clears (dashboard task states; fix-blocks practice)",
    ),
    Edge(
        State.BLOCKED,
        State.PLANNED,
        origin="proposed",
        evidence="PROPOSED: replanning a blocked phase from scratch is "
        "plausible but not observed as a recorded transition",
    ),
    Edge(
        State.BLOCKED,
        State.DISPATCHED,
        origin="proposed",
        evidence="PROPOSED: re-dispatching a blocked phase to a new "
        "executor is plausible but not observed as a recorded transition",
    ),
)

EDGES_BY_PAIR: dict[tuple[State, State], Edge] = {
    (edge.from_state, edge.to_state): edge for edge in TRANSITIONS
}


@dataclass(frozen=True)
class TransitionReceipt:
    """One attempted transition, accepted or refused."""

    seq: int
    from_state: State
    to_state: State
    accepted: bool
    guard: str | None = None
    guard_inputs: dict[str, Any] | None = None
    guard_verdict: bool | None = None
    reason: str = ""
    timestamp: str = ""
    actor: str | None = None
    correlation_id: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "seq": self.seq,
            "from": str(self.from_state),
            "to": str(self.to_state),
            "accepted": self.accepted,
            "guard": self.guard,
            "guard_inputs": self.guard_inputs,
            "guard_verdict": self.guard_verdict,
            "reason": self.reason,
            "timestamp": self.timestamp,
            "actor": self.actor,
            "correlation_id": self.correlation_id,
        }


class GPSLError(Exception):
    """Base class for GPSL transition failures; carries the receipt."""

    def __init__(self, message: str, receipt: TransitionReceipt) -> None:
        super().__init__(message)
        self.receipt = receipt


class IllegalTransitionError(GPSLError):
    """No edge exists in the table for (current state, target state)."""


class GuardRefusedError(GPSLError):
    """The edge exists but its guard refused the supplied verdict."""


def _utc_now_iso() -> str:
    return datetime.now(UTC).isoformat()


@dataclass
class PhaseMachine:
    """A GPSL machine for one phase / work-unit.

    ``sink`` is the caller-owned run record: a mutable sequence the
    receipts are appended to (a plain list is created when omitted).
    ``clock`` supplies ISO timestamps; inject a deterministic clock for
    replay. State changes only through :meth:`transition`.
    """

    state: State = State.PLANNED
    sink: MutableSequence[TransitionReceipt] | None = None
    clock: Callable[[], str] = _utc_now_iso
    _record: list[TransitionReceipt] = field(default_factory=list, init=False)

    def __post_init__(self) -> None:
        self.state = State(self.state)
        if self.sink is None:
            self.sink = self._record
        else:
            self._record = list(self.sink)  # type: ignore[arg-type]

    @property
    def history(self) -> tuple[TransitionReceipt, ...]:
        """Every receipt this machine has emitted, in order."""
        return tuple(self._record)

    def can(self, to: State | str, *, verdict: GateVerdict | None = None) -> bool:
        """True when ``transition(to, verdict=verdict)`` would be accepted.

        Pure query: emits no receipt and changes no state.
        """
        edge = EDGES_BY_PAIR.get((self.state, State(to)))
        if edge is None:
            return False
        if edge.guard is None:
            return True
        return GUARDS[edge.guard](verdict)

    def transition(
        self,
        to: State | str,
        *,
        verdict: GateVerdict | None = None,
        actor: str | None = None,
        correlation_id: str | None = None,
    ) -> TransitionReceipt:
        """Move to ``to``, emitting a receipt either way.

        Returns the accepted receipt. Raises
        :class:`IllegalTransitionError` when no edge exists, or
        :class:`GuardRefusedError` when the edge's guard refuses; both
        carry the refusal receipt, which is also appended to the sink.
        """
        target = State(to)
        edge = EDGES_BY_PAIR.get((self.state, target))
        guard_inputs = verdict.to_dict() if verdict is not None else None
        if edge is None:
            receipt = self._emit(
                target,
                accepted=False,
                guard=None,
                guard_inputs=guard_inputs,
                guard_verdict=None,
                reason=f"no legal transition {self.state} -> {target}",
                actor=actor,
                correlation_id=correlation_id,
            )
            raise IllegalTransitionError(str(receipt.reason), receipt)
        guard_verdict: bool | None = None
        if edge.guard is not None:
            guard_verdict = GUARDS[edge.guard](verdict)
            if not guard_verdict:
                receipt = self._emit(
                    target,
                    accepted=False,
                    guard=edge.guard,
                    guard_inputs=guard_inputs,
                    guard_verdict=False,
                    reason=f"guard {edge.guard} refused {self.state} -> {target}",
                    actor=actor,
                    correlation_id=correlation_id,
                )
                raise GuardRefusedError(str(receipt.reason), receipt)
        receipt = self._emit(
            target,
            accepted=True,
            guard=edge.guard,
            guard_inputs=guard_inputs,
            guard_verdict=guard_verdict,
            reason="",
            actor=actor,
            correlation_id=correlation_id,
        )
        self.state = target
        return receipt

    def _emit(
        self,
        target: State,
        *,
        accepted: bool,
        guard: str | None,
        guard_inputs: dict[str, Any] | None,
        guard_verdict: bool | None,
        reason: str,
        actor: str | None,
        correlation_id: str | None,
    ) -> TransitionReceipt:
        receipt = TransitionReceipt(
            seq=len(self._record),
            from_state=self.state,
            to_state=target,
            accepted=accepted,
            guard=guard,
            guard_inputs=guard_inputs,
            guard_verdict=guard_verdict,
            reason=reason,
            timestamp=self.clock(),
            actor=actor,
            correlation_id=correlation_id,
        )
        self._record.append(receipt)
        if self.sink is not self._record:
            self.sink.append(receipt)  # type: ignore[union-attr]
        return receipt

    @classmethod
    def replay(
        cls,
        events: list[dict[str, Any]],
        *,
        initial: State | str = State.PLANNED,
        clock: Callable[[], str] = _utc_now_iso,
    ) -> PhaseMachine:
        """Rebuild a machine from a recorded event sequence.

        Each event is a dict with ``to`` and optional ``verdict`` (a
        :class:`GateVerdict` or its dict form), ``actor`` and
        ``correlation_id``. Refusals in the original run are not
        replayable events -- replaying one raises, exactly as it did
        live. Given the same events and clock, the resulting state and
        receipts equal the original run's accepted prefix.
        """
        machine = cls(state=State(initial), clock=clock)
        for event in events:
            verdict = event.get("verdict")
            if isinstance(verdict, dict):
                verdict = GateVerdict(**verdict)
            machine.transition(
                event["to"],
                verdict=verdict,
                actor=event.get("actor"),
                correlation_id=event.get("correlation_id"),
            )
        return machine
