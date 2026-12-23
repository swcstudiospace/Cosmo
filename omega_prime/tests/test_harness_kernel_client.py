"""Tests for the harness seam kernel client (Wave 5).

Protocol-shape: KernelClient exposes EXACTLY the six methods
seam.py's KernelLedgerBinding names (tables_available, insert_graph,
insert_transition, upsert_snapshot, get_receipt, publish) — no more
protocol surface is promised, and each is callable.

Seq translation: the seam's TransitionRecord.seq is 0-based; the
ledger seq is seq+1. Verified with a stubbed bridge runner (_call).

Live exercise: env-guarded (CONTINUUM_LIVE=1). Runs the client
end-to-end against the real ledger under graph prefix
``harness-seam-w5-<ts>`` and verifies by direct SQL counts plus a
JetStream subject count. NOTE (honest label): the seam's machine is
the harness's Python ContinuumMachine, NOT an XState actor — so the
XState reconciler (kernel/driver/reconcile.py) is NOT run over seam
nodes; verification here is SQL counts + flow subject count only.
"""

from __future__ import annotations

import json
import os
import subprocess
import time
from pathlib import Path

import pytest

from omega_prime.harness.kernel_client import KernelClient

EXPECTED_METHODS = {"tables_available", "insert_graph",
                    "insert_transition", "upsert_snapshot",
                    "get_receipt", "publish"}


def test_protocol_shape():
    client = KernelClient()
    for name in EXPECTED_METHODS:
        assert callable(getattr(client, name)), name
    from omega_prime.harness.kernel_client import PROTOCOL_METHODS
    assert set(PROTOCOL_METHODS) == EXPECTED_METHODS


class StubClient(KernelClient):
    def __init__(self):
        super().__init__()
        self.calls = []

    def _call(self, mode, obj=None, extra=None):
        self.calls.append((mode, obj, extra))
        if mode == "seam-tables":
            return {"all": True, "tables": {}}
        if mode == "seam-get-receipt":
            return {"exists": False, "receipt_id": (extra or [""])[0]}
        return {"ok": True}


def test_seq_translation_is_plus_one():
    client = StubClient()
    row = {"seq": 0, "node_id": "g/n", "graph_id": "g", "event": "ACTIVATE",
           "from_state": "proposed", "to_state": "active", "at": 1.0,
           "payload": {}}
    client.insert_transition(row)
    mode, sent, _ = client.calls[-1]
    assert mode == "seam-insert-transition"
    assert sent["seq"] == 1  # ledger seq = seam 0-based seq + 1
    assert row["seq"] == 0   # caller's row is not mutated


def test_get_receipt_none_when_absent():
    client = StubClient()
    assert client.get_receipt("rcpt-nope") is None
    assert client.tables_available() is True


def test_insert_graph_and_snapshot_pass_through():
    client = StubClient()
    client.insert_graph({"graph_id": "g", "node_id": "g/n", "kind": "phase",
                         "state": "proposed", "kernel_version": "1.0.0",
                         "machine_version": "1.1.0", "seam_version": "1.0.0"})
    assert client.calls[-1][0] == "seam-insert-graph"
    client.upsert_snapshot({"node_id": "g/n", "state": "proposed"})
    assert client.calls[-1][0] == "seam-upsert-snapshot"


# ----------------------------------------------------------------------
# Live exercise (env-guarded)
# ----------------------------------------------------------------------

LIVE = os.environ.get("CONTINUUM_LIVE") == "1"
HOME = Path.home()
BENDSQL = HOME / "workspace/harness/databend/bendsql"
PASS_FILE = HOME / "workspace/harness/kanbanos-bridge/run/databend-omega.pass"
WAVE6_PY = (HOME / "workspace/programmes/delta-forge-data-continuum"
            / "wave6/.venv/bin/python")
PLANE_LIB = (HOME / "workspace/programmes/graph-phase-continuum-upgrade"
             / "kernel/driver/lib")


def _sql(query: str) -> list[list[str]]:
    pw = PASS_FILE.read_text().strip()
    dsn = f"databend://omega_prime:{pw}@127.0.0.1:18000/default?sslmode=disable"
    out = subprocess.run(
        [str(BENDSQL), "--dsn", dsn,
         f"--query=SET ROLE omega_plane; USE kanbanos_bridge; {query}"],
        capture_output=True, text=True, timeout=120)
    assert out.returncode == 0, out.stderr
    return [line.split("\t") for line in out.stdout.strip().splitlines()
            if line.strip()]


@pytest.mark.skipif(not LIVE, reason="CONTINUUM_LIVE=1 not set")
def test_live_client_end_to_end():
    from omega_prime.gpsl import continuum_adapter as gpsl
    ts = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    graph = f"harness-seam-w5-{ts}"
    node = f"{graph}/node-a"
    client = KernelClient()

    assert client.tables_available() is True
    client.insert_graph({"graph_id": graph, "node_id": node, "kind": "phase",
                         "state": "proposed", "kernel_version": "1.0.0",
                         "machine_version": "1.1.0", "seam_version": "1.0.0"})
    rows = _sql(f"SELECT count() FROM continuum_graphs "
                f"WHERE graph_id = '{graph}'")
    assert rows[0][0] == "1"
    # insert if absent: a second registration adds no row
    client.insert_graph({"graph_id": graph, "node_id": f"{graph}/node-b",
                         "kind": "phase", "state": "proposed",
                         "kernel_version": "1.0.0",
                         "machine_version": "1.1.0", "seam_version": "1.0.0"})
    rows = _sql(f"SELECT count() FROM continuum_graphs "
                f"WHERE graph_id = '{graph}'")
    assert rows[0][0] == "1"

    record = {"seq": 0, "node_id": node, "graph_id": graph,
              "event": "ACTIVATE", "from_state": "proposed",
              "to_state": "active", "at": time.time(), "payload": {},
              "seam_version": "1.0.0", "kernel_version": "1.0.0",
              "machine_version": "1.1.0"}
    client.insert_transition(record)
    client.publish(f"continuum.machine.{node}", record)
    client.upsert_snapshot({"node_id": node, "state": "active",
                            "hold_origin": None, "hold_reason": None,
                            "hold_kind": None, "gate_question": None,
                            "history_len": 1, "seam_version": "1.0.0"})

    rows = _sql(f"SELECT seq FROM continuum_transitions "
                f"WHERE node_id = '{node}'")
    assert rows == [["1"]]  # seam seq 0 landed as ledger seq 1
    rows = _sql(f"SELECT state, graph_id FROM continuum_snapshots "
                f"WHERE node_id = '{node}'")
    assert rows[0][0] == "active" and rows[0][1] == graph

    receipt_id = f"rcpt-harness-seam-w5-{ts}"
    gpsl.seed_receipt(receipt_id, "harness-seam-test", "pass",
                      "live exercise receipt", correlation=graph)
    got = client.get_receipt(receipt_id)
    assert got is not None and got["receipt_id"] == receipt_id
    assert client.get_receipt("rcpt-definitely-absent-w5") is None

    # JetStream subject count via the wave6 venv python (plane lib).
    script = (
        "import asyncio, sys\n"
        f"sys.path.insert(0, {str(PLANE_LIB)!r})\n"
        "from plane import nats_connect\n"
        "async def main():\n"
        "    nc = await nats_connect()\n"
        "    js = nc.jetstream()\n"
        f"    info = await js.stream_info('CONTINUUM_MACHINES', "
        f"subjects_filter='continuum.machine.{node}')\n"
        f"    print((info.state.subjects or {{}}).get("
        f"'continuum.machine.{node}', 0))\n"
        "    await nc.close()\n"
        "asyncio.run(main())\n")
    out = subprocess.run([str(WAVE6_PY), "-c", script],
                         capture_output=True, text=True, timeout=120)
    assert out.returncode == 0, out.stderr
    assert int(out.stdout.strip().splitlines()[-1]) == 1
    print(json.dumps({"graph": graph, "node": node, "flow_events": 1}))
