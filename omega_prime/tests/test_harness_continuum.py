"""Harness component tests (Wave 3, legs 1-3).

Unit: vocabulary closure, mapping tables, guard refusals, hold-origin
+ resume-to-origin, blocked-never-terminal, gate-reject + repropose,
kernel binding selection with fakes. Integration: a full node
lifecycle over an in-memory bus + sqlite ledger, with a receipt at
every step and the refusals ledger checked.
"""

import pytest

from omega_prime.harness import (
    EVENTS,
    SEAM_VERSION,
    STATES,
    HarnessService,
    NotBoundError,
    SeamRefusal,
    select_binding,
)
from omega_prime.harness import receipts as receipt_mod
from omega_prime.harness.seam import (
    DISPATCH_HITL_WAIT,
    DISPATCH_TO_CONTINUUM,
    GPSL_TO_CONTINUUM,
    TURN_LOOP_TO_CONTINUUM,
    KernelLedgerBinding,
    LocalBinding,
)
from omega_prime.harness.turnloop import (
    SeamTurnLoopHook,
    on_pause_gate_engaged,
    on_pause_gate_resumed,
    on_turn_failed,
)
from omega_prime.interface import InterfaceService, RefusalError
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger


class Clock:
    def __init__(self):
        self.t = 1_700_000_000.0

    def __call__(self):
        return self.t


@pytest.fixture()
def harness(tmp_path):
    clock = Clock()
    ledger = SqliteLedger(str(tmp_path / "ledger.db"))
    bus = InMemoryBus()
    svc = InterfaceService(ledger, bus, tmp_path / "run", clock=clock)
    return HarnessService(svc, clock=clock), svc, ledger, bus


def propose(h, graph="g1", **kw):
    return h.continuum_propose("operator", graph_id=graph, **kw)


# -- vocabulary / mappings ----------------------------------------------

def test_vocabulary_closure():
    assert {"proposed", "active", "gated", "held", "landed"} == STATES
    assert len(STATES) == 5  # no sixth state (SPEC §2)
    assert not ({"failed", "blocked", "done"} & STATES)
    assert {"ACTIVATE", "GATE", "GATE_APPROVE", "GATE_REJECT",
                      "HOLD", "BLOCK", "RESUME", "REPROPOSE", "LAND"} == EVENTS


def test_mapping_tables():
    assert GPSL_TO_CONTINUUM == {
        "planned": "proposed", "dispatched": "active",
        "executing": "active", "verifying": "active", "gated": "gated",
        "shipped": "landed", "blocked": "held"}
    assert DISPATCH_TO_CONTINUUM["WAITING_HITL"] == "gated"
    assert DISPATCH_HITL_WAIT == "hitl_wait"
    assert DISPATCH_TO_CONTINUUM["QUEUED"] == "proposed"
    assert DISPATCH_TO_CONTINUUM["COMPLETED"] == "landed"
    assert DISPATCH_TO_CONTINUUM["FAILED"] == "held"
    assert TURN_LOOP_TO_CONTINUUM == {
        "idle": "proposed", "running": "active", "paused": "held",
        "finished": "landed", "failed": "held"}


# -- guard refusals --------------------------------------------------------

def test_land_empty_and_fabricated_refs_refused(harness):
    h, _svc, ledger, _bus = harness
    n = propose(h)
    h.continuum_activate("operator", n["node_id"])
    with pytest.raises(RefusalError):
        h.continuum_land("operator", n["node_id"], "")
    with pytest.raises(RefusalError):
        h.continuum_land("operator", n["node_id"],
                         "ledger://receipts/rcpt-fabricated")
    assert h.continuum_node("operator", n["node_id"])["state"] == "active"
    reasons = " ".join(r["reason"] for r in ledger.refusals())
    assert "does not resolve" in reasons
    assert ledger.refusals(), "fabricated ref refusal must be recorded (§10.3)"


def test_land_receipt_failing_validation_refused(harness, tmp_path):
    h, _svc, ledger, _bus = harness
    bad = receipt_mod.write_evidence_receipt(
        ledger, correlation_id="c-bad", caller="operator",
        dispatch_id=None, detail="bad evidence",
        commands=[{"cmd": "false", "exit_code": 1}],
        claims=[{"claim": "x", "evidence_command_index": 0}],
        unverified=[])
    n = propose(h)
    h.continuum_activate("operator", n["node_id"])
    with pytest.raises(RefusalError):
        h.continuum_land("operator", n["node_id"],
                         receipt_mod.evidence_ref(bad))
    assert h.continuum_node("operator", n["node_id"])["state"] == "active"


def test_post_land_events_refused(harness):
    h, _svc, ledger, _bus = harness
    ev = receipt_mod.write_evidence_receipt(
        ledger, correlation_id="c1", caller="operator", dispatch_id=None,
        detail="gate run passed")
    n = propose(h)
    h.continuum_activate("operator", n["node_id"])
    h.continuum_land("operator", n["node_id"], receipt_mod.evidence_ref(ev))
    assert h.continuum_node("operator", n["node_id"])["state"] == "landed"
    for call in (lambda: h.continuum_activate("operator", n["node_id"]),
                 lambda: h.continuum_hold("operator", n["node_id"], "x"),
                 lambda: h.continuum_repropose("operator", n["node_id"])):
        with pytest.raises(RefusalError):
            call()


# -- hold origin / resume / blocked / gate-reject ---------------------------

def test_hold_origin_and_resume_to_origin(harness):
    h, *_ = harness
    n = propose(h)
    nid = n["node_id"]
    h.continuum_activate("operator", nid)
    h.continuum_hold("operator", nid, "waiting on dependency")
    v = h.continuum_node("operator", nid)
    assert v["state"] == "held" and v["hold_origin"] == "active"
    assert v["hold_reason"] == "waiting on dependency"
    h.continuum_resume("operator", nid)
    assert h.continuum_node("operator", nid)["state"] == "active"
    # Hold out of a gate returns to the gate, question intact (§4.2).
    h.continuum_gate("operator", nid, "ship it?")
    h.continuum_hold("operator", nid, "owner away")
    v = h.continuum_node("operator", nid)
    assert v["hold_origin"] == "gated" and v["gate_question"] == "ship it?"
    h.continuum_resume("operator", nid)
    v = h.continuum_node("operator", nid)
    assert v["state"] == "gated" and v["gate_question"] == "ship it?"


def test_blocked_never_terminal(harness):
    h, *_ = harness
    n = propose(h)
    nid = n["node_id"]
    h.continuum_activate("operator", nid)
    h.continuum_block("operator", nid, "no dispatcher")
    v = h.continuum_node("operator", nid)
    assert v["state"] == "held" and v["hold_kind"] == "blocked"
    h.continuum_resume("operator", nid)  # a blocked node can always resume
    assert h.continuum_node("operator", nid)["state"] == "active"
    h.continuum_block("operator", nid, "blocked again")
    h.continuum_repropose("operator", nid)  # ... or be reproposed
    assert h.continuum_node("operator", nid)["state"] == "proposed"


def test_gate_reject_and_repropose_path(harness):
    h, *_ = harness
    n = propose(h)
    nid = n["node_id"]
    h.continuum_activate("operator", nid)
    h.continuum_gate("operator", nid, "proceed?")
    out = h.continuum_gate_answer("operator", nid, approved=False,
                                  answer="not yet", reason="scope unclear")
    assert out["state"] == "held" and out["hold_origin"] == "gated"
    assert out["gate_question"] == "proceed?"  # question preserved
    h.continuum_repropose("operator", nid, note="rescope")
    assert h.continuum_node("operator", nid)["state"] == "proposed"
    h.continuum_activate("operator", nid)  # the cycle can run again
    assert h.continuum_node("operator", nid)["state"] == "active"


def test_principal_gate(harness):
    h, *_ = harness
    n = propose(h)
    with pytest.raises(RefusalError):  # consumer may read, never steer
        h.continuum_activate("consumer", n["node_id"])
    assert h.continuum_node("consumer", n["node_id"])["state"] == "proposed"
    assert h.continuum_graphs("consumer")


def test_seam_version_in_every_receipt(harness):
    h, _svc, ledger, _bus = harness
    n = propose(h)
    h.continuum_activate("operator", n["node_id"])
    rows = ledger.receipts()
    assert rows and all(r["seam_version"] == SEAM_VERSION for r in rows)


# -- GPSL phase binding -------------------------------------------------------

def test_gpsl_phase_node_mirrors(harness):
    h, *_ = harness
    n = propose(h, kind="phase")
    nid = n["node_id"]
    gpsl = h.binding.gpsl[nid]
    assert str(gpsl.state) == "planned"
    h.continuum_activate("operator", nid)
    assert str(gpsl.state) == "executing"
    ev = receipt_mod.write_evidence_receipt(
        h.interface.ledger, correlation_id="c-gpsl", caller="operator",
        dispatch_id=None, detail="gpsl evidence")
    h.continuum_land("operator", nid, receipt_mod.evidence_ref(ev))
    assert str(gpsl.state) == "shipped"
    assert h.continuum_node("operator", nid)["state"] == "landed"


# -- turn-loop stubs ------------------------------------------------------------

def test_turnloop_pause_resume_stubs(harness):
    h, *_ = harness
    n = propose(h)
    nid = n["node_id"]
    h.continuum_activate("operator", nid)
    on_pause_gate_engaged(h, nid, reason="operator pause")
    assert h.continuum_node("operator", nid)["state"] == "held"
    on_pause_gate_resumed(h, nid)
    assert h.continuum_node("operator", nid)["state"] == "active"
    on_turn_failed(h, nid, reason="boom")
    v = h.continuum_node("operator", nid)
    assert v["state"] == "held" and v["hold_reason"] == "boom"


def test_turnloop_hook_attachs_to_real_pause_gate(harness):
    from omega_prime.agent.harness import PauseGate
    h, *_ = harness
    n = propose(h)
    nid = n["node_id"]
    h.continuum_activate("operator", nid)
    hook = SeamTurnLoopHook(h, nid).attach(PauseGate())
    gate = PauseGate()
    hook2 = SeamTurnLoopHook(h, nid).attach(gate)
    gate.pause()
    assert h.continuum_node("operator", nid)["state"] == "held"
    gate.resume()
    assert h.continuum_node("operator", nid)["state"] == "active"
    hook.detach()
    hook2.detach()


# -- kernel-ledger binding --------------------------------------------------------

class FakeKernelClient:
    """In-memory kernel ledger + flow, per SPEC §6-§8 table names."""

    def __init__(self):
        self.continuum_graphs = []
        self.continuum_transitions = []
        self.continuum_snapshots = {}
        self.continuum_receipts = {}
        self.flow = []  # (subject, payload)

    def tables_available(self):
        return True

    def insert_graph(self, row):
        self.continuum_graphs.append(row)

    def insert_transition(self, row):
        self.continuum_transitions.append(row)

    def upsert_snapshot(self, row):
        self.continuum_snapshots[row["node_id"]] = row

    def get_receipt(self, receipt_id):
        return self.continuum_receipts.get(receipt_id)

    def publish(self, subject, payload):
        self.flow.append((subject, payload))


def test_kernel_binding_not_bound_without_client(monkeypatch):
    # W5 wiring supersedes the W3 premise of this test's first half:
    # select_binding now constructs the in-repo KernelClient when the
    # kernel binding is selected, so "no client configured" no longer
    # exists as a state. The fail-closed invariant stands: an
    # unreachable plane refuses with NotBoundError, never a silent
    # local fallback — exercised here with an unavailable client.
    import omega_prime.harness.kernel_client as kernel_client_mod

    class UnavailableClient:
        def tables_available(self):
            return False

    monkeypatch.setattr(kernel_client_mod, "KernelClient", UnavailableClient)
    with pytest.raises(NotBoundError):
        select_binding({"binding": "kernel-ledger"})
    with pytest.raises(NotBoundError):
        KernelLedgerBinding(client=None)


def test_kernel_binding_with_fakes():
    client = FakeKernelClient()
    binding = select_binding({"binding": "kernel-ledger"},
                             kernel_client=client, clock=Clock())
    assert binding.name == "kernel-ledger"
    rec = binding.create_node(graph_id="kg", node_id="kn1", kind="phase")
    binding.transition("kn1", "ACTIVATE")
    client.continuum_receipts["r1"] = {"receipt_id": "r1", "outcome": "ok"}
    binding.transition("kn1", "LAND", {"evidence_ref": "ledger://receipts/r1"})
    assert rec.machine.state == "landed"
    assert [t["event"] for t in client.continuum_transitions] == [
        "ACTIVATE", "LAND"]
    assert [s for s, _ in client.flow] == [
        "continuum.machine.kn1", "continuum.machine.kn1"]
    assert client.continuum_snapshots["kn1"]["state"] == "landed"
    with pytest.raises(SeamRefusal):  # fabricated ref refused, not mirrored
        binding.transition("kn1", "ACTIVATE")


def test_local_binding_is_default():
    binding = select_binding(None, clock=Clock())
    assert isinstance(binding, LocalBinding) and binding.name == "local"


# -- steering -----------------------------------------------------------------------

def test_steer_is_pulled_not_pushed(harness):
    h, svc, _ledger, _bus = harness
    d = svc.dispatch("operator", {"prompt": "work", "idempotency_key": "s1"})
    n = propose(h, dispatch_id=d["dispatch_id"])
    h.continuum_steer("operator", n["node_id"], "focus on tests")
    steers = h.ops.pull_steers(n["node_id"])
    assert [s["text"] for s in steers] == ["focus on tests"]
    assert h.continuum_node("operator", n["node_id"])["state"] == "proposed"


# -- integration: full lifecycle -------------------------------------------------------

def test_full_lifecycle_with_receipts_at_every_step(harness):
    h, svc, ledger, bus = harness
    d = svc.dispatch("operator", {"prompt": "build the thing",
                                  "idempotency_key": "life-1"})
    did = d["dispatch_id"]
    svc.claim("claude-seat", did, "seat-1")
    svc.start("claude-seat", did, "seat-1")
    n = propose(h, graph="life", kind="dispatch", dispatch_id=did)
    nid = n["node_id"]
    assert n["state"] == "active"  # RUNNING dispatch maps to active

    def receipts_for_node():
        return [r for r in ledger.receipts() if r.get("node_id") == nid]

    # gated via the HITL relay
    out = h.continuum_gate("operator", nid, "land this?")
    assert out["state"] == "gated" and out.get("hitl_id")
    assert ledger.get_dispatch(did)["status"] == "WAITING_HITL"
    assert any(e["class"] == "hitl.question" for e in ledger.events(did))
    # answer: reject -> held (origin gated), then resume -> gated,
    # then approve -> active
    out = h.continuum_gate_answer("operator", nid, approved=False,
                                  answer="wait", reason="not ready")
    assert out["state"] == "held" and out["hold_origin"] == "gated"
    # (the dispatch was answered back to RUNNING by the relay; the node
    # resumes to its gate for a fresh question in a real flow — here we
    # repropose-free resume:)
    h.continuum_resume("operator", nid)
    assert h.continuum_node("operator", nid)["state"] == "gated"
    out = h.continuum_gate_answer("operator", nid, approved=True,
                                  answer="go")
    assert out["state"] == "active"
    # hold + resume in the middle
    h.continuum_hold("operator", nid, "dependency")
    h.continuum_resume("operator", nid)
    # land with resolving evidence
    ev = receipt_mod.write_evidence_receipt(
        ledger, correlation_id=d["correlation_id"], caller="operator",
        dispatch_id=did, detail="lifecycle evidence")
    out = h.continuum_land("operator", nid, receipt_mod.evidence_ref(ev))
    assert out["state"] == "landed"
    # a receipt at every step, all carrying the seam version
    names = [r["continuum"] for r in receipts_for_node()]
    for expected in ("continuum.propose", "continuum.gate",
                     "continuum.hold", "continuum.resume",
                     "continuum.land"):
        assert expected in names, names
    assert all(r["seam_version"] == SEAM_VERSION
               for r in receipts_for_node())
    # history is the full path, append-only
    events = [t["event"] for t in
              h.continuum_node("operator", nid)["history"]]
    assert events == ["GATE", "GATE_REJECT", "RESUME", "GATE_APPROVE",
                      "HOLD", "RESUME", "LAND"], events
    # projection reached the interface event surface
    subjects = [s for s, _ in bus.messages]
    assert f"op.event.{did}" in subjects and "op.dispatch.state" in subjects
    # health names the live binding
    health = h.continuum_health("operator")
    assert health["seam"]["binding"] == "local"
    assert health["interface"]["contract_version"] == "1.0.0"
