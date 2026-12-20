"""Swarm bridge: argv shapes, failure honesty, and the fan-out coordinator."""

from __future__ import annotations

import json
import threading
import time
from pathlib import Path

from omega_prime.agent.swarm_fanout import (
    FANOUT_HARD_CEILING,
    fan_out,
)
from omega_prime.tools.registry import ToolRegistry
from omega_prime.tools.swarm import (
    APPROVAL_TOOLS,
    SWARM_TOOL_NAMES,
    SwarmClient,
    SwarmContext,
    register_swarm_tools,
)


class FakeRun:
    """Records argv; answers like the swarm scripts (JSON on stdout)."""

    def __init__(self, exit_code: int = 0, payload: dict | None = None) -> None:
        self.calls: list[list[str]] = []
        self.exit_code = exit_code
        self.payload = payload if payload is not None else {"status": "ok"}

    def __call__(self, argv: list[str], timeout: int = 120) -> dict:
        self.calls.append(argv)
        return {
            "exit_code": self.exit_code,
            "stdout": json.dumps(self.payload),
            "stderr": "",
        }


def _client(tmp_path: Path, run: FakeRun | None = None) -> SwarmClient:
    return SwarmClient(
        SwarmContext(root=tmp_path / "agent-swarm", run=run or FakeRun())
    )


def test_unconfigured_root_answers_not_configured() -> None:
    client = SwarmClient(SwarmContext(root="", run=FakeRun()))
    assert client.status()["error"].startswith("not_configured")
    assert client.verify("muse-x-20261220")["error"].startswith("not_configured")


def test_decompose_builds_extension_argv(tmp_path: Path) -> None:
    run = FakeRun()
    client = _client(tmp_path, run)
    client.decompose(
        "Build the thing",
        "parallel",
        "low",
        correlation_id="muse-fanout-20261220",
        slices=[{"id": "a", "paths": ["a/**"]}, {"id": "b", "paths": ["b/**"]}],
    )
    argv = run.calls[0]
    assert argv[1].endswith("scripts/orch_plan.py")
    assert argv[2].startswith("--root=")
    assert "--brief-text=Build the thing" in argv
    assert "--pattern=parallel" in argv
    assert "--risk-class=low" in argv
    assert "--correlation-id=muse-fanout-20261220" in argv
    assert any(item.startswith("--slices-json=") for item in argv)
    assert argv[-1] == "--json"


def test_decompose_rejects_unknown_pattern(tmp_path: Path) -> None:
    client = _client(tmp_path)
    try:
        client.decompose("brief", "nope", "low")
    except ValueError as exc:
        assert "pattern" in str(exc)
    else:  # pragma: no cover
        raise AssertionError("expected ValueError")


def test_dispatch_writes_bridge_plan_and_calls_custom_mode(tmp_path: Path) -> None:
    run = FakeRun()
    written: dict[str, str] = {}

    def write(path: Path, text: str) -> None:
        written[str(path)] = text

    client = SwarmClient(
        SwarmContext(root=tmp_path / "agent-swarm", run=run, write=write)
    )
    client.dispatch(
        correlation_id="muse-fanout-20261220",
        task_suffix="docs",
        prefix="FAN",
        capability="docs.bundle",
        agent_id="A15",
        title="Write the docs",
    )
    ((plan_path, plan_text),) = written.items()
    assert "/.swarm/results/dispatch-muse-fanout-20261220-docs.json" in plan_path
    plan = json.loads(plan_text)
    assert plan["tasks"][0]["agent"] == "A15"
    assert plan["tasks"][0]["gates"] == []
    argv = run.calls[0]
    assert argv[1].endswith("scripts/orch_plan.py")
    assert "--plan" in argv
    assert "--correlation-id=muse-fanout-20261220" in argv


def test_transition_and_ingest_argv(tmp_path: Path) -> None:
    run = FakeRun()
    written: dict[str, str] = {}
    client = SwarmClient(
        SwarmContext(
            root=tmp_path / "agent-swarm",
            run=run,
            write=lambda path, text: written.__setitem__(str(path), text),
        )
    )
    client.transition("FAN-docs", "CLAIMED", "seat claimed")
    argv = run.calls[0]
    assert argv[1].endswith("scripts/orch_status.py")
    assert argv[3:5] == ["--transition", "FAN-docs"]
    assert "CLAIMED" in argv
    assert "--reason=seat claimed" in argv
    client.ingest("FAN-docs", {"state": "IN_REVIEW", "summary_md": "done"})
    argv = run.calls[1]
    assert "--task-id=FAN-docs" in argv
    assert any(item.startswith("--ingest=") for item in argv)
    result = json.loads(next(iter(written.values())))
    assert result["task_id"] == "FAN-docs"


def test_script_exit_1_is_fail_data_not_upstream_error(tmp_path: Path) -> None:
    run = FakeRun(exit_code=1, payload={"status": "fail", "error": "E-INPUT"})
    client = _client(tmp_path, run)
    assert client.status()["status"] == "fail"
    # Exit 2 is the scripts' typed error JSON: returned as data, not
    # flattened into a text tail.
    run2 = FakeRun(exit_code=2, payload={"code": "E-INPUT", "message": "bad"})
    client2 = _client(tmp_path, run2)
    assert client2.status()["code"] == "E-INPUT"
    run3 = FakeRun(exit_code=3, payload={})
    client3 = _client(tmp_path, run3)
    assert client3.status()["error"].startswith("upstream_error")


def test_parallel_dispatches_write_distinct_bridge_files(tmp_path: Path) -> None:
    import threading as _threading

    written: dict[str, str] = {}
    lock = _threading.Lock()

    def write(path: Path, text: str) -> None:
        with lock:
            written[str(path)] = text

    client = SwarmClient(
        SwarmContext(root=tmp_path / "agent-swarm", run=FakeRun(), write=write)
    )

    def one(suffix: str) -> None:
        client.dispatch(
            correlation_id="muse-fanout-20261220",
            task_suffix=suffix,
            prefix="FAN",
            capability="docs.bundle",
            agent_id="A15",
            title=f"Unit {suffix}",
        )

    threads = [_threading.Thread(target=one, args=(f"u{i}",)) for i in range(6)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(written) == 6
    assert all(
        any(f"dispatch-muse-fanout-20261220-u{i}.json" in path for path in written)
        for i in range(6)
    )


def test_registry_approval_flags() -> None:
    registry = ToolRegistry()
    names = register_swarm_tools(registry, SwarmClient(SwarmContext()))
    assert names == list(SWARM_TOOL_NAMES)
    for name in SWARM_TOOL_NAMES:
        assert registry.approval_required(name) == (name in APPROVAL_TOOLS)
    out = json.loads(registry.dispatch("swarm_verify", {"correlation_id": "x"}))
    assert out["error"] == "approval required" or "not_configured" in str(out)


class FakeSwarm:
    """In-memory stand-in for the client fan_out drives."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.transitions: list[tuple[str, str]] = []
        self.ingests: list[tuple[str, str]] = []
        self.dispatched: list[str] = []

    def dispatch(self, **kwargs) -> dict:
        with self.lock:
            self.dispatched.append(kwargs["task_suffix"])
        return {"status": "ok"}

    def transition(self, task_id: str, state: str, reason: str) -> dict:
        with self.lock:
            self.transitions.append((task_id, state))
        return {"status": "ok"}

    def ingest(self, task_id: str, result: dict) -> dict:
        with self.lock:
            self.ingests.append((task_id, result["state"]))
        return {"status": "ok"}

    def verify(self, correlation_id: str) -> dict:
        return {"verdict": "X6", "complete": True}


def _units(n: int) -> list[dict]:
    return [
        {
            "suffix": f"u{i}",
            "capability": "docs.bundle",
            "agent_id": "A15",
            "title": f"Unit {i}",
            "goal": f"do unit {i}",
        }
        for i in range(n)
    ]


def test_fan_out_runs_seats_in_parallel_and_records_lifecycle() -> None:
    swarm = FakeSwarm()
    live = {"now": 0, "peak": 0}
    lock = threading.Lock()

    def spawn(unit: dict) -> str:
        with lock:
            live["now"] += 1
            live["peak"] = max(live["peak"], live["now"])
        time.sleep(0.25)
        with lock:
            live["now"] -= 1
        return f"done {unit['suffix']}"

    started = time.time()
    manifest = fan_out(
        swarm,
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=_units(6),
        spawn=spawn,
        max_parallel=3,
    )
    elapsed = time.time() - started
    assert live["peak"] == 3  # the bound is the width, no more, no less
    assert elapsed < 6 * 0.25  # serial would take the full 1.5s
    assert len(manifest["units"]) == 6
    assert all(unit["state"] == "IN_REVIEW" for unit in manifest["units"])
    assert {state for _, state in swarm.transitions} == {"CLAIMED", "IN_PROGRESS"}
    assert all(state == "IN_REVIEW" for _, state in swarm.ingests)
    assert manifest["verify"]["complete"] is True
    # Overlap evidence: seat windows intersect.
    first = manifest["units"][0]
    assert any(
        other["seat_started_at"] < first["seat_finished_at"]
        for other in manifest["units"][1:]
    )


def test_fan_out_bound_never_exceeds_hard_ceiling() -> None:
    swarm = FakeSwarm()
    manifest = fan_out(
        swarm,
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=_units(2),
        spawn=lambda unit: "ok",
        max_parallel=99,
    )
    assert manifest["max_parallel"] == FANOUT_HARD_CEILING


def test_fan_out_expand_adds_a_follow_up_round() -> None:
    swarm = FakeSwarm()

    def expand(outcomes: list[dict]) -> list[dict]:
        if any(unit["suffix"] == "join" for unit in outcomes):
            return []
        return [
            {
                "suffix": "join",
                "capability": "plan.arbitrate",
                "agent_id": "A01",
                "title": "Join",
                "goal": "synthesize",
                "depends_on": [unit["suffix"] for unit in outcomes],
            }
        ]

    manifest = fan_out(
        swarm,
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=_units(3),
        spawn=lambda unit: "ok",
        expand=expand,
    )
    assert manifest["rounds"] == 2
    assert manifest["units"][-1]["suffix"] == "join"


def test_fan_out_swarms_failure_is_recorded_not_raised() -> None:
    class BrokenSwarm(FakeSwarm):
        def dispatch(self, **kwargs) -> dict:
            return {"error": "not_configured: no checkout"}

    manifest = fan_out(
        BrokenSwarm(),
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=_units(2),
        spawn=lambda unit: "ok",
    )
    assert all(unit["state"] == "FAILED" for unit in manifest["units"])
    assert all(unit["errors"] for unit in manifest["units"])


def test_fan_out_fail_payload_never_spawns_the_seat() -> None:
    class FailSwarm(FakeSwarm):
        def dispatch(self, **kwargs) -> dict:
            return {"status": "fail"}  # no "error" key: still a failure

    spawned: list[str] = []

    def _spawn(unit: dict) -> str:
        spawned.append(unit["suffix"])
        return "ok"

    manifest = fan_out(
        FailSwarm(),
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=_units(2),
        spawn=_spawn,
    )
    assert spawned == []
    assert all(unit["state"] == "FAILED" for unit in manifest["units"])


def test_fan_out_failed_dependency_blocks_dependents() -> None:
    swarm = FakeSwarm()
    units = [
        *_units(1),
        {
            "suffix": "child",
            "capability": "docs.bundle",
            "agent_id": "A15",
            "title": "Child",
            "goal": "depends on u0",
            "depends_on": ["u0"],
        },
    ]

    def spawn(unit: dict) -> str:
        raise RuntimeError("seat died")

    manifest = fan_out(
        swarm,
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=units,
        spawn=spawn,
    )
    assert [unit["suffix"] for unit in manifest["units"]] == ["u0"]
    assert any(
        entry.get("suffix") == "child" and "dependency failed" in entry["error"]
        for entry in manifest["errors"]
    )


def test_fan_out_malformed_unit_is_recorded_not_raised() -> None:
    swarm = FakeSwarm()
    manifest = fan_out(
        swarm,
        correlation_id="muse-fanout-20261220",
        prefix="FAN",
        units=[{"suffix": "bad"}],
        spawn=lambda unit: "ok",
    )
    assert manifest["units"][0]["state"] == "FAILED"
    assert manifest["units"][0]["errors"]
