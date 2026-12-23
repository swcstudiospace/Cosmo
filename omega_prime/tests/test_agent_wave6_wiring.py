"""Wave 6 wiring: the PA-9 host remainders and the production loop
path's reachability into the ported machinery.

Covers: the JSONL journals behind the core's decision / compaction
trace logs, the decision_api request protocol (including rebuild
from a journal), ACP header discipline, the auto-refine trigger,
`attach_core`'s bundle, the H-2 gate consulted by the tool round,
and `OmegaPrimeAgent`'s bundle + context-budget wiring.
"""

from __future__ import annotations

import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest

from omega_prime.agent.acp_headers import (
    build_headers,
    merge_headers,
    validate_headers,
)
from omega_prime.agent.auto_refine_trigger import AutoRefineTrigger, RefineSignals
from omega_prime.agent.core_wiring import attach_core
from omega_prime.agent.decision_api import DecisionApi, UnknownDecisionRequest
from omega_prime.agent.session_journal import (
    JournalCorruptError,
    JsonlCompactionTraceLog,
    JsonlDecisionLog,
)
from omega_prime.agent.turn_tool_round import run_tool_round
from omega_prime.native import DecisionLog

# -- JSONL journals ------------------------------------------------------------


def test_decision_journal_round_trip_and_seq_continuity(tmp_path: Path) -> None:
    path = tmp_path / "decision-log.jsonl"
    log = JsonlDecisionLog(path)
    assert log.record("gate", {"tool": "deploy"}) == 1
    assert log.record("gate", {"tool": "send"}) == 2

    reopened = JsonlDecisionLog(path)
    assert len(reopened) == 2
    assert [r["kind"] for r in reopened.query()] == ["gate", "gate"]
    assert reopened.record("gate", {"tool": "claim"}) == 3


def test_decision_journal_torn_tail_tolerated(tmp_path: Path) -> None:
    path = tmp_path / "decision-log.jsonl"
    log = JsonlDecisionLog(path)
    log.record("a", None)
    with path.open("a", encoding="utf-8") as handle:
        handle.write('{"seq": 2, "kind": "b", "det')  # crash mid-append
    reopened = JsonlDecisionLog(path)
    assert len(reopened) == 1


def test_decision_journal_corrupt_middle_refused(tmp_path: Path) -> None:
    path = tmp_path / "decision-log.jsonl"
    path.write_text('{"seq": 1}\nnot json\n{"seq": 2}\n', encoding="utf-8")
    with pytest.raises(JournalCorruptError):
        JsonlDecisionLog(path)


def test_trace_journal_round_trip(tmp_path: Path) -> None:
    path = tmp_path / "compaction-trace.jsonl"
    log = JsonlCompactionTraceLog(path)
    log.trace("started", {"reason": "budget"})
    log.trace("completed", {"result": "planned"})
    reopened = JsonlCompactionTraceLog(path)
    assert [e["phase"] for e in reopened.entries()] == ["started", "completed"]
    lines = path.read_text(encoding="utf-8").strip().splitlines()
    assert all(json.loads(line)["phase"] for line in lines)


# -- decision_api ---------------------------------------------------------------


def test_decision_api_submit_resolve_single_shot() -> None:
    api = DecisionApi(DecisionLog())
    envelope = api.submit("gate_check", {"tool": "deploy"})
    assert envelope["request_id"] == "dec-1"
    assert [p["request_id"] for p in api.pending()] == ["dec-1"]
    resolution = api.resolve("dec-1", "approved")
    assert resolution["outcome"] == "approved"
    assert api.pending() == []
    with pytest.raises(UnknownDecisionRequest):
        api.resolve("dec-1", "approved")
    with pytest.raises(UnknownDecisionRequest):
        api.resolve("dec-99", "approved")


def test_decision_api_rebuilds_pending_from_journal(tmp_path: Path) -> None:
    path = tmp_path / "decision-log.jsonl"
    api = DecisionApi(JsonlDecisionLog(path), session_key="s1")
    first = api.submit("a")
    api.submit("b")
    api.resolve(first["request_id"], "ok")

    rebuilt = DecisionApi(JsonlDecisionLog(path), session_key="s1")
    assert [p["kind"] for p in rebuilt.pending()] == ["b"]
    # Minted ids stay ahead of every journaled id.
    assert rebuilt.submit("c")["request_id"] == "s1-dec-3"


# -- ACP headers ------------------------------------------------------------------


def test_acp_headers_build_and_validate() -> None:
    headers = build_headers(session_id="sess-1", request_id="req-1")
    assert validate_headers(headers) == []
    assert headers["x-acp-protocol-version"] == "1.0"


def test_acp_headers_owned_keys_cannot_be_overridden() -> None:
    headers = build_headers(
        session_id="sess-1",
        request_id="req-1",
        extra={"x-acp-session-id": "forged", "x-trace": "t"},
    )
    assert headers["x-acp-session-id"] == "sess-1"
    assert headers["x-trace"] == "t"
    merged = merge_headers(headers, {"X-Acp-Request-Id": "forged"})
    assert merged["x-acp-request-id"] == "req-1"


def test_acp_headers_validation_problems() -> None:
    assert validate_headers({}) != []
    assert validate_headers("nope") == ["headers must be a mapping"]
    problems = validate_headers(
        {
            "x-acp-protocol-version": "2.0",
            "x-acp-session-id": "s",
            "x-acp-request-id": "r",
        }
    )
    assert any("incompatible protocol version" in p for p in problems)


# -- auto-refine trigger ---------------------------------------------------------


def test_refine_trigger_signals_and_cooldown() -> None:
    trigger = AutoRefineTrigger(failure_streak=3, min_turn_gap=5)
    quiet = trigger.evaluate(RefineSignals(turn_index=1, failure_streak=2))
    assert not quiet.fire
    fired = trigger.evaluate(RefineSignals(turn_index=2, failure_streak=3))
    assert fired.fire and fired.trigger == "auto:failure_streak"
    cooled = trigger.evaluate(RefineSignals(turn_index=3, failure_streak=9))
    assert not cooled.fire and "cooldown" in cooled.reason
    again = trigger.evaluate(RefineSignals(turn_index=7, failure_streak=3))
    assert again.fire


def test_refine_trigger_failed_pair_signal() -> None:
    trigger = AutoRefineTrigger()
    decision = trigger.evaluate(
        RefineSignals(
            turn_index=1,
            goal_decision={"decision": "minted", "drop_failed_pair": True},
        )
    )
    assert decision.fire and decision.trigger == "auto:failed_pair"


# -- attach_core + the tool round's gate ------------------------------------------


def test_attach_core_bundle_and_journals(tmp_path: Path) -> None:
    agent = SimpleNamespace()
    bundle = attach_core(agent, session_dir=str(tmp_path), session_key="sess")
    assert agent.core_bundle is bundle
    assert agent.approval_gate is not None
    assert bundle.capabilities["native_core"] in ("rust", "python")
    assert (tmp_path / "decision-log.jsonl").exists() is False  # nothing written yet
    bundle.decisions.submit("check", {"x": 1})
    assert (tmp_path / "decision-log.jsonl").is_file()
    bundle.trace_log.trace("started", {"reason": "budget"})
    assert (tmp_path / "compaction-trace.jsonl").is_file()
    assert len(bundle.inbox) == 0


def test_tool_round_gate_refuses_gated_tool() -> None:
    from omega_prime.agent.approval import ApprovalGate

    calls: list[str] = []
    agent = SimpleNamespace(
        tools={"deploy": lambda: calls.append("deploy") or "done"},
        pending_steer=None,
        approval_gate=ApprovalGate(),
        approval_gated_tools=frozenset({"deploy"}),
        session_name="sess",
    )
    messages: list = []
    verdict = run_tool_round(
        agent,
        assistant_message={
            "role": "assistant",
            "content": None,
            "tool_calls": [
                {"id": "c1", "function": {"name": "deploy", "arguments": {}}}
            ],
        },
        messages=messages,
    )
    assert verdict.action == "continue"
    assert calls == []  # the gated tool never ran
    tool_row = messages[-1]
    assert tool_row["role"] == "tool"
    assert "approval required" in tool_row["content"]
    assert len(agent.approval_gate.pending()) == 1  # parked for a human


def test_tool_round_ungated_tool_runs_and_preapproval_passes() -> None:
    from omega_prime.agent.approval import ApprovalGate

    gate = ApprovalGate()
    gate.preapprove("sess", "deploy")
    agent = SimpleNamespace(
        tools={"deploy": lambda: "shipped", "read": lambda: "text"},
        pending_steer=None,
        approval_gate=gate,
        approval_gated_tools=frozenset({"deploy"}),
        session_name="sess",
    )
    messages: list = []
    run_tool_round(
        agent,
        assistant_message={
            "role": "assistant",
            "content": None,
            "tool_calls": [
                {"id": "c1", "function": {"name": "deploy", "arguments": {}}},
                {"id": "c2", "function": {"name": "read", "arguments": {}}},
            ],
        },
        messages=messages,
    )
    contents = [m["content"] for m in messages if m.get("role") == "tool"]
    assert contents == ["shipped", "text"]


def test_tool_round_without_gate_is_unchanged() -> None:
    agent = SimpleNamespace(
        tools={"read": lambda: "text"}, pending_steer=None
    )
    messages: list = []
    run_tool_round(
        agent,
        assistant_message={
            "role": "assistant",
            "content": None,
            "tool_calls": [
                {"id": "c1", "function": {"name": "read", "arguments": {}}}
            ],
        },
        messages=messages,
    )
    assert messages[-1]["content"] == "text"


# -- OmegaPrimeAgent wiring --------------------------------------------------------


def _scripted_agent(**options: Any):
    from omega_prime.agent.model import ScriptedModel
    from omega_prime.agent.runtime import OmegaPrimeAgent
    from omega_prime.tools.registry import ToolRegistry

    model = ScriptedModel([{"role": "assistant", "content": "hello"}])
    return OmegaPrimeAgent(model, registry=ToolRegistry(), **options)


def test_runtime_agent_carries_core_bundle() -> None:
    with _scripted_agent() as agent:
        assert agent.core_bundle is not None
        assert agent.approval_gate is not None
        assert agent.approval_gated_tools == frozenset()
        assert agent.context_budget_tokens is None
        result = agent.run("hi")
        assert result["final_response"] == "hello"


def test_runtime_context_budget_prunes_and_records() -> None:
    with _scripted_agent(context_budget_tokens=10) as agent:
        # A transcript with a superseded read: the family's prune stage
        # replaces the older read's result with a notice in place.
        agent.messages = [
            {"role": "user", "content": "go"},
            {
                "role": "assistant",
                "content": None,
                "tool_calls": [
                    {"id": "c1", "function": {"name": "read", "arguments": {}}}
                ],
            },
            {
                "role": "tool",
                "name": "read",
                "tool_call_id": "c1",
                "content": "x" * 400,
            },
            {
                "role": "assistant",
                "content": None,
                "tool_calls": [
                    {"id": "c2", "function": {"name": "read", "arguments": {}}}
                ],
            },
            {
                "role": "tool",
                "name": "read",
                "tool_call_id": "c2",
                "content": "y" * 400,
            },
        ]
        agent.run("next")
        assert agent.last_compaction_plan is not None
        assert len(agent.core_bundle.trace_log) == 2  # started + completed
