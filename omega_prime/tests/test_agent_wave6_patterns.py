"""Wave 6 pattern rows: O-8, O-10, H-8, H-9, PA-7, PA-8, PA-10,
PA-11, PA-12, PA-13, E-5, E-6, E-8, E-9, E-10.

Pattern fidelity per the port matrix: the designs land as small
deterministic helpers whose contracts are the port. Each test pins
the contract the source design is defined by (promotion gates,
single-writer authority, PKCE discipline, catalogue validation,
heartbeat-as-report, ranking gate, ticket authority, evidence-gated
suggestions, fail-closed privacy, descriptor-first media, index
search, subdivided fork budgets, closed hook set, ack/retry ledger).
"""

from __future__ import annotations

import pytest

from omega_prime.agent.daemon_patterns import PeerTicket, SessionTree, rpc_envelope
from omega_prime.agent.evot_patterns import (
    ForkBudget,
    MediaDescriptor,
    SessionDescriptor,
    SessionIndex,
    Suggestion,
    handling_for,
    media_refusal,
    rank_suggestions,
)
from omega_prime.agent.extension_seams import (
    ExtensionManifest,
    grant_capabilities,
    hook_point,
)
from omega_prime.agent.gateway_patterns import (
    DeliveryEnvelope,
    DeliveryLedger,
    routable_kinds,
)
from omega_prime.agent.memory_patterns import (
    MemoryTier,
    SnapshotManifest,
    WriterAuthority,
    promotion_decision,
)
from omega_prime.agent.orchestration_patterns import (
    AgentSpec,
    ScheduleDescriptor,
    TraceEnvelope,
    rank_plan,
)
from omega_prime.agent.provider_oauth import (
    ModelCatalogue,
    ModelDescriptor,
    OAuthFlow,
    TokenRecord,
    pkce_pair,
)

# -- O-8 / H-8 -------------------------------------------------------------------


def test_promotion_needs_recalls_and_age() -> None:
    assert promotion_decision(MemoryTier.WORKING, recalls=9, age_s=10) == MemoryTier.WORKING
    assert promotion_decision(MemoryTier.WORKING, recalls=1, age_s=99999) == MemoryTier.WORKING
    assert (
        promotion_decision(MemoryTier.WORKING, recalls=3, age_s=3600)
        == MemoryTier.EPISODIC
    )
    assert (
        promotion_decision(MemoryTier.SEMANTIC, recalls=99, age_s=99999)
        == MemoryTier.SEMANTIC
    )


def test_snapshot_manifest_verifies_content() -> None:
    manifest = SnapshotManifest.build({"a": {"x": 1}, "b": [1, 2]})
    assert manifest.verify({"a": {"x": 1}, "b": [1, 2]}) == []
    assert manifest.verify({"a": {"x": 2}, "b": [1, 2]}) == ["a"]
    assert manifest.verify({"a": {"x": 1}}) == ["b"]


def test_writer_authority_is_single() -> None:
    authority = WriterAuthority()
    assert authority.claim("writer-1")
    assert not authority.claim("writer-2")
    assert authority.claim("writer-1")  # the holder re-claims fine
    assert not authority.release("writer-2")
    assert authority.release("writer-1")
    assert authority.claim("writer-2")


# -- PA-7 / PA-8 -------------------------------------------------------------------


def test_pkce_pair_shape() -> None:
    verifier, challenge = pkce_pair()
    assert verifier and challenge and "=" not in challenge
    verifier2, _ = pkce_pair()
    assert verifier2 != verifier


def test_oauth_flow_requires_pkce_for_authorization_code() -> None:
    with pytest.raises(ValueError):
        OAuthFlow(provider="x", flow="authorization_code", pkce=False)
    assert OAuthFlow(provider="x", flow="device", pkce=False).flow == "device"


def test_token_record_refresh_window() -> None:
    record = TokenRecord(
        provider="p", access_token_ref="vault:a", refresh_token_ref="vault:r",
        expires_at=1000.0,
    )
    assert not record.refresh_due(900.0)
    assert record.refresh_due(950.0)
    no_refresh = TokenRecord(provider="p", access_token_ref="vault:a", expires_at=1.0)
    assert not no_refresh.refresh_due(99999.0)


def test_model_catalogue_validation() -> None:
    catalogue = ModelCatalogue(
        [
            ModelDescriptor(id="m1", provider="p", context_window=1000),
            ModelDescriptor(id="m2", provider="p", context_window=2000, supports_tools=False),
        ]
    )
    assert len(catalogue) == 2
    assert [d.id for d in catalogue.tool_capable()] == ["m1"]
    with pytest.raises(ValueError):
        ModelCatalogue(
            [
                ModelDescriptor(id="m1", provider="p", context_window=1),
                ModelDescriptor(id="m1", provider="p", context_window=1),
            ]
        )
    with pytest.raises(ValueError):
        ModelCatalogue([ModelDescriptor(id="m0", provider="p", context_window=0)])


# -- PA-10 / PA-11 / PA-13 ---------------------------------------------------------


def test_heartbeat_missed_is_a_verdict_not_a_restart() -> None:
    schedule = ScheduleDescriptor(name="beat", interval_s=60, heartbeat_window_s=120)
    assert not schedule.heartbeat_missed(last_beat_at=100.0, now=200.0)
    assert schedule.heartbeat_missed(last_beat_at=100.0, now=300.0)


def test_ranking_gate() -> None:
    ranked = rank_plan(["a", "b"], score=0.9, ranked_by="critic")
    assert ranked.steps == ("a", "b")
    with pytest.raises(ValueError):
        rank_plan([], score=0.0, ranked_by="critic")


def test_trace_envelope_and_agent_spec() -> None:
    envelope = TraceEnvelope(run_id="r1", kind="tool", payload={"n": 1})
    assert envelope.to_item()["run_id"] == "r1"
    with pytest.raises(ValueError):
        AgentSpec(name="a", model="m", max_iterations=0)


# -- PA-12 --------------------------------------------------------------------------


def test_session_tree_paths() -> None:
    tree = SessionTree()
    tree.add("root")
    tree.add("child", parent_id="root")
    tree.add("grandchild", parent_id="child")
    assert tree.path_to("grandchild") == ["root", "child", "grandchild"]
    with pytest.raises(KeyError):
        tree.path_to("nope")
    with pytest.raises(KeyError):
        tree.add("orphan", parent_id="nope")


def test_peer_ticket_scopes_and_expiry() -> None:
    ticket = PeerTicket(
        peer="p1", session_id="s1", scopes=frozenset({"read"}), expires_at=100.0
    )
    assert ticket.allows("read", now=50.0)
    assert not ticket.allows("write", now=50.0)
    assert not ticket.allows("read", now=150.0)
    envelope = rpc_envelope("ping", {}, ticket=ticket)
    assert envelope["peer"] == "p1" and envelope["scopes"] == ["read"]


# -- Evot remainder -------------------------------------------------------------------


def test_suggestions_need_evidence() -> None:
    ranked = rank_suggestions(
        [
            Suggestion("bare"),
            Suggestion("backed", evidence=("log line 1",)),
            Suggestion("backed twice", evidence=("a", "b")),
        ]
    )
    assert [s.text for s in ranked] == ["backed twice", "backed"]


def test_privacy_fails_closed() -> None:
    assert handling_for("public") == "may_leave_the_process"
    assert handling_for("internal") == "process_only"
    assert handling_for("secret") == "never_echo_never_log"
    assert handling_for(None) == "never_echo_never_log"
    assert handling_for("unknown-class") == "never_echo_never_log"


def test_media_refused_at_the_descriptor() -> None:
    ok = MediaDescriptor(kind="image", size_bytes=10, content_hash="abc")
    assert media_refusal(ok) is None
    assert media_refusal(MediaDescriptor("image", 10, "")) is not None
    assert media_refusal(MediaDescriptor("image", 99_000_000, "abc")) is not None
    assert media_refusal(MediaDescriptor("executable", 10, "abc")) is not None


def test_session_index_searches_descriptors() -> None:
    index = SessionIndex(
        [
            SessionDescriptor("s1", "Fix the bridge", frozenset({"infra"}), 10.0),
            SessionDescriptor("s2", "Write docs", frozenset({"docs"}), 20.0),
            SessionDescriptor("s3", "Bridge tests", frozenset({"infra"}), 30.0),
        ]
    )
    assert [d.session_id for d in index.search(tag="infra")] == ["s3", "s1"]
    assert [d.session_id for d in index.search(text="bridge")] == ["s3", "s1"]


def test_fork_budget_subdivides_without_overissue() -> None:
    child = ForkBudget(iterations=90, tool_calls=10).subdivide(4)
    assert child.iterations == 22 and child.tool_calls == 2
    with pytest.raises(ValueError):
        ForkBudget(1, 1).subdivide(0)


# -- O-10 / H-9 ------------------------------------------------------------------------


def test_extension_seams_closed_set_and_grants() -> None:
    assert hook_point("before_model") is not None
    assert hook_point("monkey_patch_anything") is None
    manifest = ExtensionManifest(
        name="ext", hooks=("before_model", "nope"), capabilities=frozenset({"a", "b"})
    )
    assert manifest.unknown_hooks() == ["nope"]
    assert grant_capabilities(manifest, frozenset({"b", "c"})) == frozenset({"b"})


def test_delivery_ledger_ack_retry_dead() -> None:
    ledger = DeliveryLedger()
    envelope = DeliveryEnvelope("dest", "text", "hi", "key-1")
    assert ledger.state("key-1") == "in_flight"
    assert ledger.ack(envelope)
    assert not ledger.ack(envelope)  # duplicate send settles nothing twice
    assert ledger.state("key-1") == "acked"
    other = DeliveryEnvelope("dest", "text", "hi", "key-2")
    ledger.dead_letter(other, "no route")
    assert ledger.state("key-2") == "dead"
    assert routable_kinds([frozenset({"text"}), frozenset({"image"})]) == frozenset(
        {"text", "image"}
    )
