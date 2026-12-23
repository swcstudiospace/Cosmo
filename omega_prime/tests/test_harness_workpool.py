"""Swarm workpool tests (Wave 4, design §3).

Unit: correlation naming, manifest round-trip + bounds, the full
Swarm→kernel mapping, and the pure sync planner over every shape the
pool can produce. Integration: a fake Swarm client that enforces
Swarm's real LEGAL_TRANSITIONS and models the gates-[] ingest
reconcile (IN_REVIEW result -> APPROVED -> DONE), driving pool units
through the harness operations — happy path, block/resume,
changes-requested rework, escalation gating, failure holds,
cancellation — and the §3.5 four-part LAND rule, leg by leg.
"""

import subprocess

import pytest

from omega_prime.harness import HarnessService
from omega_prime.harness.workpool import (
    LEGAL_TRANSITIONS,
    SWARM_STATES,
    SWARM_TO_CONTINUUM,
    HelperSwarmClient,
    PoolError,
    PoolLandError,
    PoolManifest,
    PoolSyncError,
    SwarmCallError,
    UnitSpec,
    Workpool,
    correlation_for,
    plan_sync_events,
)
from omega_prime.interface import InterfaceService
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger

CORR = "muse-harness-w4-test-20261223"
PREFIX = "TWP"


class Clock:
    def __init__(self):
        self.t = 1_700_000_000.0

    def __call__(self):
        return self.t


class FakeSwarmClient:
    """In-memory Swarm: legal transitions enforced, ingest reconciles
    an accepted IN_REVIEW result to DONE (the gates-[] behaviour)."""

    def __init__(self, *, verdict: bool = True):
        self.tasks: dict[str, dict] = {}
        self.verdict = verdict
        self.transitions: list[tuple[str, str, str]] = []

    def dispatch(self, *, correlation_id, task_suffix, prefix, capability,
                 agent_id, title, risk_class="low", priority=None,
                 acceptance=None, dry_run=False):
        task_id = f"{prefix}-{task_suffix}"
        assert task_id not in self.tasks, "duplicate dispatch"
        self.tasks[task_id] = {
            "task_id": task_id, "correlation_id": correlation_id,
            "agent": agent_id, "capability": capability, "state": "PLANNED",
            "attempt": 0, "gates_required": []}
        return {"task_id": task_id, "state": "PLANNED"}

    def transition(self, task_id, state, reason, dry_run=False):
        task = self.tasks[task_id]
        assert reason and reason.strip(), "reason required"
        assert state in LEGAL_TRANSITIONS[task["state"]], \
            f"illegal {task['state']} -> {state}"
        task["state"] = state
        if state == "CLAIMED":
            task["attempt"] += 1
        self.transitions.append((task_id, state, reason))
        return {"task_id": task_id, "state": state}

    def ingest(self, task_id, result):
        task = self.tasks[task_id]
        assert result["task_id"] == task_id
        state = result["state"]
        assert state in ("IN_PROGRESS", "IN_REVIEW", "FAILED", "BLOCKED")
        # task.result v1 schema: outputs[] entries are objects.
        assert all(isinstance(o, dict) for o in result.get("outputs", []))
        if state == "IN_REVIEW":
            assert task["state"] in ("IN_PROGRESS", "CLAIMED", "PLANNED")
            task["state"] = "DONE"  # reconcile: APPROVED -> DONE, gates []
        else:
            task["state"] = state
        return {"status": "ok", "task": dict(task)}

    def status(self, correlation_id):
        tasks = [dict(t) for t in self.tasks.values()
                 if t["correlation_id"] == correlation_id]
        counts: dict[str, int] = {}
        for t in tasks:
            counts[t["state"]] = counts.get(t["state"], 0) + 1
        return {"correlation_id": correlation_id, "tasks": tasks,
                "counts": counts,
                "complete": bool(tasks) and all(
                    t["state"] == "DONE" for t in tasks)}

    def verify(self, correlation_id):
        if not self.verdict:
            return {"raw": ""}
        return {"raw": f"[A01/orch_status] OK\nproof verdict for "
                       f"{correlation_id}: local-only\n"
                       f"events: 9 local record(s)"}

    def live(self):
        return {"live": {"swarm": {"state": "running"}}}

    def state(self):
        return {"swarm_state": "running"}


def make_pool(tmp_path, *, verdict=True):
    clock = Clock()
    tmp_path.mkdir(parents=True, exist_ok=True)
    ledger = SqliteLedger(str(tmp_path / "ledger.db"))
    bus = InMemoryBus()
    svc = InterfaceService(ledger, bus, tmp_path / "run", clock=clock)
    harness = HarnessService(svc, clock=clock)
    client = FakeSwarmClient(verdict=verdict)
    manifest = PoolManifest(slug="w4-test", prefix=PREFIX,
                            correlation_id=CORR, risk_ceiling="medium")
    return Workpool(harness, client, manifest), client, ledger


def spec(suffix="impl", **kw):
    base = {"suffix": suffix, "title": f"unit {suffix}",
            "capability": "code.backend", "agent_id": "A05"}
    base.update(kw)
    return UnitSpec(**base)


def drive_to_in_progress(pool, suffix="impl"):
    s = spec(suffix)
    pool.register_unit(s)
    task_id = s.task_id(PREFIX)
    pool.dispatch_unit(task_id)
    pool.claim_unit(task_id, "executor claims the unit")
    pool.start_unit(task_id, "work begins")
    return task_id


@pytest.fixture(autouse=True)
def command_log(tmp_path, monkeypatch):
    """Point the desk's captured-execution log at the test's tmp dir."""
    monkeypatch.setenv("OMEGA_PRIME_COMMAND_LOG",
                       str(tmp_path / "command-log.jsonl"))


def evidence(claim="unit work complete"):
    """Desk evidence: a captured execution + a claim citing it."""
    from omega_prime.receipts import append_execution
    cmd = "python3 -m pytest omega_prime/tests/test_harness_workpool.py -q"
    append_execution(cmd, 0, "14 passed", cwd=".")
    return {"commands": [{"cmd": cmd, "exit_code": 0}],
            "claims": [{"claim": claim, "evidence_command_index": 0}]}


EVIDENCE = None  # built per-test by evidence() (captured executions)


# -- naming / manifest ---------------------------------------------------

def test_correlation_naming():
    from datetime import date
    assert correlation_for("w4-swarm-workpools", date(2026, 12, 23)) == \
        "muse-harness-w4-swarm-workpools-20261223"


def test_manifest_roundtrip_and_bounds(tmp_path):
    m = PoolManifest(slug="w4-test", prefix=PREFIX, correlation_id=CORR,
                     risk_ceiling="low")
    m.add_unit(spec())
    with pytest.raises(PoolError):
        m.add_unit(spec("impl"))  # duplicate suffix
    with pytest.raises(PoolError):
        m.add_unit(spec("risky", risk_class="high"))  # above ceiling
    path = m.save(tmp_path / "manifest.json")
    loaded = PoolManifest.load(path)
    assert loaded.to_dict() == m.to_dict()
    assert loaded.pool_id == CORR
    assert loaded.version == "1.0.0"


# -- mapping / sync planner ------------------------------------------------

def test_mapping_covers_all_swarm_states():
    from omega_prime.harness.seam import STATES
    assert set(SWARM_TO_CONTINUUM) == set(SWARM_STATES)
    assert len(SWARM_STATES) == 14
    assert set(SWARM_TO_CONTINUUM.values()) <= STATES
    # §3.4 spot checks
    assert SWARM_TO_CONTINUUM["BLOCKED"] == "held"
    assert SWARM_TO_CONTINUUM["ESCALATED"] == "gated"
    assert SWARM_TO_CONTINUUM["CANCELLED"] == "held"
    assert SWARM_TO_CONTINUUM["FAILED"] == "held"
    assert SWARM_TO_CONTINUUM["DONE"] == "landed"
    assert SWARM_TO_CONTINUUM["IN_REVIEW"] == "active"


def test_plan_sync_events_shapes():
    assert plan_sync_events("proposed", "IN_PROGRESS") == ["ACTIVATE"]
    assert plan_sync_events("proposed", "PLANNED") == []
    assert plan_sync_events("active", "BLOCKED") == ["BLOCK"]
    assert plan_sync_events("active", "CHANGES_REQUESTED") == ["HOLD"]
    assert plan_sync_events("active", "FAILED") == ["HOLD"]
    assert plan_sync_events("active", "CANCELLED") == ["HOLD"]
    assert plan_sync_events("active", "ESCALATED") == ["GATE"]
    assert plan_sync_events("held", "CLAIMED", hold_origin="active") == \
        ["RESUME"]
    assert plan_sync_events("held", "ESCALATED", hold_origin="active") == \
        ["RESUME", "GATE"]
    assert plan_sync_events("held", "ESCALATED", hold_origin="gated") == \
        ["RESUME"]
    assert plan_sync_events("gated", "IN_PROGRESS") == ["GATE_APPROVE"]
    assert plan_sync_events("active", "DONE") == []  # sync never lands
    assert plan_sync_events("held", "DONE") == []
    with pytest.raises(PoolSyncError):
        plan_sync_events("proposed", "BLOCKED")
    with pytest.raises(PoolSyncError):
        plan_sync_events("proposed", "ESCALATED")
    with pytest.raises(PoolSyncError):
        plan_sync_events("landed", "IN_PROGRESS")


# -- lifecycle integration ---------------------------------------------------

def test_pool_happy_path_and_land(tmp_path):
    pool, client, ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "active"
    assert node["surface"] == "swarm" and node["surface_id"] == task_id

    pool.submit_result(task_id, summary_md="work done",
                       metrics={"tests": 3})
    assert client.tasks[task_id]["state"] == "DONE"
    assert pool.ops.node("operator", task_id)["state"] == "active"  # not yet

    out = pool.land_unit(task_id, **evidence())
    assert out["node"]["state"] == "landed"
    receipt = next(r for r in ledger.receipts()
                   if r["receipt_id"] == out["receipt_id"])
    assert task_id in receipt["detail"] and CORR in receipt["detail"]
    assert out["evidence_ref"] == f"ledger://receipts/{out['receipt_id']}"
    status = pool.pool_status()
    assert status["graph"]["node_counts"]["landed"] == 1
    assert status["store_complete"] is True


def test_dispatch_exactly_once(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    s = spec()
    pool.register_unit(s)
    task_id = s.task_id(PREFIX)
    pool.dispatch_unit(task_id)
    with pytest.raises(PoolError):
        pool.dispatch_unit(task_id)


def test_pool_block_and_resume(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    pool.block_unit(task_id, "waiting on a dependency")
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "held"
    assert node["hold_origin"] == "active"
    assert node["hold_reason"] == "waiting on a dependency"
    pool.release_unit(task_id, "dependency landed")
    assert pool.ops.node("operator", task_id)["state"] == "active"
    pool.start_unit(task_id, "work resumes")
    pool.submit_result(task_id, summary_md="done after block")
    assert pool.land_unit(task_id, **evidence())["node"]["state"] == "landed"


def test_pool_changes_requested_rework(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    pool.transition_unit(task_id, "IN_REVIEW", "work submitted for review")
    pool.transition_unit(task_id, "CHANGES_REQUESTED",
                         "review asks for changes")
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "held" and node["hold_origin"] == "active"
    pool.transition_unit(task_id, "IN_PROGRESS", "rework begins")
    assert pool.ops.node("operator", task_id)["state"] == "active"
    pool.submit_result(task_id, summary_md="rework done")
    assert pool.land_unit(task_id, **evidence())["node"]["state"] == "landed"


def test_pool_escalation_gates_and_releases(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    pool.transition_unit(task_id, "IN_REVIEW", "work submitted for review")
    pool.transition_unit(task_id, "CHANGES_REQUESTED",
                         "review asks for changes")
    pool.escalate_unit(task_id, "Which behaviour should the unit ship?")
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "gated"
    assert node["gate_question"] == "Which behaviour should the unit ship?"
    # Operator answers in the store: ESCALATED -> PLANNED -> CLAIMED.
    pool.transition_unit(task_id, "PLANNED", "operator answered: ship it")
    assert pool.ops.node("operator", task_id)["state"] == "active"
    pool.claim_unit(task_id, "re-claimed after escalation")
    pool.start_unit(task_id, "work resumes after escalation")
    pool.submit_result(task_id, summary_md="done after escalation")
    assert pool.land_unit(task_id, **evidence())["node"]["state"] == "landed"


def test_pool_failure_holds_then_retry_resumes(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    pool.transition_unit(task_id, "FAILED", "executor hit a wall")
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "held"  # failure is a hold, never terminal
    pool.transition_unit(task_id, "RETRY", "retry the unit")
    assert pool.ops.node("operator", task_id)["state"] == "held"
    pool.transition_unit(task_id, "CLAIMED", "retry claim")
    assert pool.ops.node("operator", task_id)["state"] == "active"
    pool.start_unit(task_id, "retry begins")
    pool.submit_result(task_id, summary_md="done on retry")
    assert pool.land_unit(task_id, **evidence())["node"]["state"] == "landed"


def test_pool_cancelled_is_superseded_never_landed(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    pool.cancel_unit(task_id, "superseded by a new unit")
    node = pool.ops.node("operator", task_id)
    assert node["state"] == "held"
    assert node["hold_reason"] == "cancelled-superseded"
    with pytest.raises(PoolLandError):
        pool.land_unit(task_id, **evidence())


def test_land_rule_legs_refused(tmp_path):
    pool, _client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    with pytest.raises(PoolLandError):  # §3.5(1): not DONE
        pool.land_unit(task_id, **evidence())

    pool2, _c2, _l2 = make_pool(tmp_path / "b", verdict=False)
    task2 = drive_to_in_progress(pool2)
    pool2.submit_result(task2, summary_md="done")
    with pytest.raises(PoolLandError):  # §3.5(2): no X6 verdict present
        pool2.land_unit(task2, **evidence())
    assert pool2.ops.node("operator", task2)["state"] == "active"


def test_submit_result_normalises_string_outputs(tmp_path):
    pool, client, _ledger = make_pool(tmp_path)
    task_id = drive_to_in_progress(pool)
    seen = {}
    real_ingest = client.ingest

    def spy(tid, result):
        seen.update(result)
        return real_ingest(tid, result)

    client.ingest = spy
    pool.submit_result(task_id, summary_md="done",
                       outputs=["omega_prime/harness/workpool.py",
                                {"kind": "report", "uri": "wave4-proof/"}])
    assert seen["outputs"] == [
        {"kind": "file", "uri": "omega_prime/harness/workpool.py"},
        {"kind": "report", "uri": "wave4-proof/"}]


def test_adopt_unit_projects_existing_task(tmp_path):
    pool, client, _ledger = make_pool(tmp_path)
    s = spec()
    client.dispatch(correlation_id=CORR, task_suffix=s.suffix,
                    prefix=PREFIX, capability=s.capability,
                    agent_id=s.agent_id, title=s.title)
    task_id = s.task_id(PREFIX)
    client.transition(task_id, "CLAIMED", "claimed outside the pool")
    client.transition(task_id, "IN_PROGRESS", "work started outside")
    pool.adopt_unit(s)
    assert pool.ops.node("operator", task_id)["state"] == "active"
    with pytest.raises(PoolError):
        pool.dispatch_unit(task_id)  # adopted units are not re-dispatched


# -- helper client -------------------------------------------------------------

def test_helper_client_argv_and_verify_wrap(monkeypatch):
    calls = []

    class Proc:
        def __init__(self, stdout, returncode=0):
            self.stdout = stdout
            self.stderr = ""
            self.returncode = returncode

    def fake_run(argv, **kw):
        calls.append(argv)
        tool = argv[argv.index("--name") + 1]
        if tool == "swarm_verify":
            return Proc("proof verdict for c-1: local-only")
        return Proc('{"status": "ok", "tasks": []}')

    monkeypatch.setattr(subprocess, "run", fake_run)
    client = HelperSwarmClient(helper="/tmp/swarm-status.py")
    out = client.status("c-1")
    assert out["status"] == "ok"
    assert calls[0][1] == "/tmp/swarm-status.py"
    assert calls[0][2] == "call-tool"
    verdict = client.verify("c-1")
    assert verdict == {"raw": "proof verdict for c-1: local-only"}
    with pytest.raises(SwarmCallError):
        client.transition("T-1", "DONE", "")  # reason is mandatory
