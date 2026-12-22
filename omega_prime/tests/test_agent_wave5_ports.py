"""Unit tests for the Wave 5 Python ports.

H-1 loop deltas, H-2 approval machinery (mechanics behind the §7.4
gate posture; yolo enable owner-gated), H-3 auxiliary resilience,
H-4/O-7/E-1 provider adapter patterns, H-5 code execution lifecycle,
H-6 memory contracts, H-7 compression family, O-9 wire patterns,
E-7 observability stats. All surfaces are self-contained: no live
provider calls, no network, no subprocess.
"""

from __future__ import annotations

import pytest

from omega_prime.agent import (
    approval,
    loop_deltas,
)
from omega_prime.agent import (
    auxiliary_resilience as aux,
)
from omega_prime.agent import (
    code_execution as codeexec,
)
from omega_prime.agent import (
    memory_manager as mem,
)
from omega_prime.agent import (
    observability_stats as stats,
)
from omega_prime.agent import (
    provider_adapters as providers,
)
from omega_prime.agent import (
    wire_protocol as wire,
)
from omega_prime.agent.compression_family import compress_family, micro_compact

# -- H-3: auxiliary resilience -------------------------------------------------


def test_normalize_fallback_entries() -> None:
    assert aux.normalize_fallback_entries({"provider": "p", "model": "m"}) == [
        {"provider": "p", "model": "m"}
    ]
    assert aux.normalize_fallback_entries(
        [{"provider": "p", "model": "m"}, {"provider": "x"}, "junk", None]
    ) == [{"provider": "p", "model": "m"}]
    assert aux.normalize_fallback_entries(None) == []
    assert aux.normalize_fallback_entries("nope") == []


def test_walk_fallback_chain_picks_first_resolvable() -> None:
    def resolve(entry):
        if entry["provider"] == "dead":
            raise KeyError
        if entry["provider"] == "keyless":
            return None
        return f"client-{entry['provider']}"

    pick = aux.walk_fallback_chain(
        [
            {"provider": "dead", "model": "a"},
            {"provider": "keyless", "model": "b"},
            {"provider": "live", "model": "c"},
        ],
        resolve,
    )
    assert pick.client == "client-live"
    assert pick.index == 2

    refused = aux.walk_fallback_chain(
        [{"provider": "dead", "model": "a"}, {"provider": "keyless", "model": "b"}],
        resolve,
    )
    assert refused.client is None
    assert refused.index == -1
    # a bare KeyError() names its type; a None resolution names the cause
    assert refused.refused == (
        ("dead", "KeyError"),
        ("keyless", "no usable credentials"),
    )


def test_walk_fallback_chain_bound_provider() -> None:
    pick = aux.walk_fallback_chain(
        [{"provider": "moa", "model": "preset"}],
        lambda entry: object(),
        bound_providers=frozenset({"moa"}),
    )
    assert pick.bound is True
    assert pick.client is None
    assert pick.index == 0


def test_quarantine_transient_and_long_default() -> None:
    now = [1000.0]
    quarantine = aux.CandidateQuarantine(clock=lambda: now[0])
    assert aux.fallback_candidate_quarantine_ttl("rate limit") == 60.0
    assert aux.fallback_candidate_quarantine_ttl("billing") is None
    quarantine.mark_unhealthy("cand-a", "rate limit")
    assert quarantine.is_quarantined("cand-a") is True
    now[0] += 61.0
    assert quarantine.is_quarantined("cand-a") is False
    quarantine.mark_unhealthy("cand-b", "billing")
    now[0] += 100_000.0
    assert quarantine.is_quarantined("cand-b") is True  # long default: no expiry
    assert quarantine.clear("cand-b") is True
    assert quarantine.is_quarantined("cand-b") is False


def test_rate_limit_ladder() -> None:
    assert aux.rate_limit_wait(None, 1, 0.5) == 1.0
    assert aux.rate_limit_wait(None, 2, 0.5) == 2.0
    assert aux.rate_limit_wait(None, 5, 0.5) == 4.0  # cap
    assert aux.rate_limit_wait(3.0, 1) == 3.0
    # a declared cooldown over the cap is not waited out
    assert aux.rate_limit_wait(30.0, 1) is None
    ladder = aux.RateLimitLadder()
    assert ladder.next_wait(None) == 1.0
    assert ladder.next_wait(None) is None  # the one retry is spent
    ladder.reset()
    assert ladder.next_wait(30.0) is None  # long cooldown: rotate instead


def test_capability_memory() -> None:
    memory = aux.CapabilityMemory()
    assert memory.is_rejected("OpenAI", "GPT-X", "structured") is False
    memory.remember_rejection("openai", "gpt-x", "structured")
    assert memory.is_rejected("OpenAI", "GPT-X", "structured") is True
    assert memory.forget("openai", "gpt-x", "structured") is True
    assert memory.is_rejected("openai", "gpt-x", "structured") is False


def test_stream_watchdog() -> None:
    now = [0.0]
    watchdog = aux.StreamWatchdog(timeout_seconds=10.0, clock=lambda: now[0])
    assert watchdog.stalled() is False
    watchdog.start()
    now[0] = 5.0
    watchdog.note_chunk()
    assert watchdog.stalled() is False
    now[0] = 16.0
    assert watchdog.stalled() is True
    watchdog.note_recovery()
    assert watchdog.stalled() is False
    assert watchdog.recoveries == 1


# -- H-4 / O-7 / E-1: provider adapter patterns ---------------------------------


def test_stream_config_clamping() -> None:
    config = providers.StreamConfig(model="m", max_tokens=999_999)
    assert config.clamped(1000).max_tokens == 1000
    assert providers.StreamConfig(model="m", max_tokens=0).clamped(1000).max_tokens == 1
    assert providers.StreamConfig(model="m", max_tokens=50).clamped(1000).max_tokens == 50


def test_auth_patterns() -> None:
    assert providers.auth_headers("bearer", "tok") == {"Authorization": "Bearer tok"}
    assert providers.auth_headers("x-api-key", "tok") == {"x-api-key": "tok"}
    assert providers.auth_headers("api-key", "tok") == {"api-key": "tok"}
    assert providers.auth_headers("bearer", None) == {}
    assert providers.auth_headers("none", "tok") == {}
    with pytest.raises(ValueError):
        providers.auth_headers("weird", "tok")
    assert providers.normalize_base_url(" https://x.test/v1/ ") == "https://x.test/v1"
    family = providers.adapter_family("anthropic")
    assert family is not None
    assert family.headers("k") == {"x-api-key": "k"}
    assert family.base_url() == "https://api.anthropic.com"
    assert providers.adapter_family("nope") is None


def test_credential_pool_rotation_and_identity() -> None:
    pool = providers.CredentialPool(
        "openai",
        [
            providers.CredentialPoolEntry("e1", "tok-1"),
            providers.CredentialPoolEntry("e2", "tok-2", models=frozenset({"m2"})),
        ],
    )
    assert pool.has_credentials() is True
    assert pool.next_available("m1").entry_id == "e1"  # e2 does not serve m1
    assert pool.next_available("m2").entry_id == "e2"
    pool.mark_exhausted("e1")
    assert pool.has_available("m1") is False
    assert pool.next_available("m2").entry_id == "e2"
    # a refresh replaces the token, never the identity
    pool.refresh_credential("e1", "tok-1-rotated")
    entry = pool.entries()[0]
    assert entry.entry_id == "e1"
    assert entry.credential == "tok-1-rotated"
    pool.restore("e1")
    assert pool.has_available("m1") is True


# -- H-1: loop deltas ---------------------------------------------------------------


def test_loop_route_state_and_chain_setup() -> None:
    state = loop_deltas.LoopRouteState(provider="primary", model="pm")
    chain = loop_deltas.init_fallback_chain(
        state, [{"provider": "fb", "model": "fm"}, {"provider": "bad"}]
    )
    assert chain == [{"provider": "fb", "model": "fm"}]
    assert state.fallback_model == {"provider": "fb", "model": "fm"}
    assert state.fallback_index == 0


def test_apply_fallback_pick_notice_and_api_mode() -> None:
    state = loop_deltas.LoopRouteState(
        provider="primary", model="pm", api_mode="responses"
    )
    notice = loop_deltas.apply_fallback_pick(
        state,
        {"provider": "fb", "model": "fm"},
        None,
        api_mode_for_model=lambda p, m, url: "chat_completions",
    )
    assert state.provider == "fb"
    assert state.model == "fm"
    # the rung's own mode, not the primary's "responses"
    assert state.api_mode == "chat_completions"
    assert state.fallback_activated is True
    assert "primary/pm" in notice and "fb/fm" in notice
    assert loop_deltas.take_fallback_notice(state) == notice
    assert loop_deltas.take_fallback_notice(state) is None


def test_fallback_api_mode_explicit_and_failure() -> None:
    # an explicit entry mode wins outright
    assert (
        loop_deltas.recompute_fallback_api_mode(
            {"provider": "p", "model": "m", "api_mode": "responses"},
            "chat_completions",
            lambda p, m, url: "chat_completions",
        )
        == "responses"
    )

    def boom(p, m, url):
        raise RuntimeError("no detector")

    # detection failure keeps the primary's mode, never blocks
    assert (
        loop_deltas.recompute_fallback_api_mode(
            {"provider": "p", "model": "m"}, "responses", boom
        )
        == "responses"
    )


# -- H-2: approval machinery ---------------------------------------------------------


def test_gate_decision_order() -> None:
    gate = approval.ApprovalGate(rules={"read": approval.ALLOW, "wipe": approval.DENY})
    assert gate.check(approval.ApprovalRequest("read", session_key="s")).decision == "allow"
    assert gate.check(approval.ApprovalRequest("wipe", session_key="s")).decision == "deny"
    gate.preapprove("s", "run")
    decision = gate.check(approval.ApprovalRequest("run", session_key="s"))
    assert decision.decision == "allow"
    assert decision.decided_by == "preapproved"
    prompt = gate.check(approval.ApprovalRequest("edit", session_key="s"))
    assert prompt.decision == "prompt"
    pending = gate.pending("s")
    assert len(pending) == 1
    gate.resolve(pending[0], approval.ApprovalDecision(approval.ALLOW, decided_by="human"))
    assert pending[0].outcome.decision == "allow"
    assert gate.pending("s") == []
    # preapproval carries across a session rotation
    gate.transfer_preapproved("s", "s2")
    assert gate.check(approval.ApprovalRequest("run", session_key="s2")).decision == "allow"


def test_yolo_enable_is_owner_gated() -> None:
    gate = approval.ApprovalGate()
    assert gate.is_session_yolo_enabled("s") is False
    with pytest.raises(approval.YoloNotEnabledError) as caught:
        gate.enable_session_yolo("s")
    assert "approvals still gate" in str(caught.value)
    with pytest.raises(approval.YoloNotEnabledError):
        gate.toggle_session_yolo("s")
    with pytest.raises(approval.YoloNotEnabledError):
        gate.restore_session_yolo("s", True)
    # and the gate still prompts: nothing was bypassed by the attempts
    assert gate.check(approval.ApprovalRequest("run", session_key="s")).decision == "prompt"

    approved = approval.ApprovalGate(yolo_owner_approved=True)
    approved.enable_session_yolo("s")
    assert approved.is_session_yolo_enabled("s") is True
    decision = approved.check(approval.ApprovalRequest("run", session_key="s"))
    assert decision.decision == "allow"
    assert decision.decided_by == "yolo"


def test_yolo_toggle_persists_before_flip() -> None:
    state = approval.YoloState()
    writes: list[bool] = []
    result = state.toggle_session_yolo("s", persisted=True, persist=writes.append)
    # persisted ON + toggle = OFF, and the write happened
    assert result is False
    assert writes == [False]
    assert state.is_session_yolo_enabled("s") is False
    assert state.toggle_session_yolo("s") is True
    # transfer moves the bypass; with_session_yolo marks the config
    state.transfer_session_yolo("s", "s2")
    assert state.is_session_yolo_enabled("s") is False
    assert state.is_session_yolo_enabled("s2") is True
    assert state.with_session_yolo({}, "s2") == {"yolo_mode": True}
    assert state.with_session_yolo({}, "s") == {}
    # launch seeding applies once per boundary
    fresh = approval.YoloState()
    fresh.apply_launch_yolo("s")
    fresh.disable_session_yolo("s")
    fresh.apply_launch_yolo("s")
    assert fresh.is_session_yolo_enabled("s") is False


def test_notify_lease_fail_closed_and_release() -> None:
    gate = approval.ApprovalGate()
    seen: list = []
    lease = approval.NotifyLease("bg", callback=seen.append)
    decision = gate.check(approval.ApprovalRequest("run", session_key="bg"), lease=lease)
    assert decision.decision == "prompt"
    assert len(seen) == 1  # the prompt rode the dispatch-published callback
    lease.release(gate)
    pending = seen[0]
    assert pending.cancelled == "background task ended"
    assert gate.pending("bg") == []
    # a lease with no transport fails closed instead of parking a prompt
    orphan = approval.NotifyLease("orphan")
    assert orphan.deliverable() is False
    with pytest.raises(RuntimeError):
        orphan.notify("anything")


def test_require_approval_wrapper() -> None:
    gate = approval.ApprovalGate(rules={"read": approval.ALLOW})

    @approval.require_approval(gate, "read", session_key="s")
    def read_tool(path: str) -> str:
        return f"read {path}"

    assert read_tool("/x") == "read /x"

    @approval.require_approval(gate, "edit", session_key="s")
    def edit_tool() -> str:
        return "edited"

    with pytest.raises(PermissionError):
        edit_tool()


# -- H-5: code execution ---------------------------------------------------------------


def test_sanitize_and_clean_output() -> None:
    assert codeexec.sanitize_output_text("a\x1b[31mred\x1b[0m\x00b") == "aredb"
    cleaned, info = codeexec.clean_output("short")
    assert cleaned == "short"
    assert info == {"truncated": False}
    big = "x" * (codeexec.STDOUT_INLINE_CAP + 100)
    cleaned, info = codeexec.clean_output(big, spill=lambda text: "spill-ref-1")
    assert info == {"truncated": True, "spill_ref": "spill-ref-1"}
    assert "100 bytes truncated" in cleaned


def test_code_execution_session_lifecycle() -> None:
    session = codeexec.CodeExecutionSession(runner=lambda code, timeout: ("out", ""))
    result = session.execute("print('hi')")
    assert result["status"] == "completed"
    assert result["stdout"] == "out"
    assert session.state == "completed"

    def slow(code, timeout):
        raise TimeoutError

    timed = codeexec.CodeExecutionSession(runner=slow)
    result = timed.execute("sleep", timeout_seconds=5.0)
    assert result["status"] == "timeout"
    assert "timed out after 5s" in result["stdout"]

    def dead(code, timeout):
        raise RuntimeError("seam refused")

    failed = codeexec.CodeExecutionSession(runner=dead)
    result = failed.execute("anything")
    assert result["status"] == "error"
    assert result["error"] == "seam refused"


def test_rpc_bridge() -> None:
    bridge = codeexec.RpcBridge(
        transport=lambda request: {"result": f"{request['tool']}:{request['id']}"}
    )
    assert bridge.call("read", {"path": "/x"}) == "read:1"
    assert bridge.call("read", {"path": "/y"}) == "read:2"
    assert bridge.calls_made == 2
    refusing = codeexec.RpcBridge(transport=lambda request: {"error": "not approved"})
    with pytest.raises(RuntimeError, match="not approved"):
        refusing.call("wipe", {})


# -- H-6: memory contracts --------------------------------------------------------------


class _Provider(mem.MemoryProvider):
    def __init__(self, name: str, block: str = "", fail: bool = False) -> None:
        self._name = name
        self._block = block
        self._fail = fail
        self.synced: list[tuple[str, str]] = []

    @property
    def name(self) -> str:
        return self._name

    def system_prompt_block(self) -> str:
        if self._fail:
            raise RuntimeError("provider down")
        return self._block

    def prefetch(self, query: str, *, session_id: str = "") -> str:
        return f"recall:{query}" if self._block else ""

    def sync_turn(self, user_content: str, assistant_content: str, *, session_id: str = "") -> None:
        self.synced.append((user_content, assistant_content))


def test_memory_manager_owner_and_fanout() -> None:
    owner = _Provider("owner", block="owner block")
    second = _Provider("second", block="second block")
    manager = mem.MemoryManager()
    manager.add_provider(owner)
    manager.add_provider(second)
    assert manager.build_system_prompt() == "owner block\n\nsecond block"
    assert manager.prefetch_all("q") == "recall:q\n\nrecall:q"
    # write-side hooks reach the owner alone
    manager.sync_all("u", "a")
    assert owner.synced == [("u", "a")]
    assert second.synced == []
    assert manager.owner is owner


def test_memory_manager_drops_failing_provider() -> None:
    manager = mem.MemoryManager()
    manager.add_provider(_Provider("bad", fail=True))
    manager.add_provider(_Provider("good", block="ok"))
    assert manager.build_system_prompt() == "ok"
    assert manager.dropped == ["bad"]
    assert [p.name for p in manager.providers()] == ["good"]


def test_session_memory_and_scope_versions() -> None:
    store = mem.SessionMemory(capacity=3)
    for n in range(5):
        store.append(mem.MemoryMessage("user", f"m{n}"))
    assert [m.content for m in store.recent()] == ["m2", "m3", "m4"]
    versions = mem.CommittedScopeVersions()
    versions.note("scope-a", "v1")
    versions.note("scope-b", "v2")
    versions.mark_examined({"scope-a": "v1"})
    assert versions.pending() == {"scope-b": "v2"}


# -- H-7: compression family ----------------------------------------------------------------


def test_micro_compact_prunes() -> None:
    call = {
        "role": "assistant",
        "content": [
            {"type": "toolCall", "id": "c1", "name": "read", "arguments": {"path": "/f"}},
            {"type": "toolCall", "id": "c2", "name": "read", "arguments": {"path": "/f"}},
        ],
    }
    messages = [
        call,
        {"role": "toolResult", "toolCallId": "c1", "content": [{"type": "text", "text": "old"}]},
        {"role": "toolResult", "toolCallId": "c2", "content": [{"type": "text", "text": "new"}]},
    ]
    pruned, superseded, useless = micro_compact(messages)
    assert superseded == 1
    assert useless == 0
    assert pruned[1]["content"][0]["text"].startswith("[Superseded")


def test_compress_family_plans_and_emits() -> None:
    events: list = []
    messages = [
        {"role": "user", "content": "hello"},
        {"role": "assistant", "content": "world"},
    ]
    outcome = compress_family(messages, budget_tokens=10_000, emit=events.append)
    assert outcome.plan.should_compact is False
    assert [e.kind for e in events] == [
        "context_compaction_started",
        "context_compaction_completed",
    ]
    assert events[1].result == "within_budget"


# -- O-9: wire protocol patterns ---------------------------------------------------------------


def test_wire_framing_round_trip_and_partials() -> None:
    frame = wire.encode_frame(wire.make_envelope("ping", {"n": 1}))
    decoder = wire.FrameDecoder()
    assert decoder.feed(frame[:3]) == []
    assert decoder.feed(frame[3:]) == [
        {"version": 1, "kind": "ping", "payload": {"n": 1}}
    ]
    two = wire.encode_frame(wire.make_envelope("a", 1)) + wire.encode_frame(
        wire.make_envelope("b", 2)
    )
    assert [e["kind"] for e in wire.FrameDecoder().feed(two)] == ["a", "b"]


def test_wire_refusals() -> None:
    decoder = wire.FrameDecoder()
    with pytest.raises(ValueError, match="unsupported wire version"):
        decoder.feed(wire.encode_frame({"version": 99, "kind": "x", "payload": None}))
    assert decoder.error is not None
    with pytest.raises(ValueError):
        wire.encode_frame({"version": 1, "kind": "x", "payload": "y" * (wire.MAX_FRAME_BYTES + 1)})


# -- E-7: observability stats ----------------------------------------------------------------------


def test_stats_item_round_trip() -> None:
    events = [
        stats.LlmCallStarted(turn=1, attempt=1, model="m", message_count=3),
        stats.LlmCallRetry(turn=1, attempt=1, max_retries=3, delay_ms=2000, error="429"),
        stats.LlmCallCompleted(turn=1, attempt=2, usage={"input": 10}, stop_reason="stop"),
        stats.ToolFinished("c1", "read", result_tokens=5, duration_ms=12),
        stats.ContextCompactionStarted("budget", message_count=9, estimated_tokens=100),
        stats.ContextCompactionCompleted("budget", result="planned"),
        stats.RunFinished(usage={"totalTokens": 42}, turn_count=2, duration_ms=99),
    ]
    for event in events:
        item = stats.to_item(event)
        assert item["kind"] == event.kind
        assert stats.try_from_item(item) == event
    assert stats.try_from_item({"kind": "nope", "data": {}}) is None
    assert stats.try_from_item({"kind": "llm_call_retry", "data": {"turn": 1}}) is None
    assert stats.try_from_item("not a dict") is None


def test_stats_log_summary() -> None:
    log = stats.StatsLog()
    log.record(stats.LlmCallCompleted(1, 1, usage={"input": 10, "output": 5}))
    log.record(stats.LlmCallCompleted(2, 1, usage={"input": 3}, error="boom"))
    log.record(stats.LlmCallRetry(1, 1, 3, 100, "429"))
    log.record(stats.ToolFinished("c1", "read", is_error=True))
    log.record(stats.ToolFinished("c2", "grep"))
    summary = log.summary()
    assert summary["llm_calls"] == 2
    assert summary["llm_retries"] == 1
    assert summary["llm_errors"] == 1
    assert summary["tool_calls"] == 2
    assert summary["tool_errors"] == 1
    assert summary["usage"] == {"input": 13, "output": 5}
    assert (
        log.record_item(
            {"kind": "run_finished", "data": {"turn_count": 2, "usage": {"totalTokens": 42}}}
        )
        is True
    )
    # a run_finished event's usage is authoritative over the per-call sum
    assert log.summary()["usage"] == {"totalTokens": 42}
