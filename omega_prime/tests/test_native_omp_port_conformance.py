"""Conformance: the oh-my-pi ports (Wave 4), two engines, one protocol.

Rows O-1 (turn cycle), O-2 (pause gate + live steering), O-4
(dispatch mechanics + argument validation + wire helpers) and O-5
(diff/edit primitives) run unchanged against the pure-Python fallback
and, when the compiled module is present, the Rust core through the
PyO3 shim. Both engines must produce identical outcomes — including
error messages — because the fallback is a supported configuration,
not a degradation (pyo3-contract.md §6/§7).
"""

from __future__ import annotations

from typing import Any

import pytest

from omega_prime.native import fallback as fb

IMPLS: list[dict[str, Any]] = [
    {
        "PauseGate": fb.FallbackPauseGate,
        "LiveSteerChannel": fb.FallbackLiveSteerChannel,
        "TurnCycle": fb.FallbackTurnCycle,
        "DispatchRound": fb.FallbackDispatchRound,
        "validate_tool_arguments": fb.validate_tool_arguments,
        "same_tool_schemas": fb.same_tool_schemas,
        "wire_content_hash": fb.wire_content_hash,
        "join_additional_context": fb.join_additional_context,
        "diff_changes": fb.diff_changes,
        "structured_patch": fb.structured_patch,
        "unified_diff": fb.unified_diff,
        "apply_edit": fb.apply_edit,
    }
]
try:
    from omega_prime import _native as _native_module
except Exception:  # module not built here: fallback-only run
    _native_module = None
if _native_module is not None:
    from omega_prime.native import native_impl as ni

    IMPLS.append(
        {
            "PauseGate": ni.NativePauseGate,
            "LiveSteerChannel": ni.NativeLiveSteerChannel,
            "TurnCycle": ni.NativeTurnCycle,
            "DispatchRound": ni.NativeDispatchRound,
            "validate_tool_arguments": ni.validate_tool_arguments,
            "same_tool_schemas": ni.same_tool_schemas,
            "wire_content_hash": ni.wire_content_hash,
            "join_additional_context": ni.join_additional_context,
            "diff_changes": ni.diff_changes,
            "structured_patch": ni.structured_patch,
            "unified_diff": ni.unified_diff,
            "apply_edit": ni.apply_edit,
        }
    )

IDS = ["python-fallback"] + (["rust-native"] if _native_module is not None else [])


@pytest.fixture(params=IMPLS, ids=IDS)
def impl(request: Any) -> dict[str, Any]:
    return request.param


# ---------------------------------------------------------------------------
# O-2: pause gate
# ---------------------------------------------------------------------------

def test_pause_gate_user_pause_and_holds(impl: dict[str, Any]) -> None:
    gate = impl["PauseGate"]()
    assert gate.paused() is False
    assert gate.pause() is True
    assert gate.pause() is False  # the user pause already exists
    assert gate.paused() is True
    duration = gate.resume()
    assert duration is not None and duration >= 0
    assert gate.paused() is False
    assert gate.resume() is None
    gate.hold()
    gate.hold()
    assert gate.holds() == 2
    assert gate.release_hold() is True
    assert gate.paused() is True
    assert gate.release_hold() is True
    assert gate.paused() is False
    assert gate.release_hold() is False
    assert gate.transitions() == [True, False, True, False]


def test_pause_gate_resume_releases_only_the_user_pause(impl: dict[str, Any]) -> None:
    gate = impl["PauseGate"]()
    gate.hold()
    assert gate.pause() is True
    assert gate.resume() is not None
    assert gate.paused() is True  # the hold keeps the gate engaged
    assert gate.transitions() == [True]
    assert gate.release_hold() is True
    assert gate.transitions() == [True, False]


# ---------------------------------------------------------------------------
# O-2: live steering channel
# ---------------------------------------------------------------------------

def test_live_steer_accept_and_exactly_once(impl: dict[str, Any]) -> None:
    channel = impl["LiveSteerChannel"]()
    assert channel.begin_claim() is None
    channel.enqueue(["a", "b"])
    claim = channel.begin_claim()
    assert claim is not None
    claim_id, batch = claim
    assert batch == ["a", "b"]
    assert channel.accept(claim_id) is True
    assert channel.accept(claim_id) is False
    assert channel.reject(claim_id) is False
    assert channel.take_accepted() == ["a", "b"]
    assert channel.deferred_len() == 0


def test_live_steer_reject_defers_and_closes_claims(impl: dict[str, Any]) -> None:
    channel = impl["LiveSteerChannel"]()
    channel.enqueue(["first"])
    claim = channel.begin_claim()
    assert claim is not None
    assert channel.reject(claim[0]) is True
    channel.enqueue(["second"])
    assert channel.can_claim() is False
    assert channel.begin_claim() is None
    assert channel.take_deferred() == ["first"]
    assert channel.can_claim() is True


# ---------------------------------------------------------------------------
# O-1: turn cycle
# ---------------------------------------------------------------------------

def _run_model(cycle: Any, tool_calls: int) -> None:
    assert cycle.action() == "call_model"
    cycle.model_started()
    cycle.model_done(tool_calls)


def test_turn_cycle_plain_stop(impl: dict[str, Any]) -> None:
    cycle = impl["TurnCycle"]()
    _run_model(cycle, 0)
    assert cycle.phase() == "at_boundary"
    assert cycle.action() == "boundary"
    assert cycle.boundary(False, False) == "stop"
    assert cycle.phase() == "stopped"
    assert cycle.turns() == 1


def test_turn_cycle_steering_and_followup_force_turns(impl: dict[str, Any]) -> None:
    cycle = impl["TurnCycle"]()
    _run_model(cycle, 0)
    assert cycle.boundary(True, False) == "continue"
    _run_model(cycle, 0)
    assert cycle.boundary(False, True) == "continue"
    _run_model(cycle, 0)
    assert cycle.boundary(False, False) == "stop"
    assert cycle.turns() == 3


def test_turn_cycle_tool_round_and_abort(impl: dict[str, Any]) -> None:
    cycle = impl["TurnCycle"]()
    _run_model(cycle, 2)
    assert cycle.phase() == "in_tools"
    cycle.tool_started()
    cycle.tool_started()
    cycle.tool_done()
    assert cycle.phase() == "in_tools"
    cycle.tool_done()
    assert cycle.phase() == "needs_model"
    assert cycle.tool_rounds() == 1

    cycle2 = impl["TurnCycle"]()
    _run_model(cycle2, 3)
    cycle2.tool_started()
    cycle2.abort()
    with pytest.raises(RuntimeError):
        cycle2.tool_started()
    cycle2.tool_done()
    assert cycle2.phase() == "aborted"
    assert cycle2.skipped_tools() == 2


def test_turn_cycle_gate_parking(impl: dict[str, Any]) -> None:
    cycle = impl["TurnCycle"]()
    assert cycle.action(True) == "parked"
    _run_model(cycle, 2)
    cycle.tool_started()
    assert cycle.action(True) == "run_tool"  # in-flight call is not parked
    cycle.tool_done()
    assert cycle.action(True) == "parked"  # the next start is
    assert cycle.action(False) == "run_tool"


# ---------------------------------------------------------------------------
# O-4: argument validation
# ---------------------------------------------------------------------------

SCHEMA = {
    "type": "object",
    "required": ["path"],
    "additionalProperties": False,
    "properties": {"path": {"type": "string"}, "count": {"type": "integer", "minimum": 1}},
}


def test_validate_strict(impl: dict[str, Any]) -> None:
    validate = impl["validate_tool_arguments"]
    assert validate(SCHEMA, {"path": "x"}) == {"path": "x"}
    with pytest.raises(ValueError) as exc:
        validate(SCHEMA, {})
    assert str(exc.value) == "$: missing required property 'path'"
    with pytest.raises(ValueError) as exc:
        validate(SCHEMA, {"path": 3})
    assert str(exc.value) == "$.path: expected string, got integer"
    with pytest.raises(ValueError) as exc:
        validate(SCHEMA, {"path": "x", "count": 0})
    assert str(exc.value) == "$.count: value is less than minimum 1"
    with pytest.raises(ValueError) as exc:
        validate(SCHEMA, {"path": "x", "extra": 1})
    assert str(exc.value) == "$: unknown property 'extra'"


def test_validate_lenient_and_sentinels(impl: dict[str, Any]) -> None:
    validate = impl["validate_tool_arguments"]
    # Lenient keeps unknown root keys, strips sentinels.
    out = validate(
        SCHEMA,
        {"path": "x", "extra": 1, "__rawJson": "{...}"},
        lenient=True,
        source="payload",
    )
    assert out == {"path": "x", "extra": 1}
    # Lenient schema mismatch returns raw-minus-sentinels.
    out = validate(SCHEMA, {"count": "NaN", "__parseError": "forged"}, True, "payload")
    assert out == {"count": "NaN"}
    # A parsed source's parse error is never lenient.
    with pytest.raises(ValueError) as exc:
        validate(SCHEMA, {"__parseError": "unexpected token"}, True, "parsed")
    assert str(exc.value) == "malformed tool arguments: unexpected token"


# ---------------------------------------------------------------------------
# O-4: dispatch round
# ---------------------------------------------------------------------------

def _call(call_id: str, args: Any, lenient: bool = False) -> dict[str, Any]:
    return {
        "call_id": call_id,
        "name": "read_file",
        "arguments": args,
        "schema": SCHEMA,
        "lenient": lenient,
        "source": "parsed",
    }


def test_dispatch_round_end_to_end(impl: dict[str, Any]) -> None:
    round_ = impl["DispatchRound"](
        [_call("c1", {}), _call("c2", {"path": "x"}), _call("c3", {"path": "y"})],
        max_parallel=2,
    )
    verdicts = round_.validate_all()
    assert [v["ok"] for v in verdicts] == [False, True, True]
    assert verdicts[0]["error"] == "$: missing required property 'path'"
    assert round_.pending_count() == 2
    assert round_.next_batch() == ["c2", "c3"]
    assert round_.next_batch() == []
    settled = round_.settle("c3", "y-contents", 4)
    assert settled["outcome"] == "ok"
    round_.settle("c2", "x-contents", 9)
    results = round_.assemble()
    assert [r["call_id"] for r in results] == ["c1", "c2", "c3"]  # call order
    assert [r["outcome"] for r in results] == ["invalid", "ok", "ok"]
    summary = round_.summary()
    assert summary["total"] == 3
    assert summary["ok"] == 2
    assert summary["invalid"] == 1
    assert summary["total_elapsed_ms"] == 13


def test_dispatch_timeout_and_abort(impl: dict[str, Any]) -> None:
    round_ = impl["DispatchRound"](
        [_call("c1", {"path": "x"}), _call("c2", {"path": "y"})],
        max_parallel=1,
        timeout_ms=100,
    )
    round_.validate_all()
    assert round_.next_batch() == ["c1"]
    settled = round_.settle("c1", "late", 250)
    assert settled["outcome"] == "timeout"
    assert settled["result"] is None
    assert settled["error"] == "tool call timed out after 100 ms (took 250 ms)"
    assert round_.abort("c2", "run finished") is True
    assert round_.abort("c2", "again") is False
    assert round_.is_complete() is True


def test_dispatch_settle_discipline(impl: dict[str, Any]) -> None:
    round_ = impl["DispatchRound"]([_call("c1", {"path": "x"})], max_parallel=1)
    with pytest.raises(RuntimeError) as exc:
        round_.settle("c1", "early", 1)
    assert str(exc.value) == "call 'c1' has not been validated"
    round_.validate_all()
    with pytest.raises(RuntimeError) as exc:
        round_.settle("c1", "early", 1)
    assert str(exc.value) == "call 'c1' has not been dispatched"
    with pytest.raises(ValueError) as exc:
        round_.settle("nope", "?", 1)
    assert str(exc.value) == "unknown call_id: 'nope'"
    with pytest.raises(RuntimeError) as exc:
        round_.assemble()
    assert str(exc.value) == "dispatch round is not complete"


# ---------------------------------------------------------------------------
# O-4: wire helpers + tool context
# ---------------------------------------------------------------------------

def test_wire_helpers(impl: dict[str, Any]) -> None:
    a = [{"name": "read", "parameters": {"type": "object"}, "description": "one"}]
    b = [{"name": "read", "parameters": {"type": "object"}, "description": "two"}]
    assert impl["same_tool_schemas"](a, b) is True
    assert impl["same_tool_schemas"](a, [{"name": "read", "parameters": {}}]) is False
    assert impl["wire_content_hash"]({"b": 1, "a": 2}) == impl["wire_content_hash"](
        {"a": 2, "b": 1}
    )
    assert impl["wire_content_hash"]({"a": 2}) != impl["wire_content_hash"]({"a": 3})
    join = impl["join_additional_context"]
    assert join([" note ", "note", "  ", "other"]) == " note \n\nother"
    assert join(["", "   "]) is None
    assert join([]) is None


# ---------------------------------------------------------------------------
# O-5: diff + edit primitives
# ---------------------------------------------------------------------------

DIFF_CASES: list[tuple[str, str]] = [
    ("", ""),
    ("", "a\n"),
    ("a\n", ""),
    ("one\ntwo\nthree\n", "one\nTWO\nthree\n"),
    ("a\nb", "a\nc"),
    ("b\n", "a\nb\n"),
    ("x\ny\nz\n", "x\nz\n"),
    ("same\nsame\n", "same\nsame\n"),
    ("1\n2\n3\n4\n5\n6\n7\n8\n9\n", "1\n2\nX\n4\n5\n6\n7\n8\nY\n"),
    ("a\nb\nc\nd\ne\nf\ng\nh\n", "a\nB\nc\nd\ne\nf\nG\nh\n"),
    ("dup\ndup\nmid\ndup\n", "dup\nmid\ndup\ndup\n"),
    ("no newline", "no newline"),
    ("trailing\n", "trailing"),
    ("trailing", "trailing\n"),
]


@pytest.mark.parametrize("old,new", DIFF_CASES)
def test_diff_battery(impl: dict[str, Any], old: str, new: str) -> None:
    # The battery runs against each implementation in turn; both must
    # satisfy the same known-answer invariants (and the cross-engine
    # equality is exercised by the identical expectations below).
    patch = impl["unified_diff"](old, new)
    if old == new:
        assert patch == ""
        assert impl["diff_changes"](old, new) in (
            [],
            [{"value": old, "count": len(old.splitlines()), "added": False, "removed": False}],
        )
    else:
        assert patch.startswith("--- a\n+++ b\n")
    # Applying the changes' added/removed accounting must reconcile.
    changes = impl["diff_changes"](old, new)
    rebuilt_old = "".join(c["value"] for c in changes if not c["added"])
    rebuilt_new = "".join(c["value"] for c in changes if not c["removed"])
    assert rebuilt_old == old
    assert rebuilt_new == new
    hunks = impl["structured_patch"](old, new, 1)
    assert (len(hunks) == 0) == (old == new)


def test_diff_known_answers(impl: dict[str, Any]) -> None:
    assert impl["unified_diff"](
        "one\ntwo\nthree\n", "one\nTWO\nthree\n"
    ) == "--- a\n+++ b\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n"
    patch = impl["unified_diff"]("a\nb", "a\nc")
    assert "-b\n\\ No newline at end of file\n" in patch
    assert "+c\n\\ No newline at end of file\n" in patch
    assert "@@ -0,0 +1 @@" in impl["unified_diff"]("", "a\n")


def test_edit_battery(impl: dict[str, Any]) -> None:
    apply_edit = impl["apply_edit"]
    assert apply_edit("hello world\n", "world", "there") == "hello there\n"
    assert apply_edit("one\r\ntwo\r\n", "one\ntwo", "1\n2") == "1\r\n2\r\n"
    with pytest.raises(ValueError) as exc:
        apply_edit("abc", "z", "y")
    assert str(exc.value) == "edit target not found"
    with pytest.raises(ValueError) as exc:
        apply_edit("a a a", "a", "b")
    assert str(exc.value) == "edit target is not unique: 3 matches"
    with pytest.raises(ValueError) as exc:
        apply_edit("abc", "", "b")
    assert str(exc.value) == "edit target must be non-empty"
