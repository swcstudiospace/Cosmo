"""Contract v1 conformance tests for the Omega Prime Interface service
(new scope C-01, C-03..C-09; C-02/C-10 are later waves)."""

import time

import pytest

from omega_prime.interface import InterfaceService, RefusalError
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger


class Clock:
    def __init__(self):
        self.t = 1_700_000_000.0

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


@pytest.fixture()
def svc(tmp_path):
    clock = Clock()
    s = InterfaceService(SqliteLedger(str(tmp_path / "ledger.db")),
                         InMemoryBus(), tmp_path / "run", clock=clock)
    s._clock = clock
    return s


def dispatch(svc, prompt="do the thing", **kw):
    args = {"prompt": prompt, "idempotency_key": kw.pop("idem", "k-1"), **kw}
    return svc.dispatch("operator", args)


def test_lifecycle_exactly_once(svc):
    d = dispatch(svc)
    assert d["status"] == "QUEUED"
    svc.claim("claude-seat", d["dispatch_id"], "seat-1")
    with pytest.raises(RefusalError) as e:  # first-claim-wins
        svc.claim("claude-seat", d["dispatch_id"], "seat-2")
    assert e.value.code == "GATE_REFUSAL"
    svc.start("claude-seat", d["dispatch_id"], "seat-1")
    done = svc.complete("claude-seat", d["dispatch_id"], "seat-1", "ok")
    assert done["status"] == "COMPLETED" and done["stats"]["events"] >= 3
    with pytest.raises(RefusalError):  # terminal is final
        svc.complete("claude-seat", d["dispatch_id"], "seat-1", "again")


def test_idempotency_duplicate_suppressed(svc):
    a = dispatch(svc)
    b = svc.dispatch("operator", {"prompt": "other", "idempotency_key": "k-1"})
    assert b["dispatch_id"] == a["dispatch_id"] and b["duplicate_suppressed"]


def test_bounds_and_kill_switch(svc, tmp_path):
    for i in range(3):
        dispatch(svc, idem=f"k-{i}")
    with pytest.raises(RefusalError):
        dispatch(svc, idem="k-4")
    (tmp_path / "run" / "INTERFACE.PAUSED").write_text("paused")
    svc2 = InterfaceService(SqliteLedger(str(tmp_path / "l2.db")), InMemoryBus(),
                            tmp_path / "run", clock=svc._clock)
    with pytest.raises(RefusalError) as e:
        svc2.dispatch("operator", {"prompt": "x", "idempotency_key": "z"})
    assert "kill switch" in e.value.reason


def test_escalation_tier_requires_reason(svc):
    with pytest.raises(RefusalError):
        svc.dispatch("operator", {"prompt": "x", "idempotency_key": "w",
                                  "tier": "wonder"})


def test_lease_expiry_returns_to_queue(svc):
    d = dispatch(svc)
    svc.claim("claude-seat", d["dispatch_id"], "seat-1")
    svc._clock.advance(121)
    assert svc.sweep_leases() == [d["dispatch_id"]]
    again = svc.claim_next("claude-seat", "seat-2")
    assert again["dispatch_id"] == d["dispatch_id"]


def test_hitl_dedupe_answer_and_expiry(svc):
    d = dispatch(svc)
    svc.claim("claude-seat", d["dispatch_id"], "seat-1")
    svc.start("claude-seat", d["dispatch_id"], "seat-1")
    h1 = svc.raise_hitl("claude-seat", d["dispatch_id"], "which one?")
    h2 = svc.raise_hitl("claude-seat", d["dispatch_id"], "which one?")
    assert h1["hitl_id"] == h2["hitl_id"]
    assert svc.ledger.get_dispatch(d["dispatch_id"])["status"] == "WAITING_HITL"
    svc.answer_hitl("operator", d["dispatch_id"], h1["hitl_id"], "that one")
    assert svc.ledger.get_dispatch(d["dispatch_id"])["status"] == "RUNNING"
    h3 = svc.raise_hitl("claude-seat", d["dispatch_id"], "another?")
    svc._clock.advance(90001)
    out = svc.sweep_hitl()
    assert h3["hitl_id"] in out["expired"]
    with pytest.raises(RefusalError) as e:
        svc.answer_hitl("operator", d["dispatch_id"], h3["hitl_id"], "late")
    assert e.value.code == "HITL_EXPIRED"


def test_steering_pulled_in_order(svc):
    d = dispatch(svc)
    svc.steer("operator", d["dispatch_id"], "first")
    svc.steer("operator", d["dispatch_id"], "second")
    steers = svc.pull_steers(d["dispatch_id"])
    assert [s["text"] for s in steers] == ["first", "second"]


def test_tool_gate_and_receipts(svc):
    d = dispatch(svc)
    ok = svc.invoke_tool("claude-seat", d["dispatch_id"], "lead_brief",
                         executor=lambda t, a: {"brief": 1})
    assert ok["receipt"]["outcome"] == "ok" and ok["result"] == {"brief": 1}
    for tool, frag in [("qua_greptile_review", "standing policy"),
                       ("some_write_tool", "write")]:
        r = svc.invoke_tool("claude-seat", d["dispatch_id"], tool,
                            executor=lambda t, a: None)
        assert r["receipt"]["outcome"] == "refused"
        assert r["receipt"]["error_code"] == "GATE_REFUSAL"
    assert svc.ledger.refusals(), "refusals must be recorded"
    # Wave 4: the invocable skill set is the repo skill set (§7.2);
    # "python" is a real repo skill, loaded by the default wiring.
    sk = svc.invoke_skill("claude-seat", d["dispatch_id"], "python")
    assert sk["receipt"]["skill"] == "python"
    assert sk["result"]["content"].startswith("---")
    for key in ("correlation_id", "caller", "dispatch_id", "outcome",
                "duration_ms", "error_code", "detail"):
        assert key in ok["receipt"]


def test_allowlist_enforced(svc):
    d = dispatch(svc, tool_allowlist=["lead_brief"])
    r = svc.invoke_tool("claude-seat", d["dispatch_id"], "cron_jobs_list",
                        executor=lambda t, a: None)
    assert r["receipt"]["outcome"] == "refused"


def test_seat_generation_deterministic(svc, tmp_path):
    assembled = tmp_path / "OMEGA_PRIME.xml"
    assembled.write_text("<assembled/>")
    svc.assembled_prompt_path = assembled
    d = dispatch(svc, prompt="verbatim prompt")
    a, b = svc.generate_seat(d["dispatch_id"]), svc.generate_seat(d["dispatch_id"])
    assert a == b and a["prompt"] == "verbatim prompt"
    assert a["assembled"] == "<assembled/>"


def test_capability_fingerprint_and_ttl(svc):
    svc.discovery = lambda: [{"name": "lead_brief",
                              "inputSchema": {"type": "object"}}]
    cap = svc.capability(force=True)
    assert cap["tools"][0]["schema_hash"] and cap["schemas_complete"]
    assert svc.verify_fingerprint(cap["fingerprint"])
    with pytest.raises(RefusalError):
        svc.verify_fingerprint("0" * 64)
    svc._clock.advance(901)
    with pytest.raises(RefusalError) as e:
        svc.verify_fingerprint(cap["fingerprint"])
    assert e.value.code == "CAPABILITY_MISMATCH"


def test_plane_unreachable_fails_closed(tmp_path):
    clock = Clock()
    s = InterfaceService(SqliteLedger(str(tmp_path / "l.db")), InMemoryBus(),
                         tmp_path / "run", plane_probe=lambda: (False, False),
                         require_plane=True, clock=clock)
    with pytest.raises(RefusalError) as e:
        s.dispatch("operator", {"prompt": "x", "idempotency_key": "p"})
    assert e.value.code == "UPSTREAM_ERROR"
    assert s.health()["status"] == "DEGRADED"


def test_prompt_xml_verbatim_and_events_on_bus(svc):
    d = dispatch(svc, prompt="a <b> & c")
    events = svc.ledger.events(d["dispatch_id"])
    intent = next(e for e in events if e["class"] == "dispatch.intent")
    assert intent["prompt"] == "a <b> & c"
    assert "a &lt;b&gt; &amp; c" in intent["prompt_xml"]
    subjects = [s for s, _ in svc.bus.messages]
    assert f"op.event.{d['dispatch_id']}" in subjects
    assert "op.dispatch.state" in subjects


def test_unknown_principal_refused(svc):
    with pytest.raises(RefusalError):
        svc.dispatch("mallory", {"prompt": "x", "idempotency_key": "u"})
