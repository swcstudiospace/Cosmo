"""Harness Wave 5 — console client tests (contract C-10 surface).

The console client is a consumer/operator client of the contract over
HarnessService: consumer reads pass, consumer steers refuse (locally,
before the service is even consulted), and an operator client drives
the full lifecycle including the HITL gate-answer leg.
"""

from __future__ import annotations

import pytest

from omega_prime.harness import HarnessService
from omega_prime.harness import receipts as receipt_mod
from omega_prime.harness.console_client import ConsoleClient
from omega_prime.interface import InterfaceService, RefusalError
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger


@pytest.fixture()
def service(tmp_path):
    ledger = SqliteLedger(str(tmp_path / "ledger.db"))
    bus = InMemoryBus()
    svc = InterfaceService(ledger, bus, tmp_path / "run")
    return HarnessService(svc), ledger


def test_bad_principal_refused(service):
    svc, _ledger = service
    with pytest.raises(RefusalError):
        ConsoleClient(svc, principal="admin")


def test_consumer_reads_and_steer_refusal(service):
    svc, _ledger = service
    consumer = ConsoleClient(svc, principal="consumer")
    health = consumer.health()
    assert health["seam"]["binding"] == "local"
    assert consumer.graphs() is not None
    with pytest.raises(RefusalError):
        consumer.propose(graph_id="g", node_id="g/n", kind="phase")
    with pytest.raises(RefusalError):
        consumer.land("g/n", "ledger://receipts/x")


def test_operator_full_lifecycle_with_gate(service):
    svc, ledger = service
    # from_service builds a fresh HarnessService over the same
    # interface service (its documented purpose); the interface ledger
    # — and therefore evidence resolution — is shared with svc.
    op = ConsoleClient.from_service(svc.interface, principal="operator")
    assert op.service.interface is svc.interface
    op.propose(graph_id="g", node_id="g/n", kind="phase")
    op.activate("g/n")
    op.gate("g/n", "console gate: proceed?")
    assert op.node("g/n")["state"] == "gated"
    op.gate_answer("g/n", approved=True, answer="yes")
    assert op.node("g/n")["state"] == "active"
    op.hold("g/n", "console hold")
    assert op.node("g/n")["state"] == "held"
    op.resume("g/n")
    assert op.node("g/n")["state"] == "active"
    ev = receipt_mod.write_evidence_receipt(
        ledger, correlation_id="console-test", caller="operator",
        dispatch_id=None, detail="console client lifecycle")
    op.land("g/n", receipt_mod.evidence_ref(ev))
    assert op.node("g/n")["state"] == "landed"
    graphs = op.graphs()
    counts = [g for g in graphs if g["graph_id"] == "g"]
    assert counts and counts[0]["node_counts"]["landed"] == 1
