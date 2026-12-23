"""H-2 yolo ruling (2026-12-23, Option B): per-surface, in code only.

Wave 5 ported Hermes' yolo mechanics behind the owner gate; Wave 6
wired the gate through `core_wiring.attach_core`. The owner has now
ruled: "Enable yolo under my control, per-surface in code."

This suite pins what that ruling means, exactly:

- `attach_core` is the ONE named production surface: a call site may
  pass `yolo_owner_approved=True` literally in code, and that gate
  then allows gated calls with `decided_by="yolo"`, with the
  toggle / restore / transfer mechanics working.
- Every shipped call site keeps the default `False`: a default gate
  still raises `YoloNotEnabledError` on every enable path, including
  the frozen launch flag on its own.
- No session-shaped route enables it: not an environment variable,
  not a session row / config dict, not tool-call arguments claiming
  yolo, not a direct poke at the gate's `YoloState`, and not an
  `OmegaPrimeAgent` loop option (the runtime never forwards it).
"""

from __future__ import annotations

import inspect
from types import SimpleNamespace

import pytest

from omega_prime.agent import approval, core_wiring, runtime
from omega_prime.agent.approval import ApprovalGate, YoloNotEnabledError
from omega_prime.agent.core_wiring import attach_core
from omega_prime.agent.turn_tool_round import run_tool_round

# -- (a) the named surface: attach_core with the flag written in code ----------


def test_attach_core_owner_surface_allows_gated_call_as_yolo() -> None:
    agent = SimpleNamespace()
    attach_core(agent, session_key="sess", yolo_owner_approved=True)
    gate = agent.approval_gate
    assert gate.yolo_owner_approved is True

    gate.enable_session_yolo("sess")
    assert gate.is_session_yolo_enabled("sess") is True
    decision = gate.check(
        approval.ApprovalRequest("deploy", session_key="sess")
    )
    assert decision.decision == "allow"
    assert decision.decided_by == "yolo"


def test_owner_surface_toggle_restore_transfer_mechanics() -> None:
    agent = SimpleNamespace()
    attach_core(agent, yolo_owner_approved=True)
    gate = agent.approval_gate

    # toggle: on, then off — while off, the gate prompts again
    assert gate.toggle_session_yolo("s") is True
    assert gate.toggle_session_yolo("s") is False
    assert gate.is_session_yolo_enabled("s") is False
    assert (
        gate.check(approval.ApprovalRequest("run", session_key="s")).decision
        == "prompt"
    )
    # restore: a persisted ON re-arms once, in a fresh process shape
    assert gate.restore_session_yolo("s", True) is True
    assert gate.restore_session_yolo("s", True) is False  # already on
    assert gate.restore_session_yolo("other", False) is False
    # transfer: the bypass moves with a session rotation, not copies
    gate.yolo.transfer_session_yolo("s", "s2")
    assert gate.is_session_yolo_enabled("s") is False
    assert gate.is_session_yolo_enabled("s2") is True
    decision = gate.check(approval.ApprovalRequest("run", session_key="s2"))
    assert decision.decision == "allow"
    assert decision.decided_by == "yolo"
    # the session-row marker follows the live bypass
    assert gate.yolo.with_session_yolo({}, "s2") == {"yolo_mode": True}
    assert gate.yolo.with_session_yolo({}, "s") == {}


def test_owner_surface_tool_round_runs_gated_tool() -> None:
    agent = SimpleNamespace()
    attach_core(agent, session_key="sess", yolo_owner_approved=True)
    agent.approval_gate.enable_session_yolo("sess")
    calls: list[str] = []
    agent.tools = {"deploy": lambda: calls.append("deploy") or "done"}
    agent.pending_steer = None
    agent.approval_gated_tools = frozenset({"deploy"})
    agent.session_name = "sess"
    messages: list = []
    run_tool_round(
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
    assert calls == ["deploy"]  # the gated tool actually ran under yolo
    assert messages[-1]["content"] == "done"
    assert agent.approval_gate.pending() == []  # no prompt was parked


# -- (b) the default: every enable path still raises ----------------------------


def test_attach_core_default_keeps_yolo_off() -> None:
    agent = SimpleNamespace()
    attach_core(agent, session_key="sess")
    gate = agent.approval_gate
    assert gate.yolo_owner_approved is False
    assert gate.is_session_yolo_enabled("sess") is False
    with pytest.raises(YoloNotEnabledError):
        gate.enable_session_yolo("sess")
    with pytest.raises(YoloNotEnabledError):
        gate.toggle_session_yolo("sess")
    with pytest.raises(YoloNotEnabledError):
        gate.restore_session_yolo("sess", True)
    # nothing was bypassed by the attempts: the gate still prompts
    assert (
        gate.check(approval.ApprovalRequest("run", session_key="sess")).decision
        == "prompt"
    )


def test_default_gate_every_enable_path_raises() -> None:
    gate = ApprovalGate()
    with pytest.raises(YoloNotEnabledError) as caught:
        gate.enable_session_yolo("s")
    assert "approvals still gate" in str(caught.value)
    with pytest.raises(YoloNotEnabledError):
        gate.toggle_session_yolo("s", True)
    with pytest.raises(YoloNotEnabledError):
        gate.restore_session_yolo("s", True)
    # the frozen launch flag alone does not open it either: Hermes'
    # process-wide `--yolo` also requires the owner flag
    frozen = ApprovalGate(frozen_yolo=True)
    assert frozen.is_session_yolo_enabled("s") is False
    assert (
        frozen.check(approval.ApprovalRequest("run", session_key="s")).decision
        == "prompt"
    )
    # ...and with the owner flag written in code, frozen does bypass
    frozen_approved = ApprovalGate(frozen_yolo=True, yolo_owner_approved=True)
    assert frozen_approved.is_session_yolo_enabled("anyone") is True


# -- (c) no session-shaped route enables it --------------------------------------


def test_environment_cannot_enable_yolo(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in (
        "OMEGA_PRIME_YOLO",
        "OMEGA_PRIME_YOLO_OWNER_APPROVED",
        "YOLO_OWNER_APPROVED",
        "OMEGA_YOLO",
    ):
        monkeypatch.setenv(name, "true")
    agent = SimpleNamespace()
    attach_core(agent, session_key="sess")
    assert agent.approval_gate.yolo_owner_approved is False
    with pytest.raises(YoloNotEnabledError):
        agent.approval_gate.enable_session_yolo("sess")


def test_session_data_and_call_arguments_cannot_enable_yolo() -> None:
    gate = ApprovalGate()
    # a session row claiming yolo_mode is data, not authority: feeding
    # it through the state helper changes nothing on the gate
    row = gate.yolo.with_session_yolo({"yolo_mode": True}, "s")
    assert row == {"yolo_mode": True}  # passed through, not consulted
    assert gate.is_session_yolo_enabled("s") is False
    # a tool call whose arguments claim yolo still prompts
    decision = gate.check(
        approval.ApprovalRequest(
            "deploy",
            arguments={"yolo": True, "yolo_mode": True},
            session_key="s",
        )
    )
    assert decision.decision == "prompt"
    # even a direct poke at the gate's YoloState set does not bypass:
    # the gate consults the set only behind the owner flag
    gate.yolo.enable_session_yolo("s")
    assert gate.is_session_yolo_enabled("s") is False
    assert (
        gate.check(approval.ApprovalRequest("deploy", session_key="s")).decision
        == "prompt"
    )


def test_agent_loop_options_cannot_enable_yolo(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from omega_prime.agent.model import ScriptedModel
    from omega_prime.tools.registry import ToolRegistry

    monkeypatch.setenv("OMEGA_PRIME_YOLO_OWNER_APPROVED", "true")
    # the runtime consumes only its named core-wiring options; a
    # yolo flag arriving as a loop option is refused by the loop's
    # own dataclass, and a normally built agent stays gated off
    with pytest.raises(TypeError):
        runtime.OmegaPrimeAgent(
            ScriptedModel([{"role": "assistant", "content": "hi"}]),
            registry=ToolRegistry(),
            yolo_owner_approved=True,
        )
    with runtime.OmegaPrimeAgent(
        ScriptedModel([{"role": "assistant", "content": "hi"}]),
        registry=ToolRegistry(),
    ) as agent:
        assert agent.approval_gate.yolo_owner_approved is False
        with pytest.raises(YoloNotEnabledError):
            agent.approval_gate.enable_session_yolo(agent.session_name)


def test_enablement_surface_is_exactly_attach_core() -> None:
    # the flag exists on attach_core, defaulting off, and on the gate
    params = inspect.signature(attach_core).parameters
    assert params["yolo_owner_approved"].default is False
    # the production runtime never forwards it: its source carries no
    # reference to the flag at all
    assert "yolo_owner_approved" not in inspect.getsource(runtime)
    # neither module reads the environment or a config file to set it
    for module in (approval, core_wiring):
        source = inspect.getsource(module)
        assert "os.environ" not in source
        assert "getenv" not in source


