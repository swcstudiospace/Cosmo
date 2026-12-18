"""Red team family: T3MP3ST loopback tools behind a fake transport."""

from __future__ import annotations

import functools
import json
from typing import Any

from omega_prime.config import load_config, redteam_enabled
from omega_prime.grokbot.interceptors import ToolCall, run_tool_call
from omega_prime.tools.approvals import ApprovalLog
from omega_prime.tools.redteam import (
    REDTEAM_TOOL_NAMES,
    RedteamClient,
    RedteamContext,
    register_redteam_tools,
    resolve_bearer_token,
)
from omega_prime.tools.registry import ToolRegistry

APPROVALS = (
    "tempest_mission_start",
    "tempest_mission_stop",
    "tempest_operator_task",
    "tempest_purple_synthesize",
    "tempest_hat_dispatch",
)


class FakeTransport:
    """Records every request; answers from canned (method, path) routes."""

    def __init__(self, routes: dict | None = None, error: Exception | None = None):
        self.routes = routes if routes is not None else {}
        self.error = error
        self.bases: list[str] = []
        self.calls: list[tuple[str, str, Any]] = []
        self.header_lines: list[dict[str, str]] = []

    def __call__(
        self,
        base_url: str,
        method: str,
        path: str,
        payload: Any,
        headers: dict[str, str],
        timeout: float,
    ) -> tuple[int, Any]:
        self.bases.append(base_url)
        self.calls.append((method, path, payload))
        self.header_lines.append(dict(headers))
        if self.error is not None:
            raise self.error
        route = self.routes.get((method, path))
        if route is None and "?" in path:
            route = self.routes.get((method, path.split("?", 1)[0]))
        if route is None:
            return 404, {"ok": False, "error": f"no route for {method} {path}"}
        return route


def _routes(**overrides) -> dict:
    routes: dict[Any, Any] = {
        ("GET", "/api/mission/status"): (200, {"mission": "m-1", "active": True}),
        ("GET", "/api/llm/status"): (200, {"model": "child", "live": True}),
        ("GET", "/api/oauth/status"): (200, {"sessions": 1}),
        ("GET", "/api/mission/report"): (200, {"summary": "clean"}),
        ("GET", "/api/operators/list"): (200, {"operators": [{"id": "op-1"}]}),
        ("GET", "/api/findings"): (200, {"findings": []}),
        ("GET", "/api/teams/tool-grants"): (
            200,
            {"grants": {"black": ["gate"], "blue": ["detect"], "recon": ["scan"]}},
        ),
        ("GET", "/api/operators/prompts"): (
            200,
            {"operators": [{"archetype": "recon"}]},
        ),
        ("POST", "/api/mission/start"): (200, {"missionId": "m-1"}),
        ("POST", "/api/mission/stop"): (200, {}),
        ("POST", "/api/teams/purple/synthesize"): (200, {"posture": "mixed"}),
        ("POST", "/api/operators/spawn"): (200, {"operator": {"id": "op-1"}}),
        ("POST", "/api/operators/op-1/task"): (200, {"accepted": True}),
    }
    routes.update(overrides)
    return routes


def _client(transport=None, **overrides) -> tuple[RedteamClient, FakeTransport]:
    transport = transport if transport is not None else FakeTransport(_routes())
    overrides.setdefault("gateway_url", "http://127.0.0.1:3333")
    ctx = RedteamContext(request=transport, **overrides)
    return RedteamClient(ctx), transport


def _registry(client: RedteamClient) -> ToolRegistry:
    registry = ToolRegistry(approval_log=ApprovalLog())
    register_redteam_tools(registry, client)
    return registry


def test_registration_returns_exactly_the_eleven_names_with_approval_flags():
    client, _ = _client()
    registry = ToolRegistry(approval_log=ApprovalLog())
    names = register_redteam_tools(registry, client)
    assert names == list(REDTEAM_TOOL_NAMES)
    assert len(names) == 11
    for name in REDTEAM_TOOL_NAMES:
        assert registry.approval_required(name) == (name in APPROVALS)


def test_dispatch_routes_gets_per_the_contract_table():
    client, transport = _client()
    registry = _registry(client)
    status = json.loads(registry.dispatch("tempest_status", {}))
    assert status["tool"] == "tempest_status"
    assert status["mission"]["data"]["mission"] == "m-1"
    assert status["llm"]["data"]["live"] is True
    assert transport.calls == [
        ("GET", "/api/mission/status", None),
        ("GET", "/api/llm/status", None),
    ]
    transport.calls.clear()
    listed = json.loads(registry.dispatch("tempest_operators_list", {}))
    assert listed["data"]["operators"] == [{"id": "op-1"}]
    assert transport.calls == [("GET", "/api/operators/list", None)]
    transport.calls.clear()
    report = json.loads(registry.dispatch("tempest_report", {}))
    assert report["data"]["summary"] == "clean"
    assert transport.calls == [("GET", "/api/mission/report", None)]
    transport.calls.clear()
    quoted = json.loads(registry.dispatch("tempest_report", {"missionId": "m/9"}))
    assert quoted["status"] == 404  # route not stubbed; the call shape is the point
    assert transport.calls == [("GET", "/api/mission/m%2F9/report", None)]
    transport.calls.clear()
    filtered = json.loads(registry.dispatch("tempest_findings", {"missionId": "m-1"}))
    assert filtered["ok"] is True
    assert transport.calls == [("GET", "/api/findings?missionId=m-1", None)]
    transport.calls.clear()
    plain = json.loads(registry.dispatch("tempest_findings", {}))
    assert plain["ok"] is True
    assert transport.calls == [("GET", "/api/findings", None)]


def test_dispatch_routes_posts_per_the_contract_table():
    log = ApprovalLog()
    for name in (
        "tempest_mission_start",
        "tempest_mission_stop",
        "tempest_operator_task",
        "tempest_purple_synthesize",
    ):
        log.approve(name, "tester")
    client, transport = _client()
    registry = ToolRegistry(approval_log=log)
    register_redteam_tools(registry, client)
    started = json.loads(
        registry.dispatch(
            "tempest_mission_start",
            {"name": "n", "targets": [{"host": "example.com"}], "operators": ["recon"]},
        )
    )
    assert started["data"]["missionId"] == "m-1"
    assert transport.calls == [
        ("GET", "/api/operators/list", None),
        ("GET", "/api/operators/prompts", None),
        (
            "POST",
            "/api/mission/start",
            {"name": "n", "targets": [{"host": "example.com"}], "operators": ["recon"]},
        ),
    ]
    transport.calls.clear()
    bare = json.loads(registry.dispatch("tempest_mission_start", {}))
    assert bare["ok"] is True
    assert transport.calls == [("POST", "/api/mission/start", {})]
    transport.calls.clear()
    stopped = json.loads(registry.dispatch("tempest_mission_stop", {}))
    assert stopped["ok"] is True
    assert transport.calls == [("POST", "/api/mission/stop", {})]
    transport.calls.clear()
    tasked = json.loads(
        registry.dispatch(
            "tempest_operator_task",
            {"operatorId": "op-1", "taskName": "t", "taskDescription": "d"},
        )
    )
    assert tasked["data"]["accepted"] is True
    assert transport.calls == [
        ("GET", "/api/operators/list", None),
        ("POST", "/api/operators/op-1/task", {"taskName": "t", "taskDescription": "d"}),
    ]
    transport.calls.clear()
    missing = json.loads(registry.dispatch("tempest_operator_task", {"taskName": "t"}))
    assert missing == {"ok": False, "error": "operatorId required"}
    assert transport.calls == []
    transport.calls.clear()
    # Unverified supplied rows (fabricated finding / any detection) never POST.
    purple = json.loads(
        registry.dispatch(
            "tempest_purple_synthesize",
            {"findings": [{"id": "f-1"}], "detections": [{"gap": "d-1"}]},
        )
    )
    assert purple["ok"] is False
    assert "synthesis_unverified" in purple["error"]
    assert transport.calls == []
    empty = json.loads(registry.dispatch("tempest_purple_synthesize", {}))
    assert empty["ok"] is True
    assert transport.calls == [
        ("GET", "/api/findings", None),
        ("POST", "/api/teams/purple/synthesize", {"findings": [], "detections": []}),
    ]


def test_purple_synthesize_verifies_findings_against_live_ledger():
    routes = _routes(
        **{("GET", "/api/findings"): (200, {"findings": [
            {"id": "f-1", "severity": "high"}, {"id": "f-2"}]})}
    )
    client, transport = _client(FakeTransport(routes))
    # Verified ledger row passes, sent in ledger order; unapproved at
    # registry level and fabricated/detection inputs never reach POST.
    body = client.purple_synthesize(findings=[{"id": "f-2"}, {"id": "f-1", "severity": "high"}])
    assert body["data"]["posture"] == "mixed"
    assert transport.calls[-1] == (
        "POST", "/api/teams/purple/synthesize",
        {"findings": [{"id": "f-1", "severity": "high"}, {"id": "f-2"}], "detections": []},
    )
    transport.calls.clear()
    for kwargs in ({"findings": [{"id": "f-9"}]},
                   {"findings": [{"id": "f-1", "severity": "low"}]},
                   {"findings": [{"id": "f-1"}]},
                   {"findings": [{"severity": "high"}]},
                   {"detections": [{"gap": "d-1"}]},
                   {"findings": [{"id": "f-1", "severity": "high"}],
                    "detections": [{"gap": "d-1"}]}):
        body = client.purple_synthesize(**kwargs)
        assert body["ok"] is False and "synthesis_unverified" in body["error"]
        assert all(c[0] != "POST" for c in transport.calls)
        transport.calls.clear()
    registry = _registry(client)
    assert json.loads(registry.dispatch("tempest_purple_synthesize", {})) == {
        "error": "approval required", "tool": "tempest_purple_synthesize"}
    assert transport.calls == []


def test_providers_composes_llm_and_oauth_gets():
    client, transport = _client()
    registry = _registry(client)
    body = json.loads(registry.dispatch("tempest_providers", {}))
    assert body == {
        "tool": "tempest_providers",
        "llm": {"ok": True, "status": 200, "data": {"model": "child", "live": True}},
        "oauth": {"ok": True, "status": 200, "data": {"sessions": 1}},
    }
    assert transport.calls == [
        ("GET", "/api/llm/status", None),
        ("GET", "/api/oauth/status", None),
    ]


def test_hats_list_projects_teams_and_hats_from_the_responses():
    client, transport = _client()
    registry = _registry(client)
    body = json.loads(registry.dispatch("tempest_hats_list", {}))
    assert body == {
        "tool": "tempest_hats_list",
        "ok": True,
        "teams": [],
        "hats": [{"hat": "recon", "grants": ["scan"], "hasPrompt": True}],
    }
    assert transport.calls == [
        ("GET", "/api/teams/tool-grants", None),
        ("GET", "/api/operators/prompts", None),
    ]


def test_hats_list_reports_a_partial_failure_without_projecting():
    routes = _routes()
    routes[("GET", "/api/operators/prompts")] = (503, {"error": "down"})
    client, _ = _client(FakeTransport(routes))
    body = client.hats_list()
    assert body["ok"] is False
    assert body["prompts"] == {"ok": False, "status": 503, "data": {"error": "down"}}
    assert body["grants"]["ok"] is True
    assert "teams" not in body
    assert "hats" not in body


def test_hat_dispatch_spawns_then_tasks_the_spawned_operator():
    client, transport = _client()
    log = ApprovalLog()
    log.approve("tempest_hat_dispatch", "tester")
    registry = ToolRegistry(approval_log=log)
    register_redteam_tools(registry, client)
    body = json.loads(
        registry.dispatch(
            "tempest_hat_dispatch",
            {"hat": "recon", "task": "scan the edge", "missionId": "m-1"},
        )
    )
    assert body["ok"] is True
    assert body["hat"] == "recon"
    assert body["operatorId"] == "op-1"
    assert body["result"]["data"]["accepted"] is True
    assert transport.calls == [
        ("GET", "/api/operators/prompts", None),
        ("GET", "/api/operators/list", None),
        ("POST", "/api/operators/spawn", {"archetype": "recon"}),
        (
            "POST",
            "/api/operators/op-1/task",
            {
                "taskName": "scan the edge",
                "taskDescription": "scan the edge (mission m-1)",
            },
        ),
    ]


def test_operator_task_fails_closed_and_gates_colour_entries():
    # List failure: no task POST.
    routes = _routes()
    routes[("GET", "/api/operators/list")] = (503, {"error": "down"})
    client, transport = _client(FakeTransport(routes))
    body = client.operator_task("op-1", "t", "d")
    assert body["ok"] is False and "operator_unverified" in body["error"]
    assert transport.calls == [("GET", "/api/operators/list", None)]
    # Unlisted id: no task POST.
    client, transport = _client()
    body = client.operator_task("ghost-1", "t", "d")
    assert body["ok"] is False and "operator_unverified" in body["error"]
    assert transport.calls == [("GET", "/api/operators/list", None)]
    # Colour entry under an unfamiliar field name: refused, no POST.
    routes = _routes(
        **{("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "bad-1", "customHat": "Black Specter Team"},
            {"id": "warden-01", "name": "warden-01", "archetype": "recon"},
        ]})}
    )
    routes[("POST", "/api/operators/warden-01/task")] = (200, {"accepted": True})
    client, transport = _client(FakeTransport(routes))
    assert client.operator_task("bad-1", "t", "d")["error"].startswith(
        "colour_hat_gated:"
    )
    # Innocent warden-01 (recon) is not gated by name/id substring.
    assert client.operator_task("warden-01", "t", "d")["data"]["accepted"] is True


def test_colour_team_bare_confusable_and_fail_closed_lists():
    client, transport = _client()
    # F-1: a bare colour word gates whatever the field name (or bare entry).
    for ops in ([{"archetype": "black"}], [{"teamId": "blue"}], ["black"], {"x": "white"}):
        assert client.mission_start(name="n", operators=ops)["error"].startswith(
            "colour_hat_gated:"
        ), ops
    # F-2: omega (w), Cyrillic ve (b), long-s (s) and dotless-i (i)
    # confusables cannot slip the alias gate.
    for hat in ("\u03c9raith", "\u0432lue-sentinel", "\u017fpecter",
                "sent\u0131nel", "wh\u0131te-aud\u0131tor", "\u017fentinel"):
        assert client.hat_dispatch(hat=hat, task="go")["error"].startswith(
            "colour_hat_gated:"
        ), hat
    assert transport.calls == []
    # F-1 in operators_list: a team-only colour entry is excluded.
    routes = _routes(
        **{("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "bad-1", "archetype": "black"}, {"id": "op-1"}]})}
    )
    client, _ = _client(FakeTransport(routes))
    assert client.operators_list()["data"]["operators"] == [{"id": "op-1"}]
    # F-4: an unrecognised operators_list shape is withheld, not leaked.
    for payload in ({"rows": [{"id": "bad-1", "archetype": "black"}]}, {"operators": "black"}):
        routes = _routes(**{("GET", "/api/operators/list"): (200, payload)})
        client, _ = _client(FakeTransport(routes))
        body = client.operators_list()
        assert body["ok"] is False and "bad-1" not in json.dumps(body)
    # F-3: an unverified operator_task reply must not echo the raw list.
    routes = _routes(
        **{("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "bad-1", "archetype": "black"}]})}
    )
    client, _ = _client(FakeTransport(routes))
    body = client.operator_task("ghost-1", "t", "d")
    assert body["ok"] is False and "result" not in body
    assert "bad-1" not in json.dumps(body)


def test_colour_gates_cover_variants_dict_operators_and_hat_keys():
    client, transport = _client()
    for hat in ("specterblack", "Black Specter Team", "blackspecterteam",
                "Black\u0405pecter"):
        assert client.hat_dispatch(hat=hat, task="go")["error"].startswith(
            "colour_hat_gated:"
        ), hat
    for ops in ([{"archetype": "recon", "hat": "specter-black"}],
                {"custom": "Black Specter Team"},
                [{"nested": {"kind": "blue-warden"}}]):
        assert client.mission_start(
            name="n", operators=ops
        )["error"].startswith("colour_hat_gated:")
    assert transport.calls == []
    routes = _routes()
    routes[("GET", "/api/teams/tool-grants")] = (200, {"grants": {
        "Black Specter Team": ["x"], "BLACK": ["y"], "recon": ["scan"]}})
    client, _ = _client(FakeTransport(routes))
    body = client.hats_list()
    assert body["teams"] == []
    assert body["hats"] == [{"hat": "recon", "grants": ["scan"], "hasPrompt": True}]


def test_mission_start_resolves_ids_and_colour_keys_scalars_and_parent_hats():
    routes = _routes(
        **{("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "opaque-uuid", "archetype": "black"},
            {"id": "op-1", "archetype": "recon"},
            {"black": True, "id": "keybad"},
            {"id": "flagbad", "is_black": 1},
            {"id": "scalarok", "level": 2},
        ]})}
    )
    client, transport = _client(FakeTransport(routes))
    # Opaque string id resolving to a colour entry is refused, no POST.
    body = client.mission_start(name="n", operators=["opaque-uuid"])
    assert body["error"].startswith("colour_hat_gated:")
    assert all(c[1] != "/api/mission/start" for c in transport.calls)
    transport.calls.clear()
    # Explicit dict id resolving to colour is refused.
    assert client.mission_start(
        name="n", operators=[{"id": "opaque-uuid"}]
    )["error"].startswith("colour_hat_gated:")
    # Unlisted opaque id fails closed; verified op-1 passes.
    body = client.mission_start(name="n", operators=["deadbeefdeadbeef1234"])
    assert body["ok"] is False and "operator_unverified" in body["error"]
    assert client.mission_start(name="n", operators=["op-1"])["ok"] is True
    # Colour encoded in a mapping key / bool-int flag gates; plain scalars do not.
    assert client.operators_list()["data"]["operators"] == [
        {"id": "op-1", "archetype": "recon"}, {"id": "scalarok", "level": 2}]
    # New confusables: Cyrillic pe->n, ghe/ya->r, komi de->d.
    client2, transport2 = _client()
    for hat in ("\u043fentinel", "w\u0433aith", "a\u044fbiter", "war\u0501en"):
        assert client2.hat_dispatch(hat=hat, task="go")["error"].startswith(
            "colour_hat_gated:"), hat
    assert transport2.calls == []
    # Hat with innocuous name under a colour parent team is excluded.
    routes = _routes()
    routes[("GET", "/api/teams/tool-grants")] = (200, {"grants": {
        "stealthy": ["scan"], "recon": ["scan"], "black": ["gate"]}})
    routes[("GET", "/api/operators/prompts")] = (200, {"operators": [
        {"archetype": "stealthy", "parentTeam": "black"},
        {"archetype": "recon", "team": "grey"}]})
    client3, _ = _client(FakeTransport(routes))
    assert client3.hats_list()["hats"] == [
        {"hat": "recon", "grants": ["scan"], "hasPrompt": True}]


def test_live_resolution_keys_ids_and_confusable_regressions():
    # F-1: innocuous archetype, colour-parented prompt row: no spawn.
    routes = _routes()
    routes[("GET", "/api/operators/prompts")] = (200, {"operators": [
        {"archetype": "stealthy", "parentTeam": "black"},
        {"archetype": "recon", "team": "grey"}]})
    client, transport = _client(FakeTransport(routes))
    body = client.hat_dispatch(hat="stealthy", task="go")
    assert body["error"].startswith("colour_hat_gated:")
    assert all(c[1] != "/api/operators/spawn" for c in transport.calls)
    # F-2/F-3: mapping keyed by a colour operator id, and a plain
    # archetype under an unfamiliar field, both resolve live and gate;
    # a plain archetype with no live row fails closed.
    routes = _routes(**{("GET", "/api/operators/list"): (200, {"operators": [
        {"id": "opaque-uuid", "archetype": "black"},
        {"id": "x-1", "handle": "stealthy", "parentTeam": "black"},
        {"id": "op-1", "archetype": "recon"}]})})
    routes[("GET", "/api/operators/prompts")] = (200, {"operators": [
        {"archetype": "recon"}]})
    client, transport = _client(FakeTransport(routes))
    assert client.mission_start(
        name="n", operators={"opaque-uuid": {"role": "rear"}}
    )["error"].startswith("colour_hat_gated:")
    assert client.mission_start(
        name="n", operators=["stealthy"]
    )["error"].startswith("colour_hat_gated:")
    body = client.mission_start(name="n", operators=["nosucharch"])
    assert body["ok"] is False and "operator_unverified" in body["error"]
    assert all(c[1] != "/api/mission/start" for c in transport.calls)
    # F-5: id under a custom field resolves; a name-field match must
    # not resolve a tasked id to the wrong (colour) entry.
    routes = _routes(**{("GET", "/api/operators/list"): (200, {"operators": [
        {"id": "bad-1", "name": "op-9", "customHat": "Black Specter Team"},
        {"operator_ref": "op-9", "archetype": "recon"}]})})
    routes[("POST", "/api/operators/op-9/task")] = (200, {"accepted": True})
    client, _ = _client(FakeTransport(routes))
    assert client.operator_task("op-9", "t", "d")["data"]["accepted"] is True
    # F-7: small-capital and palochka confusables gate literally.
    client, transport = _client()
    for hat in ("\u1d21raith", "b\u04cfue", "bl\u1d1ce-sentinel",
                "\u0299lack-wraith"):
        assert client.hat_dispatch(
            hat=hat, task="go")["error"].startswith("colour_hat_gated:"), hat
    assert transport.calls == []
    # F-8: a colour word in a grant list, or a shared string in a
    # colour prompt row, does not suppress innocent hats.
    routes = _routes()
    routes[("GET", "/api/teams/tool-grants")] = (200, {"grants": {
        "recon": ["black", "scan"], "scan": ["x"], "stealthy": ["scan"]}})
    routes[("GET", "/api/operators/prompts")] = (200, {"operators": [
        {"archetype": "stealthy", "parentTeam": "black", "prompt": "scan"},
        {"archetype": "recon", "team": "grey"}]})
    client, _ = _client(FakeTransport(routes))
    assert client.hats_list()["hats"] == [
        {"hat": "recon", "grants": ["black", "scan"], "hasPrompt": True},
        {"hat": "scan", "grants": ["x"], "hasPrompt": False}]


def test_colour_parented_archetypes_gate_across_tools_and_descriptors_pass():
    # F-1/F-2: a live non-colour entry whose archetype is colour-parented
    # in prompts gates in mission_start and operator_task alike.
    # F-3: hat_dispatch folds case/whitespace and fails closed on an
    # unrecognised live shape. F-4/F-5: descriptive metadata on a
    # verified id passes; a prompt-only hyphenated archetype verifies.
    routes = _routes(**{
        ("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "op-9", "archetype": "stealthy"},
            {"id": "op-1", "archetype": "recon"}]}),
        ("GET", "/api/operators/prompts"): (200, {"operators": [
            {"archetype": "stealthy", "parentTeam": "black"},
            {"archetype": "recon"},
            {"archetype": "recon-2"}]}),
    })
    routes[("POST", "/api/operators/op-9/task")] = (200, {"accepted": True})
    client, transport = _client(FakeTransport(routes))
    body = client.mission_start(name="n", operators=["stealthy"])
    assert body["error"].startswith("colour_hat_gated:")
    body = client.operator_task("op-9", "t", "d")
    assert body["error"].startswith("colour_hat_gated:")
    for hat in ("STEALTHY", "  stealthy "):
        body = client.hat_dispatch(hat=hat, task="go")
        assert body["error"].startswith("colour_hat_gated:"), hat
    assert all(c[0] != "POST" for c in transport.calls)
    assert client.operator_task("op-1", "t", "d")["data"]["accepted"] is True
    assert client.mission_start(
        name="n",
        operators=[{"id": "op-1", "role": "rear", "level": 2, "enabled": True}],
    )["ok"] is True
    assert client.mission_start(name="n", operators=["recon-2"])["ok"] is True
    routes2 = _routes(**{
        ("GET", "/api/operators/prompts"): (200, {"rows": [
            {"archetype": "stealthy", "parentTeam": "black"}]})})
    client2, transport2 = _client(FakeTransport(routes2))
    body = client2.hat_dispatch(hat="stealthy", task="go")
    assert body["error"].startswith("hat_unverified:")
    assert all(c[0] != "POST" for c in transport2.calls)


def test_uplift_f1_f2_f3_fail_closed_and_stroke_fold():
    # F2: stroke letters fold to their base letter and gate literally.
    client, transport = _client()
    for hat in ("war\u0111en", "audit\u00f8r", "wrait\u0127",
                "WAR\u0110EN"):
        assert client.hat_dispatch(hat=hat, task="go")["error"].startswith(
            "colour_hat_gated:"), hat
    assert transport.calls == []
    # F1: ok-but-empty live lists fail closed; no spawn.
    routes = _routes(
        **{("GET", "/api/operators/prompts"): (200, {"operators": []}),
           ("GET", "/api/operators/list"): (200, {"operators": []})})
    client, transport = _client(FakeTransport(routes))
    body = client.hat_dispatch(hat="recon", task="go")
    assert body["error"].startswith("hat_unverified:")
    assert all(c[1] != "/api/operators/spawn" for c in transport.calls)
    # F1: spawned id re-resolved to a colour live entry is not tasked.
    routes = _routes(**{("GET", "/api/operators/list"): (200, {"operators": [
        {"id": "op-1", "archetype": "black"}]})})
    client, transport = _client(FakeTransport(routes))
    body = client.hat_dispatch(hat="recon", task="go")
    assert body["error"].startswith("colour_hat_gated:")
    assert all(not c[1].endswith("/task") for c in transport.calls)
    # F3: prompt-only recon-2 matched/live entry is prompts-cross-checked.
    routes = _routes(**{
        ("GET", "/api/operators/list"): (200, {"operators": [
            {"id": "recon-2"}]}),
        ("GET", "/api/operators/prompts"): (200, {"operators": [
            {"archetype": "recon-2", "parentTeam": "black"}]})})
    client, transport = _client(FakeTransport(routes))
    body = client.mission_start(name="n", operators=["recon-2"])
    assert body["error"].startswith("colour_hat_gated:")
    assert all(c[1] != "/api/mission/start" for c in transport.calls)


def test_hat_dispatch_gates_colour_hats_until_the_purple_slice():
    client, transport = _client()
    for hat in (
        "specter",
        "wraith",
        "sentinel",
        "warden",
        "arbiter",
        "auditor",
        "Specter",
        "black-specter",
        "black-wraith",
        "blue-sentinel",
        "blue-warden",
        "white-arbiter",
        "white-auditor",
        "black_specter",
        "BlackSpecter",
        " blue.sentinel ",
    ):
        body = client.hat_dispatch(hat=hat, task="go")
        assert body["ok"] is False
        assert body["hat"] == hat
        assert body["error"].startswith("colour_hat_gated:")
    assert transport.calls == []


def test_hat_dispatch_truncates_task_name_and_skips_the_mission_note():
    client, transport = _client()
    log = ApprovalLog()
    log.approve("tempest_hat_dispatch", "tester")
    registry = ToolRegistry(approval_log=log)
    register_redteam_tools(registry, client)
    body = json.loads(
        registry.dispatch("tempest_hat_dispatch", {"hat": "recon", "task": "x" * 200})
    )
    assert body["ok"] is True
    assert transport.calls[1][2] == {
        "taskName": "x" * 120,
        "taskDescription": "x" * 200,
    }


def test_hat_dispatch_reports_a_spawn_failure_without_tasking():
    routes = _routes()
    routes[("POST", "/api/operators/spawn")] = (500, {"error": "unknown hat"})
    transports = (
        FakeTransport(routes),
        FakeTransport(_routes(), error=TimeoutError("slow")),
        FakeTransport(_routes(), error=ConnectionRefusedError("refused")),
    )
    for transport in transports:
        client, _ = _client(transport)
        log = ApprovalLog()
        log.approve("tempest_hat_dispatch", "tester")
        registry = ToolRegistry(approval_log=log)
        register_redteam_tools(registry, client)
        arguments = {"hat": "ghost", "task": "go"}
        call = ToolCall("tempest_hat_dispatch", arguments, None)
        payload, outcome = run_tool_call(
            (),
            call,
            functools.partial(registry.dispatch, "tempest_hat_dispatch", arguments),
        )
        body = json.loads(payload)
        assert body["ok"] is False
        assert outcome.is_error is True
        if transport.error is not None:
            # Live-list verification fails closed before any spawn.
            assert body["stage"] == "dispatch"
            assert body["error"].startswith("hat_unverified:")
            assert transport.calls == [
                ("GET", "/api/operators/prompts", None)]
        else:
            assert body["stage"] == "spawn"
            assert body["error"].startswith("spawn_failed:")
            assert body["result"]["ok"] is False
            assert transport.calls[2:] == [
                ("POST", "/api/operators/spawn", {"archetype": "ghost"})
            ]
    bare = client.hat_dispatch(task="go")
    assert bare == {"ok": False, "error": "hat required"}
    assert client.hat_dispatch(hat="recon") == {"ok": False, "error": "task required"}


def test_hat_dispatch_reports_a_spawn_without_an_operator_id():
    routes = _routes()
    routes[("POST", "/api/operators/spawn")] = (200, {})
    client, transport = _client(FakeTransport(routes))
    body = client.hat_dispatch(hat="recon", task="go")
    assert body == {
        "tool": "tempest_hat_dispatch",
        "ok": False,
        "stage": "spawn",
        "error": "spawn answered without an operator id",
        "result": {"ok": True, "status": 200, "data": {}},
    }
    assert len(transport.calls) == 3


class _TaskStageTimeout(FakeTransport):
    """Answers the spawn, then times out on the operator task request."""

    def __call__(self, base_url, method, path, payload, headers, timeout):
        if path.endswith("/task"):
            self.calls.append((method, path, payload))
            raise TimeoutError("slow")
        return super().__call__(base_url, method, path, payload, headers, timeout)


def test_hat_dispatch_surfaces_a_task_failure_after_a_successful_spawn():
    http_routes = _routes()
    http_routes[("POST", "/api/operators/op-1/task")] = (502, {"error": "busy"})
    for transport in (FakeTransport(http_routes), _TaskStageTimeout(_routes())):
        client, _ = _client(transport)
        log = ApprovalLog()
        log.approve("tempest_hat_dispatch", "tester")
        registry = ToolRegistry(approval_log=log)
        register_redteam_tools(registry, client)
        arguments = {"hat": "recon", "task": "scan the edge"}
        call = ToolCall("tempest_hat_dispatch", arguments, None)
        payload, outcome = run_tool_call(
            (),
            call,
            functools.partial(registry.dispatch, "tempest_hat_dispatch", arguments),
        )
        body = json.loads(payload)
        assert body["ok"] is False
        assert body["stage"] == "task"
        assert body["error"].startswith("task_failed:")
        assert body["operatorId"] == "op-1"
        assert body["result"]["ok"] is False
        assert outcome.is_error is True
        assert [path for _, path, _ in transport.calls] == [
            "/api/operators/prompts",
            "/api/operators/list",
            "/api/operators/spawn",
            "/api/operators/op-1/task",
        ]


def test_non_loopback_gateway_is_refused_without_a_bearer():
    transport = FakeTransport(_routes())
    client = RedteamClient(
        RedteamContext(gateway_url="http://10.9.8.7:3333", request=transport)
    )
    registry = _registry(client)
    row = json.loads(registry.dispatch("tempest_status", {}))
    assert row["error"].startswith("non_loopback_refused:")
    assert "bearer" in row["error"]
    assert transport.calls == []
    bare = client.mission_stop()
    assert bare["error"].startswith("non_loopback_refused:")
    assert "T3MP3ST_BEARER_TOKEN" in bare["error"]


def test_non_loopback_gateway_with_a_bearer_is_allowed():
    client, transport = _client(
        FakeTransport(_routes()),
        gateway_url="http://10.9.8.7:3333",
        bearer_token="tok",
    )
    body = client.operators_list()
    assert body["ok"] is True
    assert transport.bases == ["http://10.9.8.7:3333"]


def test_bearer_is_sent_as_an_authorization_header_when_set():
    client, transport = _client(bearer_token="sekrit")
    registry = _registry(client)
    json.loads(registry.dispatch("tempest_operators_list", {}))
    assert transport.header_lines == [{"Authorization": "Bearer sekrit"}]
    plain_client, plain_transport = _client()
    json.loads(_registry(plain_client).dispatch("tempest_operators_list", {}))
    assert plain_transport.header_lines == [{}]


def test_unreachable_gateway_degrades_to_an_error_row():
    client, transport = _client(
        FakeTransport(_routes(), error=ConnectionRefusedError("refused"))
    )
    registry = _registry(client)
    row = json.loads(registry.dispatch("tempest_operators_list", {}))
    assert row["error"].startswith("gateway_unreachable:")
    assert "127.0.0.1:3333" in row["error"]
    transport.calls.clear()
    composed = json.loads(registry.dispatch("tempest_status", {}))
    assert composed["mission"]["error"].startswith("gateway_unreachable:")
    assert composed["llm"]["error"].startswith("gateway_unreachable:")
    slow_client, _ = _client(FakeTransport(_routes(), error=TimeoutError("slow")))
    slow = slow_client.providers()
    assert slow["llm"]["error"].startswith("gateway_unreachable:")


def test_resolve_bearer_token_env_wins_over_the_file(tmp_path):
    token_file = tmp_path / "token"
    token_file.write_text("file-token\n", encoding="utf-8")

    def read_text(path: str) -> str:
        if path != str(token_file):
            raise OSError(f"no such file: {path}")
        return token_file.read_text(encoding="utf-8")

    assert (
        resolve_bearer_token(
            {
                "T3MP3ST_BEARER_TOKEN": " from-env ",
                "T3MP3ST_BEARER_TOKEN_FILE": "/nope",
            },
            read_text,
        )
        == "from-env"
    )
    assert (
        resolve_bearer_token({"T3MP3ST_BEARER_TOKEN_FILE": str(token_file)}, read_text)
        == "file-token"
    )
    assert resolve_bearer_token({"T3MP3ST_BEARER_TOKEN_FILE": "/nope"}, read_text) == ""
    assert resolve_bearer_token({}, read_text, str(token_file)) == "file-token"
    assert resolve_bearer_token({}, read_text) == ""


def test_redteam_disabled_by_default_and_enabled_by_env(monkeypatch):
    monkeypatch.delenv("OMEGA_PRIME_REDTEAM_ENABLED", raising=False)
    monkeypatch.delenv("OMEGA_PRIME_REDTEAM_GATEWAY_URL", raising=False)
    config = load_config()
    assert redteam_enabled(config) is False
    assert config["redteam"] == {
        "enabled": False,
        "gateway_url": "http://127.0.0.1:3333",
        "bearer_token_file": "",
        "kill": False,
        "roe_required": True,
        "roe_file": "",
        "roe_files": [],
        "roe_key": "",
        "roe_key_file": "",
        "reports_dir": "",
        "coverage_alert_threshold": 80.0,
        "auto_pin_bump": False,
        "findings_sync": {
            "enabled": False,
            "repo": "",
            "labels": {},
            "tracker": "github",
            "linear_team_id": "",
            "slack_webhook_url": "",
            "teams_webhook_url": "",
        },
    }
    monkeypatch.setenv("OMEGA_PRIME_REDTEAM_ENABLED", "1")
    monkeypatch.setenv("OMEGA_PRIME_REDTEAM_GATEWAY_URL", "http://127.0.0.1:4444")
    config = load_config()
    assert redteam_enabled(config) is True
    assert config["redteam"]["gateway_url"] == "http://127.0.0.1:4444"


def test_redteam_roe_files_replace_legacy_single_file(monkeypatch, tmp_path):
    """H7 config: roe_files wins when set; roe_file is the fallback."""
    from omega_prime.config import redteam_roe_files

    for var in ("OMEGA_PRIME_REDTEAM_ROE_FILE", "OMEGA_PRIME_REDTEAM_ROE_FILES"):
        monkeypatch.delenv(var, raising=False)
    assert redteam_roe_files(load_config()) == []
    assert redteam_roe_files(load_config(tmp_path)) == []

    (tmp_path / "omega-prime.json").write_text(
        json.dumps({"redteam": {"roe_file": "/etc/roe.json"}}), encoding="utf-8"
    )
    assert redteam_roe_files(load_config(tmp_path)) == ["/etc/roe.json"]

    (tmp_path / "omega-prime.json").write_text(
        json.dumps(
            {
                "redteam": {
                    "roe_file": "/etc/roe.json",
                    "roe_files": ["/etc/roe-a.json", "/etc/roe-b.json"],
                }
            }
        ),
        encoding="utf-8",
    )
    assert redteam_roe_files(load_config(tmp_path)) == [
        "/etc/roe-a.json",
        "/etc/roe-b.json",
    ]

    monkeypatch.setenv(
        "OMEGA_PRIME_REDTEAM_ROE_FILES", " /etc/env-a.json ,, /etc/env-b.json "
    )
    assert redteam_roe_files(load_config(tmp_path)) == [
        "/etc/env-a.json",
        "/etc/env-b.json",
    ]
