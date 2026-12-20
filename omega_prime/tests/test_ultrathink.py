"""Phase 35: ultrathink bridge tools and turn routine behind fakes."""

from __future__ import annotations

import json
import os
import subprocess
import time
from pathlib import Path

import pytest

import omega_prime.grokbot.doctor as doctor_module
from omega_prime.grokbot.doctor import GrokBotDoctor, summarize_checks
from omega_prime.integrations.ultrathink import (
    READINESS_ENV_KEYS,
    ULTRATHINK_REQUIRED_BINS,
    ship_enabled,
    ultrathink_readiness,
)
from omega_prime.routines.ultrathink_turn import (
    _candidates,
    candidate_state_dirs,
    resolve_turn_plan,
)
from omega_prime.setup_check import check_ultrathink, run_checks
from omega_prime.tools.approvals import ApprovalLog
from omega_prime.tools.registry import ToolRegistry
from omega_prime.tools.ultrathink import (
    UltrathinkClient,
    UltrathinkContext,
    UltrathinkLoopStateReader,
    register_ultrathink_tools,
)


def _run_factory(routes, calls=None):
    calls = [] if calls is None else calls

    def run(argv, timeout=120):
        calls.append(argv)
        for binary, sub, result in routes:
            if argv[0].endswith(f"/bin/{binary}") and argv[1 : 1 + len(sub)] == sub:
                return dict(result)
        return {"exit_code": 1, "stdout": "", "stderr": "no route"}

    return run


def _ctx(**overrides):
    calls = overrides.pop("calls", None)
    routes = [
        (
            "ultrathink",
            ["status"],
            {"exit_code": 0, "stdout": "Prompt Uplift on\n", "stderr": ""},
        ),
        (
            "ultrathink-mcp",
            ["track", "complete"],
            {"exit_code": 0, "stdout": '{"ok": true}', "stderr": ""},
        ),
        (
            "ultrathink-mcp",
            ["session", "mark"],
            {"exit_code": 0, "stdout": '{"synced": true}', "stderr": ""},
        ),
        (
            "ultrathink-ship",
            ["assess"],
            {"exit_code": 0, "stdout": '{"done": true}', "stderr": ""},
        ),
        (
            "ultrathink-ship",
            ["pr"],
            {"exit_code": 0, "stdout": '{"ok": true}', "stderr": ""},
        ),
        (
            "ultrathink-ship",
            ["review"],
            {"exit_code": 0, "stdout": '{"ready": true}', "stderr": ""},
        ),
        (
            "ultrathink-ship",
            ["merge"],
            {"exit_code": 0, "stdout": '{"merged": true}', "stderr": ""},
        ),
    ]
    base = {"root": "/opt/ultrathink", "run": _run_factory(routes, calls)}
    base.update(overrides)
    return UltrathinkContext(**base)


def test_bridge_verbs_and_argv():
    calls: list[list[str]] = []
    client = UltrathinkClient(_ctx(env={"ULTRATHINK_SHIP": "1"}, calls=calls))
    assert client.track_complete("s.json") == {"ok": True, "result": {"ok": True}}
    assert client.session_mark("s.json", "synced") == {
        "ok": True,
        "result": {"synced": True},
    }
    assert client.ship_assess("s.json") == {"ok": True, "result": {"done": True}}
    assert client.ship_pr("s.json") == {"ok": True, "result": {"ok": True}}
    assert client.ship_review("s.json") == {"ok": True, "result": {"ready": True}}
    assert client.ship_merge("s.json") == {"ok": True, "result": {"merged": True}}
    assert [call[1:] for call in calls[-3:]] == [
        ["pr", "--state", "s.json"],
        ["review", "--state", "s.json"],
        ["merge", "--state", "s.json"],
    ]
    with pytest.raises(ValueError):
        client.track_complete("")
    with pytest.raises(ValueError):
        client.session_mark("s.json", "bogus")


@pytest.mark.parametrize(
    "value",
    [None, "", "0", "false", "FALSE", "TRUE", "True", " true ", "1 ", "yes", "on", "2"],
)
def test_ship_disabled_strict_values(value):
    calls: list[list[str]] = []
    env = {} if value is None else {"ULTRATHINK_SHIP": value}
    client = UltrathinkClient(_ctx(env=env, calls=calls))
    for action in (client.ship_pr, client.ship_review, client.ship_merge):
        assert "ship_disabled" in action("s.json")["error"]
    assert calls == []


def test_ship_disabled_precedes_root_and_nonmutating_verbs_remain_available():
    calls: list[list[str]] = []
    client = UltrathinkClient(_ctx(calls=calls, root=""))
    assert "ship_disabled" in client.ship_pr("s.json")["error"]
    assert calls == []
    assert "not_configured" in client.status()["error"]
    assert "not_configured" in client.ship_assess("s.json")["error"]
    assert "not_configured" in client.track_complete("s.json")["error"]
    assert "not_configured" in client.session_mark("s.json", "synced")["error"]


def test_unconfigured_nonzero_and_approvals():
    bare = UltrathinkClient(UltrathinkContext())
    assert "not_configured" in bare.status()["error"]
    assert "ship_disabled" in bare.ship_pr("s.json")["error"]
    enabled_unconfigured = UltrathinkClient(
        UltrathinkContext(env={"ULTRATHINK_SHIP": "true"})
    )
    assert "not_configured" in enabled_unconfigured.ship_pr("s.json")["error"]
    failing = UltrathinkClient(
        _ctx(
            run=lambda argv, timeout=120: {
                "exit_code": 2,
                "stdout": "",
                "stderr": "boom",
            }
        )
    )
    assert "upstream_error" in failing.ship_assess("s.json")["error"]
    assert "boom" in failing.ship_assess("s.json")["output_tail"]

    log = ApprovalLog()
    registry = ToolRegistry(approval_log=log)
    register_ultrathink_tools(
        registry,
        UltrathinkClient(_ctx(env={"ULTRATHINK_SHIP": "true"})),
    )
    for gated in (
        "ult_track_complete",
        "ult_session_mark",
        "ult_ship_pr",
        "ult_ship_review",
        "ult_ship_merge",
    ):
        args = (
            {"state": "s.json", "mark": "synced"}
            if gated == "ult_session_mark"
            else {"state": "s.json"}
        )
        assert json.loads(registry.dispatch(gated, args)) == {
            "error": "approval required",
            "tool": gated,
        }
    assert log.approve("ult_ship_pr", "ada").get("approved") is True
    assert (
        json.loads(registry.dispatch("ult_ship_pr", {"state": "s.json"}))["ok"] is True
    )
    assert json.loads(registry.dispatch("ult_status", {}))["ok"] is True
    assert log.approve("ult_session_mark", "ada").get("approved") is True
    assert (
        "kicked-off or synced"
        in json.loads(
            registry.dispatch("ult_session_mark", {"state": "s.json", "mark": "bogus"})
        )["error"]
    )


def test_resolve_turn_plan(tmp_path):
    first = tmp_path / "one"
    second = tmp_path / "two"
    first.mkdir()
    second.mkdir()
    spec = second / "spec.xml"
    spec.write_text("<ORIGINAL>hi</ORIGINAL>", encoding="utf-8")
    (second / "last-plan.json").write_text(
        json.dumps({"specPath": str(spec)}), encoding="utf-8"
    )
    found = resolve_turn_plan(state_dirs=[first, second])
    assert found["found"] is True and found["spec_exists"] is True
    assert found["stale"] is False
    assert found["plan_path"].endswith("last-plan.json")
    (first / "last-plan.json").write_text("not json", encoding="utf-8")
    assert resolve_turn_plan(state_dirs=[first])["found"] is False
    assert resolve_turn_plan(state_dirs=[tmp_path / "missing"])["found"] is False
    assert resolve_turn_plan(env={"HOME": str(tmp_path)})["found"] is False
    state = tmp_path / "state"
    (state / "ultrathink").mkdir(parents=True)
    (state / "ultrathink" / "last-plan.json").write_text(
        json.dumps({"specPath": str(spec)}), encoding="utf-8"
    )
    preferred = resolve_turn_plan(
        env={"HOME": str(tmp_path), "OMEGA_PRIME_STATE_DIR": str(state)}
    )
    assert preferred["found"] is True
    assert preferred["plan_path"].endswith("ultrathink/last-plan.json")
    aged = tmp_path / "aged"
    aged.mkdir()
    plan_file = aged / "last-plan.json"
    plan_file.write_text(json.dumps({"specPath": str(spec)}), encoding="utf-8")
    old = time.time() - 25 * 3600.0
    os.utime(plan_file, (old, old))

    stale = resolve_turn_plan(state_dirs=[aged])
    assert stale["found"] is False and stale["stale"] is True
    assert resolve_turn_plan(state_dirs=[aged], max_age_hours=48.0)["found"] is True


def _isolated_env(tmp_path, **overrides):
    home = tmp_path / "home"
    home.mkdir(exist_ok=True)
    env = {"HOME": str(home)}
    for key in READINESS_ENV_KEYS:
        if key != "HOME":
            env.pop(key, None)
    env.update(overrides)
    return env


def _fake_root(tmp_path, modes=None):
    root = tmp_path / "ultrathink"
    bindir = root / "bin"
    bindir.mkdir(parents=True)
    modes = modes or {}
    for name in ULTRATHINK_REQUIRED_BINS:
        mode = modes.get(name, "exec")
        path = bindir / name
        if mode == "dir":
            path.mkdir()
        elif mode != "missing":
            path.write_text("", encoding="utf-8")
            path.chmod(0o755 if mode == "exec" else 0o644)
    return root


def test_candidate_state_dirs_precedence_and_pi_exclusivity(tmp_path):
    env = _isolated_env(
        tmp_path,
        OMEGA_PRIME_STATE_DIR="/state",
        ULTRATHINK_STATE_DIR="/ultra",
        GROK_PLUGIN_DATA="/plugin",
        GROK_HOME="/grok",
        HERMES_HOME="/hermes",
        XDG_CONFIG_HOME="/xdg",
        PI_CODING_AGENT_DIR="/pi",
    )
    expected = [
        Path("/state/ultrathink"),
        Path("/ultra"),
        Path("/plugin/ultrathink"),
        Path("/grok/plugin-data/ultrathink"),
        Path("/hermes/ultrathink"),
        Path("/xdg/muse/ultrathink"),
        Path("/pi/ultrathink"),
        Path(env["HOME"]) / ".claude/ultrathink",
    ]
    assert candidate_state_dirs(env) == expected
    assert _candidates(env) == [path / "last-plan.json" for path in expected]
    defaults = candidate_state_dirs({"HOME": env["HOME"]})
    assert defaults == [
        Path(env["HOME"]) / ".grok/plugin-data/ultrathink",
        Path(env["HOME"]) / ".hermes/ultrathink",
        Path(env["HOME"]) / ".config/muse/ultrathink",
        Path(env["HOME"]) / ".omp/agent/ultrathink",
        Path(env["HOME"]) / ".claude/ultrathink",
    ]


@pytest.mark.parametrize("root_value", [None, ""])
def test_readiness_not_configured_never_probes_bin(tmp_path, monkeypatch, root_value):
    distractor = _fake_root(tmp_path)
    env = _isolated_env(
        tmp_path, **({"ULTRATHINK_ROOT": root_value} if root_value is not None else {})
    )
    original_is_file = Path.is_file
    original_is_dir = Path.is_dir

    def guard(method):
        def checked(path):
            assert not (path == distractor / "bin" or path.parent == distractor / "bin")
            return method(path)

        return checked

    monkeypatch.setattr(Path, "is_file", guard(original_is_file))
    monkeypatch.setattr(Path, "is_dir", guard(original_is_dir))
    monkeypatch.setattr(
        os, "access", lambda path, mode: pytest.fail("unexpected access probe")
    )
    result = ultrathink_readiness(env)
    assert result["state"] == "not_configured"
    assert result["root"] == ""
    assert result["preferred_state_dir"]
    assert result["problems"] == []


def test_readiness_root_is_file_reports_all_missing_binaries(tmp_path):
    root = tmp_path / "root-file"
    root.write_text("not a directory", encoding="utf-8")

    result = ultrathink_readiness(_isolated_env(tmp_path, ULTRATHINK_ROOT=str(root)))

    assert result["state"] == "root_invalid"
    assert result["root"] == str(root)
    assert result["problems"] == [
        f"bin/{name}: missing" for name in ULTRATHINK_REQUIRED_BINS
    ]


@pytest.mark.parametrize("name", ULTRATHINK_REQUIRED_BINS)
@pytest.mark.parametrize(
    "mode,reason",
    [("missing", "missing"), ("dir", "not a file"), ("noexec", "not executable")],
)
def test_readiness_invalid_binary_matrix(tmp_path, name, mode, reason):
    root = _fake_root(tmp_path, {name: mode})
    result = ultrathink_readiness(_isolated_env(tmp_path, ULTRATHINK_ROOT=str(root)))
    assert result["state"] == "root_invalid"
    assert result["problems"] == [f"bin/{name}: {reason}"]


def test_readiness_oserror_reports_failed_path(tmp_path, monkeypatch):
    root = _fake_root(tmp_path)
    failed = root / "bin" / ULTRATHINK_REQUIRED_BINS[0]
    original_is_file = Path.is_file

    def is_file(path):
        if path == failed:
            raise PermissionError("permission denied")
        return original_is_file(path)

    monkeypatch.setattr(Path, "is_file", is_file)
    result = ultrathink_readiness(_isolated_env(tmp_path, ULTRATHINK_ROOT=str(root)))
    assert result["state"] == "root_invalid"
    assert any(str(failed) in problem for problem in result["problems"])


@pytest.mark.parametrize(
    "value", [None, "", "0", "false", "TRUE", "True", " true ", "yes", "on", "2"]
)
def test_readiness_ship_literals_off(tmp_path, value):
    root = _fake_root(tmp_path)
    env = _isolated_env(tmp_path, ULTRATHINK_ROOT=str(root))
    if value is not None:
        env["ULTRATHINK_SHIP"] = value
    assert ultrathink_readiness(env)["state"] == "ready_ship_off"
    assert ultrathink_readiness(env)["ship_enabled"] is ship_enabled(env)


@pytest.mark.parametrize("value", ["1", "true"])
def test_readiness_ship_literals_on(tmp_path, value):
    root = _fake_root(tmp_path)
    env = _isolated_env(tmp_path, ULTRATHINK_ROOT=str(root), ULTRATHINK_SHIP=value)
    assert ultrathink_readiness(env)["state"] == "ready_ship_on"


def test_readiness_readonly_guards(tmp_path, monkeypatch):
    root = _fake_root(tmp_path)
    env = _isolated_env(tmp_path, ULTRATHINK_ROOT=str(root))
    for candidate in candidate_state_dirs(env):
        candidate.mkdir(parents=True, exist_ok=True)
        (candidate / "last-plan.json").write_text("{malformed", encoding="utf-8")
    (root / "omega-prime.json").write_text("{}", encoding="utf-8")
    monkeypatch.setattr(subprocess, "Popen", lambda *a, **k: pytest.fail("spawn"))
    monkeypatch.setattr(subprocess, "run", lambda *a, **k: pytest.fail("spawn"))
    from omega_prime import config
    from omega_prime.routines import ultrathink_turn

    monkeypatch.setattr(
        ultrathink_turn,
        "resolve_turn_plan",
        lambda *a, **k: pytest.fail("plan resolution"),
    )
    monkeypatch.setattr(
        config, "load_config", lambda *a, **k: pytest.fail("config read")
    )
    original = Path.read_text

    def guarded(path, *args, **kwargs):
        assert path.name not in ("last-plan.json", "omega-prime.json")
        return original(path, *args, **kwargs)

    monkeypatch.setattr(Path, "read_text", guarded)
    assert ultrathink_readiness(env)["state"] == "ready_ship_off"


@pytest.mark.parametrize(
    "value,state,ok,ship,root_kind",
    [
        (None, "not_configured", None, "off", None),
        ("invalid", "root_invalid", False, "off", "invalid"),
        ("off", "ready_ship_off", True, "off", "valid"),
        ("on", "ready_ship_on", True, "on", "valid"),
    ],
)
def test_check_ultrathink_row_mapping(
    tmp_path, monkeypatch, value, state, ok, ship, root_kind
):
    env = _isolated_env(tmp_path)
    if root_kind == "valid":
        root = _fake_root(tmp_path)
        monkeypatch.setenv("ULTRATHINK_ROOT", str(root))
    elif root_kind == "invalid":
        root = tmp_path / "missing"
        monkeypatch.setenv("ULTRATHINK_ROOT", str(root))
    else:
        root = None
        monkeypatch.delenv("ULTRATHINK_ROOT", raising=False)
    ship_value = "true" if value == "on" else None
    if ship_value is None:
        monkeypatch.delenv("ULTRATHINK_SHIP", raising=False)
    else:
        monkeypatch.setenv("ULTRATHINK_SHIP", ship_value)
    for key in READINESS_ENV_KEYS:
        if key not in {"HOME", "ULTRATHINK_ROOT", "ULTRATHINK_SHIP"}:
            monkeypatch.delenv(key, raising=False)
    monkeypatch.setenv("HOME", env["HOME"])
    result, detail = check_ultrathink(tmp_path)
    assert result is ok
    assert state in detail
    assert ("ULTRATHINK_ROOT not set" if root is None else str(root)) in detail
    assert f"ship {ship}" in detail
    assert "plan discovery dir:" in detail
    assert str(Path(env["HOME"]) / ".grok/plugin-data/ultrathink") in detail
    assert ship_value is None or f"ULTRATHINK_SHIP={ship_value}" not in detail
    assert set(run_checks(tmp_path)["ultrathink"]) == {"ok", "detail"}


@pytest.mark.parametrize(
    "state,status,root_kind,ship",
    [
        ("not_configured", "WARN", None, "off"),
        ("root_invalid", "FAIL", "invalid", "off"),
        ("ready_ship_off", "PASS", "valid", "off"),
        ("ready_ship_on", "PASS", "valid", "on"),
    ],
)
def test_doctor_ultrathink_row(tmp_path, monkeypatch, state, status, root_kind, ship):
    env = _isolated_env(tmp_path)
    if root_kind == "valid":
        root = _fake_root(tmp_path)
        env["ULTRATHINK_ROOT"] = str(root)
    elif root_kind == "invalid":
        root = tmp_path / "missing"
        env["ULTRATHINK_ROOT"] = str(root)
    else:
        root = None
    ship_value = "1" if ship == "on" else None
    if ship_value is not None:
        env["ULTRATHINK_SHIP"] = ship_value
    doctor = GrokBotDoctor(tmp_path, env=env)
    check = doctor._check_ultrathink()
    assert check.id == "ultrathink_readiness"
    assert check.category == "Integrations" and check.status == status
    assert state in check.message
    assert ("ULTRATHINK_ROOT not set" if root is None else str(root)) in check.message
    assert f"ship {ship}" in check.message
    assert "plan discovery dir:" in check.message
    assert str(Path(env["HOME"]) / ".grok/plugin-data/ultrathink") in check.message
    assert ship_value is None or f"ULTRATHINK_SHIP={ship_value}" not in check.message
    assert (check.remediation is not None) is (status in ("WARN", "FAIL"))
    monkeypatch.setattr(doctor_module, "_port_probe", lambda *args, **kwargs: None)
    assert [c.id for c in doctor.run_all_checks(check_port=59123)].count(
        "ultrathink_readiness"
    ) == 1
    summary = summarize_checks([check])
    assert set(summary["checks"][0]) == {
        "id",
        "name",
        "category",
        "status",
        "message",
        "fix_hint",
    }


def test_engine_child_env_carries_the_ship_opt_in() -> None:
    """The engine's omp (and its MCP child) gets the checkout and the opt-in."""
    from omega_prime.engine.jobs import child_env

    child = child_env({"ULTRATHINK_ROOT": "/srv/ut", "ULTRATHINK_SHIP": "1"})
    assert child["ULTRATHINK_ROOT"] == "/srv/ut"
    assert child["ULTRATHINK_SHIP"] == "1"
    assert "ULTRATHINK_SHIP" not in child_env({"ULTRATHINK_ROOT": "/srv/ut"})


# --- Client-loop session reads (ult_sessions_list / ult_session_get) --------

_PLANNED_ID = "312ae5fc-91ad-43c9-9f40-6320366fbb65"
_RUNNING_ID = "88176055-5a6a-43aa-b967-a2ce3a3fe829"
_NOPLAN_ID = "6c3f1028-68ba-4b2e-b879-641f1e1e9838"
_BARRED_SENTINEL = "BARRED-CONTENT-MUST-NEVER-BE-SERVED"


def _loop_state_dir(tmp_path):
    """Fake loop state dir shaped like the real client-loop store."""
    state = tmp_path / "loop-state"
    state.mkdir()
    graph = {
        "version": 1,
        "goal": "Plan the thing",
        "nodes": [
            {
                "id": "n1",
                "title": "Understand",
                "dependsOn": [],
                "wave": 1,
                "steps": ["a", "b"],
            },
            {
                "id": "n2",
                "title": "Build",
                "dependsOn": ["n1"],
                "wave": 2,
                "steps": ["c"],
            },
            {
                "id": "n3",
                "title": "Verify",
                "dependsOn": ["n1", "n2"],
                "wave": 2,
                "steps": ["d", "e", "f"],
            },
        ],
        "waves": [
            {"wave": 1, "parallel": False, "ids": ["n1"]},
            {"wave": 2, "parallel": True, "ids": ["n2", "n3"]},
        ],
        # No "edges" in counts on purpose: edges derive from dependsOn (3).
        "counts": {"nodes": 3, "waves": 2, "steps": 6},
        "degraded": False,
        "truncated": False,
    }
    result = {
        "sessionId": _PLANNED_ID,
        "status": "planned",
        "mode": "client",
        "text": "PLAN TEXT",
        "questions": [{"question": "Scope?", "default": "This one"}],
        "graph": graph,
    }
    (state / f"{_PLANNED_ID}.json").write_text(
        json.dumps(
            {
                "sessionId": _PLANNED_ID,
                "prompt": "plan the thing",
                "bundleFile": str(state / f"{_PLANNED_ID}.bundle.json"),
                "answersFile": str(state / f"{_PLANNED_ID}.answers.json"),
                "keysDir": str(state / f"{_PLANNED_ID}.keys"),
            }
        ),
        encoding="utf-8",
    )
    (state / f"{_PLANNED_ID}.plan.json").write_text(
        json.dumps({"result": result, "graph": {"graph": graph}}),
        encoding="utf-8",
    )
    # Barred-by-design neighbours, present in the fixture on purpose.
    (state / f"{_PLANNED_ID}.bundle.json").write_text(
        json.dumps({"raw": _BARRED_SENTINEL}), encoding="utf-8"
    )
    (state / f"{_PLANNED_ID}.answers.json").write_text(
        json.dumps({"answers": _BARRED_SENTINEL}), encoding="utf-8"
    )
    keys = state / f"{_PLANNED_ID}.keys"
    keys.mkdir()
    (keys / "k1.json").write_text(
        json.dumps({"key": _BARRED_SENTINEL}), encoding="utf-8"
    )
    # A running session whose result has no graph yet.
    (state / f"{_RUNNING_ID}.json").write_text(
        json.dumps({"sessionId": _RUNNING_ID, "prompt": "running one"}),
        encoding="utf-8",
    )
    (state / f"{_RUNNING_ID}.plan.json").write_text(
        json.dumps(
            {
                "result": {
                    "sessionId": _RUNNING_ID,
                    "status": "running",
                    "mode": "client",
                    "text": "not finished",
                    "pollAfterSec": 10,
                },
                "graph": {"sessionId": _RUNNING_ID, "status": "running"},
            }
        ),
        encoding="utf-8",
    )
    # A pointer with no plan file at all: the common no-plan case.
    (state / f"{_NOPLAN_ID}.json").write_text(
        json.dumps({"sessionId": _NOPLAN_ID, "prompt": "no plan yet"}),
        encoding="utf-8",
    )
    # Non-session files sharing the dir must be ignored by the listing.
    (state / "failover-cooldowns.json").write_text("{}", encoding="utf-8")
    old = time.time() - 3600.0
    os.utime(state / f"{_PLANNED_ID}.json", (old, old))
    os.utime(state / f"{_RUNNING_ID}.json", (old + 60, old + 60))
    return state


def test_loop_sessions_list_enumerates_newest_first(tmp_path):
    reader = UltrathinkLoopStateReader(_loop_state_dir(tmp_path))
    out = reader.sessions_list()
    assert out["ok"] is True
    sessions = out["sessions"]
    assert [s["sessionId"] for s in sessions] == [
        _NOPLAN_ID,
        _RUNNING_ID,
        _PLANNED_ID,
    ]
    planned = sessions[2]
    assert planned["status"] == "planned" and planned["mode"] == "client"
    assert planned["hasPlan"] is True and planned["hasGraph"] is True
    assert planned["counts"] == {"nodes": 3, "waves": 2, "steps": 6, "edges": 3}
    assert planned["promptExcerpt"] == "plan the thing"
    running = sessions[1]
    assert running["status"] == "running" and running["hasGraph"] is False
    assert running["counts"] is None
    noplan = sessions[0]
    assert noplan["status"] == "no-plan" and noplan["hasPlan"] is False
    assert reader.sessions_list(limit=1)["sessions"][0]["sessionId"] == _NOPLAN_ID
    with pytest.raises(ValueError):
        reader.sessions_list(limit=0)
    with pytest.raises(ValueError):
        reader.sessions_list(limit="5")  # type: ignore[arg-type]  # deliberate: runtime validation probe


def test_loop_session_get_status_plan_graph(tmp_path):
    reader = UltrathinkLoopStateReader(_loop_state_dir(tmp_path))
    status = reader.session_get(_PLANNED_ID)
    assert status["ok"] is True and status["status"] == "planned"
    assert status["pendingQuestions"] == 1 and "text" not in status
    plan = reader.session_get(_PLANNED_ID, "plan")
    assert plan["text"] == "PLAN TEXT" and plan["textTruncated"] is False
    assert plan["questions"][0]["question"] == "Scope?"
    graph = reader.session_get(_PLANNED_ID, "graph")
    assert graph["counts"]["edges"] == 3
    assert graph["edges"] == [
        {"from": "n1", "to": "n2"},
        {"from": "n1", "to": "n3"},
        {"from": "n2", "to": "n3"},
    ]
    assert [n["id"] for n in graph["nodes"]] == ["n1", "n2", "n3"]
    assert graph["truncated"] is False
    noplan = reader.session_get(_NOPLAN_ID, "graph")
    assert noplan["ok"] is True and noplan["status"] == "no-plan"
    assert noplan["counts"] is None and noplan["nodes"] == []
    missing = reader.session_get("00000000-0000-0000-0000-000000000000")
    assert "not_found" in missing["error"]
    with pytest.raises(ValueError):
        reader.session_get(_PLANNED_ID, "bundle")


@pytest.mark.parametrize(
    "bad_id",
    [
        "../etc/passwd",
        "..\\..\\secret",
        "312ae5fc-91ad-43c9-9f40-6320366fbb65.bundle",
        "312ae5fc-91ad-43c9-9f40-6320366fbb65/..",
        "/home/hatch/workspace/custom-connectors/custom.ultrathink/state/"
        "312ae5fc-91ad-43c9-9f40-6320366fbb65",
        "not-a-session",
        "",
        None,
        42,
    ],
)
def test_loop_session_get_rejects_traversal_and_bad_ids(tmp_path, bad_id):
    reader = UltrathinkLoopStateReader(_loop_state_dir(tmp_path))
    with pytest.raises(ValueError):
        reader.session_get(bad_id)


def test_loop_reads_not_configured_when_dir_unset_or_missing(tmp_path):
    assert "not_configured" in UltrathinkLoopStateReader().sessions_list()["error"]
    assert (
        "not_configured"
        in UltrathinkLoopStateReader().session_get(_PLANNED_ID)["error"]
    )
    missing = UltrathinkLoopStateReader(tmp_path / "does-not-exist")
    assert "not_configured" in missing.sessions_list()["error"]
    assert "not_configured" in missing.session_get(_PLANNED_ID)["error"]


def test_loop_reads_never_serve_barred_files(tmp_path):
    state = _loop_state_dir(tmp_path)
    reader = UltrathinkLoopStateReader(state)
    registry = ToolRegistry(approval_log=ApprovalLog())
    register_ultrathink_tools(registry, UltrathinkClient(_ctx()), reader)
    outputs = [
        registry.dispatch("ult_sessions_list", {}),
        registry.dispatch("ult_sessions_list", {"limit": 50}),
        registry.dispatch("ult_session_get", {"session_id": _PLANNED_ID}),
        registry.dispatch(
            "ult_session_get", {"session_id": _PLANNED_ID, "include": "plan"}
        ),
        registry.dispatch(
            "ult_session_get", {"session_id": _PLANNED_ID, "include": "graph"}
        ),
        registry.dispatch(
            "ult_session_get", {"session_id": _PLANNED_ID, "include": "bundle"}
        ),
        registry.dispatch(
            "ult_session_get", {"session_id": _PLANNED_ID, "include": "answers"}
        ),
        registry.dispatch(
            "ult_session_get", {"session_id": _PLANNED_ID, "include": "keys"}
        ),
    ]
    for out in outputs:
        assert _BARRED_SENTINEL not in out
    # The barred includes are refused, and the reads are not approval-gated.
    for out in outputs[-3:]:
        assert "include must be status, plan, or graph" in out
    assert json.loads(outputs[0])["ok"] is True
