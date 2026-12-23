"""Harness Wave 5 — kernel-ledger binding wiring tests.

Covers the configuration act the continuum programme's seam note left
to this programme: ``select_binding`` constructing the in-repo
``KernelClient`` when config selects the kernel-ledger binding, the
local binding remaining the default, explicit clients winning over
construction, unreachable planes refusing (never silently falling
back), and — through ``HarnessService`` — LAND evidence resolving
against ``continuum_receipts`` via the client rather than the
interface receipts ledger (design §1.5).
"""

from __future__ import annotations

import pytest

import omega_prime.harness.kernel_client as kernel_client_mod
from omega_prime.harness import (
    HarnessService,
    KernelLedgerBinding,
    LocalBinding,
    NotBoundError,
    select_binding,
)
from omega_prime.interface import InterfaceService
from omega_prime.interface.errors import RefusalError
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger


class FakeKernelClient:
    """The six-method client protocol, in memory."""

    def __init__(self, available: bool = True):
        self._available = available
        self.graphs: list[dict] = []
        self.transitions: list[dict] = []
        self.snapshots: list[dict] = []
        self.receipts: dict[str, dict] = {}
        self.published: list[tuple[str, dict]] = []

    def tables_available(self) -> bool:
        return self._available

    def insert_graph(self, row):
        self.graphs.append(row)
        return {"inserted": True}

    def insert_transition(self, row):
        self.transitions.append(row)
        return {"inserted": True}

    def upsert_snapshot(self, snapshot):
        self.snapshots.append(snapshot)
        return {"upserted": True}

    def get_receipt(self, receipt_id):
        return self.receipts.get(receipt_id)

    def publish(self, subject, payload):
        self.published.append((subject, payload))
        return {"published": True}


def test_default_binding_is_local():
    assert isinstance(select_binding(), LocalBinding)
    assert isinstance(select_binding({}), LocalBinding)
    assert isinstance(select_binding({"binding": "local"}), LocalBinding)


def test_unknown_binding_refused():
    with pytest.raises(NotBoundError):
        select_binding({"binding": "nope"})


def test_select_binding_constructs_inrepo_client(monkeypatch):
    fake = FakeKernelClient()
    monkeypatch.setattr(kernel_client_mod, "KernelClient", lambda: fake)
    binding = select_binding({"binding": "kernel-ledger"})
    assert isinstance(binding, KernelLedgerBinding)
    assert binding.client is fake


def test_select_binding_unreachable_plane_refuses(monkeypatch):
    monkeypatch.setattr(
        kernel_client_mod, "KernelClient",
        lambda: FakeKernelClient(available=False))
    with pytest.raises(NotBoundError):
        select_binding({"binding": "kernel-ledger"})


def test_explicit_client_wins_over_construction(monkeypatch):
    def boom():  # construction must not happen when a client is passed
        raise AssertionError("KernelClient constructed despite explicit client")

    monkeypatch.setattr(kernel_client_mod, "KernelClient", boom)
    fake = FakeKernelClient()
    binding = select_binding({"binding": "kernel-ledger"}, kernel_client=fake)
    assert binding.client is fake


@pytest.fixture()
def kernel_harness(tmp_path):
    ledger = SqliteLedger(str(tmp_path / "ledger.db"))
    bus = InMemoryBus()
    svc = InterfaceService(ledger, bus, tmp_path / "run")
    client = FakeKernelClient()
    harness = HarnessService(
        svc, config={"binding": "kernel-ledger"}, kernel_client=client)
    return harness, client


def test_service_health_reports_kernel_binding(kernel_harness):
    harness, _client = kernel_harness
    health = harness.continuum_health("operator")
    assert health.get("seam", {}).get("binding") == "kernel-ledger"


def test_land_evidence_resolves_via_kernel_client(kernel_harness):
    harness, client = kernel_harness
    # A receipt that exists ONLY in continuum_receipts (the client's
    # store) — the interface receipts ledger has never seen it. If the
    # ops layer swapped the binding's resolver for the interface
    # ledger's, this LAND would refuse.
    client.receipts["rcpt-kernel-only"] = {
        "receipt_id": "rcpt-kernel-only", "tool": "pytest",
        "outcome": "ok", "detail": "kernel-side receipt"}
    harness.continuum_propose("operator", graph_id="g-w5", node_id="g-w5/n1",
                              kind="phase")
    harness.continuum_activate("operator", "g-w5/n1")
    harness.continuum_land("operator", "g-w5/n1",
                           "ledger://receipts/rcpt-kernel-only")
    node = harness.continuum_node("operator", "g-w5/n1")
    assert node["state"] == "landed"
    # The transition and the flow publish went through the client.
    assert [t["event"] for t in client.transitions] == ["ACTIVATE", "LAND"]
    assert [s for s, _ in client.published] == [
        "continuum.machine.g-w5/n1", "continuum.machine.g-w5/n1"]


def test_land_with_unresolvable_ref_refused(kernel_harness):
    harness, _client = kernel_harness
    harness.continuum_propose("operator", graph_id="g-w5", node_id="g-w5/n2",
                              kind="phase")
    harness.continuum_activate("operator", "g-w5/n2")
    with pytest.raises(RefusalError):
        harness.continuum_land("operator", "g-w5/n2",
                               "ledger://receipts/rcpt-does-not-exist")
    assert harness.continuum_node("operator", "g-w5/n2")["state"] == "active"


def test_kernel_client_tracks_transitions_for_snapshot_derivation():
    # The bridge derives the kernel persisted snapshot by replaying the
    # transitions the client passes with upsert_snapshot — so the
    # client must track them, with the ledger's plain-note mapping.
    from omega_prime.harness.kernel_client import KernelClient

    client = KernelClient()
    calls: list[tuple[str, dict]] = []

    def fake_call(mode, obj=None, extra=None):
        calls.append((mode, obj))
        return {"ok": True}

    client._call = fake_call  # type: ignore[method-assign]
    client.insert_transition({
        "node_id": "g/n", "seq": 0, "event": "ACTIVATE",
        "from_state": "proposed", "to_state": "active", "at": 1700000000.0,
        "payload": {}})
    client.insert_transition({
        "node_id": "g/n", "seq": 1, "event": "GATE",
        "from_state": "active", "to_state": "gated", "at": 1700000001.0,
        "payload": {"question": "proceed?"}})
    client.upsert_snapshot({"node_id": "g/n", "state": "gated"})
    mode, body = calls[-1]
    assert mode == "seam-upsert-snapshot"
    assert [t["event"] for t in body["transitions"]] == ["ACTIVATE", "GATE"]
    assert body["transitions"][1]["note"] == "proceed?"
    assert body["transitions"][0]["at"].startswith("2023-11-14T22:13:20")
