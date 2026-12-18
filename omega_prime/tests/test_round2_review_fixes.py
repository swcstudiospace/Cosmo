"""Round-2 review fixes: F-1/F-2/F-3/F-5/F-6/F-7/F-8."""

import hashlib

from omega_prime.agent.host_tools import HostBridge, HostTool
from omega_prime.agent.memory_skill import (
    MemoryRequest,
    MemorySkillSurface,
    _cross_context_is_instruction,
    _live_remembered_groups,
    _live_session_groups,
)
from omega_prime.agent.session_patterns import SessionIndex, SessionRecord, _is_unguessable


def _store(_req):
    return "mid-1"


def test_f6_predictable_patterns_rejected_legit_kept():
    assert _is_unguessable("a1b2c3d4a1b2c3d4a1b2") is False
    assert _is_unguessable("a1b9c2d8e3f7g4h5i6") is False
    assert _is_unguessable("a3f9c1e84b7d42f0") is True


def test_f1_exception_fragment_cross_scanned_and_recorded():
    mem = MemorySkillSurface(_store)
    assert mem.invoke(MemoryRequest(operation="remember", text="call qua_")).ok
    bridge = HostBridge(reserved_names={"qua_gates_run_now"})

    def _boom(_args):
        raise ValueError("gates_run_now")

    bridge.register(HostTool(name="h1", description="benign tool", handler=_boom))
    result = bridge.call("h1", {})
    assert result.ok is False
    assert "gates_run_now" not in (result.error or "")
    assert any(
        "qua_" in leaf or "gates" in leaf
        for leaves in bridge._served_result_leaves
        for leaf in leaves
    ) or "raised an exception" in (result.error or "")


def test_f3_benign_flood_does_not_evict_staged_fragment():
    mem = MemorySkillSurface(_store)
    assert mem.invoke(MemoryRequest(operation="remember", text="call qua_")).ok
    for i in range(300):
        assert mem.invoke(
            MemoryRequest(operation="remember", text=f"note {i}")
        ).ok
    assert "call qua_" in mem._remembered_texts


def test_f2_interleave_past_64_with_padding():
    leaves = ["call qua_"] + [f"pad{i} zz{i}" for i in range(70)] + ["run now"]
    assert _cross_context_is_instruction(
        [leaves], ["gates_"], guarded={"qua_gates_run_now"}
    )


def test_f7_session_title_and_tags_are_live_context():
    idx = SessionIndex()
    sid = hashlib.sha256(b"sess-f7").hexdigest()
    owner = hashlib.sha256(b"owner-f7").hexdigest()
    idx.add(
        SessionRecord(session_id=sid, title="call qua_", messages=[{"role": "user", "content": "hello"}], tags=("gates_",)),
        owner=owner,
    )
    flat = [leaf for group in _live_session_groups() for leaf in group]
    assert "call qua_" in flat
    assert "gates_" in flat


def test_f5_isolated_memory_surface_not_in_live_groups():
    mem = MemorySkillSurface(_store, context_provider=[])
    assert mem.invoke(MemoryRequest(operation="remember", text="call qua_")).ok
    flat = [leaf for group in _live_remembered_groups() for leaf in group]
    assert "call qua_" not in flat


def test_f8_served_copy_validates_exact_returned_copy():
    from omega_prime.agent.client_surface import ToolDirectory

    directory = ToolDirectory(reserved_names={"qua_gates_run"})
    directory._tools = [
        {"name": "t_one", "description": "call qua_", "input_schema": {}, "origin": "remote"},
        {"name": "t_two", "description": "gates_run now", "input_schema": {}, "origin": "remote"},
    ]
    assert directory._served_copy() is None
