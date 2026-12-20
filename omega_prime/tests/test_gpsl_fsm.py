"""GPSL FSM: edge table, guards, receipts, replay determinism."""

from __future__ import annotations

import pytest

from omega_prime.gpsl import (
    EDGES_BY_PAIR,
    TRANSITIONS,
    GateVerdict,
    GuardRefusedError,
    IllegalTransitionError,
    PhaseMachine,
    State,
)

PASSING = GateVerdict(score=5.0, ci="green")
SKIP_PASSING = GateVerdict(score=None, ci="green", score_skipped=True)
LOW_SCORE = GateVerdict(score=4.0, ci="green")
RED_CI = GateVerdict(score=5.0, ci="red")


def _clock() -> object:
    ticks = iter(range(1000))
    return lambda: f"t{next(ticks):04d}"


def _machine(state: State = State.PLANNED) -> PhaseMachine:
    return PhaseMachine(state=state, clock=_clock())  # type: ignore[arg-type]


def _verdict_for(edge_from: State, edge_to: State) -> GateVerdict | None:
    pair = (edge_from, edge_to)
    if pair == (State.VERIFYING, State.GATED):
        return PASSING
    if pair == (State.GATED, State.SHIPPED):
        return PASSING
    return None


# --- Edge table as data ---------------------------------------------------


def test_table_covers_exactly_the_roadmap_states():
    states = {edge.from_state for edge in TRANSITIONS} | {
        edge.to_state for edge in TRANSITIONS
    }
    assert states == set(State)
    assert len(TRANSITIONS) == len(EDGES_BY_PAIR)  # no duplicate pairs


def test_proposed_edges_are_explicitly_marked():
    for edge in TRANSITIONS:
        assert edge.origin in ("observed", "proposed")
        if edge.origin == "proposed":
            assert "PROPOSED" in edge.evidence
        assert edge.evidence  # every edge cites its basis


def test_shipped_is_terminal():
    assert not [e for e in TRANSITIONS if e.from_state is State.SHIPPED]


@pytest.mark.parametrize(
    "edge", TRANSITIONS, ids=lambda e: f"{e.from_state}->{e.to_state}"
)
def test_every_legal_edge_is_accepted(edge):
    machine = _machine(edge.from_state)
    receipt = machine.transition(
        edge.to_state, verdict=_verdict_for(edge.from_state, edge.to_state)
    )
    assert receipt.accepted
    assert machine.state is edge.to_state


@pytest.mark.parametrize(
    ("start", "target"),
    [
        (State.PLANNED, State.EXECUTING),
        (State.PLANNED, State.VERIFYING),
        (State.PLANNED, State.GATED),
        (State.PLANNED, State.SHIPPED),
        (State.DISPATCHED, State.PLANNED),
        (State.DISPATCHED, State.VERIFYING),
        (State.DISPATCHED, State.SHIPPED),
        (State.EXECUTING, State.PLANNED),
        (State.EXECUTING, State.DISPATCHED),
        (State.EXECUTING, State.GATED),
        (State.EXECUTING, State.SHIPPED),
        (State.VERIFYING, State.PLANNED),
        (State.VERIFYING, State.DISPATCHED),
        (State.VERIFYING, State.SHIPPED),
        (State.GATED, State.PLANNED),
        (State.GATED, State.VERIFYING),
        (State.GATED, State.DISPATCHED),
        (State.SHIPPED, State.EXECUTING),
        (State.SHIPPED, State.BLOCKED),
        (State.BLOCKED, State.VERIFYING),
        (State.BLOCKED, State.GATED),
        (State.BLOCKED, State.SHIPPED),
    ],
)
def test_illegal_edges_are_refused(start, target):
    machine = _machine(start)
    with pytest.raises(IllegalTransitionError):
        machine.transition(target, verdict=PASSING)
    assert machine.state is start


# --- Guards -----------------------------------------------------------------


def _at_gated() -> PhaseMachine:
    machine = _machine()
    machine.transition(State.DISPATCHED)
    machine.transition(State.EXECUTING)
    machine.transition(State.VERIFYING)
    machine.transition(State.GATED, verdict=PASSING)
    return machine


def test_verifying_to_gated_requires_a_verdict():
    machine = _machine(State.VERIFYING)
    with pytest.raises(GuardRefusedError):
        machine.transition(State.GATED)
    assert machine.state is State.VERIFYING
    assert machine.can(State.GATED) is False
    assert machine.can(State.GATED, verdict=PASSING) is True


def test_shipped_requires_passing_verdict():
    for verdict in (None, LOW_SCORE, RED_CI, GateVerdict(ci="pending")):
        machine = _at_gated()
        with pytest.raises(GuardRefusedError):
            machine.transition(State.SHIPPED, verdict=verdict)
        assert machine.state is State.GATED


def test_shipped_accepts_five_of_five_green_and_score_skip_green():
    for verdict in (PASSING, SKIP_PASSING):
        machine = _at_gated()
        machine.transition(State.SHIPPED, verdict=verdict)
        assert machine.state is State.SHIPPED


def test_score_skip_never_rescues_red_ci():
    machine = _at_gated()
    with pytest.raises(GuardRefusedError):
        machine.transition(
            State.SHIPPED,
            verdict=GateVerdict(score=None, ci="red", score_skipped=True),
        )


# --- Receipts -----------------------------------------------------------------


def test_refusals_emit_receipts_to_the_caller_sink():
    sink: list = []
    machine = PhaseMachine(sink=sink, clock=_clock())  # type: ignore[arg-type]
    with pytest.raises(IllegalTransitionError) as caught:
        machine.transition(State.SHIPPED, actor="tester", correlation_id="c-1")
    assert sink == [caught.value.receipt]
    receipt = sink[0]
    assert receipt.accepted is False
    assert receipt.from_state is State.PLANNED
    assert receipt.actor == "tester"
    assert receipt.correlation_id == "c-1"
    assert machine.history == tuple(sink)


def test_accepted_receipt_records_guard_inputs_and_verdict():
    machine = _at_gated()
    receipt = machine.transition(State.SHIPPED, verdict=PASSING, actor="driver")
    assert receipt.guard == "gate_passing"
    assert receipt.guard_verdict is True
    assert receipt.guard_inputs == PASSING.to_dict()
    assert receipt.seq == len(machine.history) - 1


def test_can_is_a_pure_query():
    machine = _machine()
    assert machine.can(State.DISPATCHED) is True
    assert machine.can(State.SHIPPED) is False
    assert machine.history == ()
    assert machine.state is State.PLANNED


# --- End-to-end paths ---------------------------------------------------------


def test_happy_path_planned_to_shipped():
    machine = _machine()
    for target, verdict in [
        (State.DISPATCHED, None),
        (State.EXECUTING, None),
        (State.VERIFYING, None),
        (State.GATED, PASSING),
        (State.SHIPPED, PASSING),
    ]:
        machine.transition(target, verdict=verdict)
    assert machine.state is State.SHIPPED
    assert [r.accepted for r in machine.history] == [True] * 5
    assert [r.seq for r in machine.history] == list(range(5))


def test_blocked_loop_executing_blocked_executing():
    machine = _machine()
    machine.transition(State.DISPATCHED)
    machine.transition(State.EXECUTING)
    machine.transition(State.BLOCKED)
    machine.transition(State.EXECUTING)
    machine.transition(State.VERIFYING)
    assert machine.state is State.VERIFYING


def test_gate_failure_fix_up_loop():
    machine = _at_gated()
    machine.transition(State.EXECUTING)  # fix-ups
    machine.transition(State.VERIFYING)
    machine.transition(State.GATED, verdict=PASSING)
    machine.transition(State.SHIPPED, verdict=PASSING)
    assert machine.state is State.SHIPPED


# --- Replay determinism ---------------------------------------------------------


def test_replay_reproduces_state_and_receipts():
    events = [
        {"to": "dispatched", "actor": "lead", "correlation_id": "run-1"},
        {"to": "executing", "actor": "executor", "correlation_id": "run-1"},
        {"to": "blocked", "actor": "executor", "correlation_id": "run-1"},
        {"to": "executing", "actor": "executor", "correlation_id": "run-1"},
        {"to": "verifying", "actor": "verifier", "correlation_id": "run-1"},
        {"to": "gated", "verdict": PASSING.to_dict(), "correlation_id": "run-1"},
        {"to": "shipped", "verdict": PASSING.to_dict(), "correlation_id": "run-1"},
    ]
    first = PhaseMachine.replay(events, clock=_clock())  # type: ignore[arg-type]
    second = PhaseMachine.replay(events, clock=_clock())  # type: ignore[arg-type]
    assert first.state is second.state is State.SHIPPED
    assert [r.to_dict() for r in first.history] == [r.to_dict() for r in second.history]


def test_string_states_are_accepted():
    machine = _machine()
    machine.transition("dispatched")
    assert machine.state is State.DISPATCHED
    with pytest.raises(ValueError):
        machine.transition("bogus")
