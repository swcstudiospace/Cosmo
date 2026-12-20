"""W2: substrate bridge client over a fake connector-helper runner.

No network and no real helper: the runner captures argv and returns the
MCP ``tools/call`` result JSON the real helper prints.
"""

from __future__ import annotations

import json

import pytest

from omega_prime.memory.backends import resolve_memory_backends
from omega_prime.memory.recall import recall_memory
from omega_prime.memory.store import MemoryStore
from omega_prime.substrate.bridge import (
    MEDIATED_BANK_LABEL,
    MEDIATED_PROVENANCE,
    SubstrateBridgeClient,
    SubstrateHindsightRecall,
)
from omega_prime.substrate.client import (
    SubstrateNotConfiguredError,
    SubstrateProtocolError,
    SubstrateToolError,
    SubstrateUnreachableError,
)
from omega_prime.tools.infra import InfraClient, InfraContext


def _result(payload, *, is_error=False):
    text = payload if isinstance(payload, str) else json.dumps(payload)
    return {"content": [{"type": "text", "text": text}], "isError": is_error}


class FakeRunner:
    def __init__(self, responses):
        self.responses = responses  # name -> result dict | callable(args)->result
        self.calls = []

    def __call__(self, argv, timeout):
        self.calls.append(argv)
        if argv[2] == "list-tools":
            return {
                "exit_code": 0,
                "stdout": json.dumps({"count": 95, "tools": []}),
                "stderr": "",
            }
        assert argv[2] == "call-tool"
        name = argv[argv.index("--name") + 1]
        arguments = json.loads(argv[argv.index("--arguments") + 1])
        response = self.responses[name]
        if callable(response):
            response = response(arguments)
        return {"exit_code": 0, "stdout": json.dumps(response), "stderr": ""}

    def args_for(self, name):
        for argv in self.calls:
            if "--name" in argv and argv[argv.index("--name") + 1] == name:
                return json.loads(argv[argv.index("--arguments") + 1])
        raise AssertionError(f"no call for {name}")


def _client(tmp_path, responses):
    helper = tmp_path / "substrate-mcp.py"
    helper.write_text("# fake helper\n", encoding="utf-8")
    runner = FakeRunner(responses)
    return SubstrateBridgeClient(helper, run=runner), runner


def test_docs_and_memory_search_pairings(tmp_path):
    client, runner = _client(
        tmp_path,
        {
            "docs_search": _result(
                {"ok": True, "body": {"code": 0, "data": {"chunks": []}}}
            ),
            "memory_search": _result(
                {"entries": [{"text": "hit", "source_event": "evt_1"}]}
            ),
        },
    )
    assert client.docs_search("how?")["ok"] is True
    assert runner.args_for("docs_search") == {"question": "how?"}
    entries = client.memory_search("q", "scope-a", 3, repo="repo-a")
    assert entries == [{"text": "hit", "source_event": "evt_1"}]
    assert runner.args_for("memory_search") == {
        "query": "q",
        "scope": "scope-a",
        "limit": 3,
        "repo": "repo-a",
    }


def test_memory_write_and_graph_pairings(tmp_path):
    client, runner = _client(
        tmp_path,
        {
            "memory_write": _result({"status": "accepted"}),
            "graph_claim": _result({"lease_id": "lease-1"}),
            "graph_release": _result("released"),
            "graph_complete": _result("completed"),
            "graph_heartbeat": _result({"expires": "soon"}),
            "graph_register": _result({"graph_id": "g1"}),
        },
    )
    out = client.memory_write("scope-a", "fact", "text", idempotency_key="k1")
    assert out == {"status": "accepted"}
    assert runner.args_for("memory_write") == {
        "scope": "scope-a",
        "kind": "fact",
        "text": "text",
        "idempotency_key": "k1",
    }
    assert client.graph_claim("g", "n", "sess", 60) == {"lease_id": "lease-1"}
    assert runner.args_for("graph_claim")["surface"] == "grok-bot"
    assert client.graph_release("g", "n", "lease-1") == "released"
    assert client.graph_complete("g", "n", "lease-1") == "completed"
    assert client.graph_heartbeat("g", "n", "lease-1") == {"expires": "soon"}
    assert client.call_tool("graph_register", {"graph_id": "g1"}) == {
        "content": {"graph_id": "g1"}
    }
    assert client.call_tool("graph_release", {"graph_id": "g"}) == {
        "content": "released"
    }


def test_health_and_infra_health_checks(tmp_path):
    client, _runner = _client(
        tmp_path,
        {
            "warehouse_status": _result({"warehouses": []}),
            "migration_health": _result({"migrations": "ok"}),
        },
    )
    assert client.health() == {
        "ok": True,
        "bridge": "substrate-connector",
        "tools": 95,
    }
    infra = InfraClient(
        InfraContext(
            health={
                "substrate_bridge": lambda: client.health(),
                "warehouse_status": lambda: {
                    "ok": True,
                    "status": client.warehouse_status(),
                },
                "migration_health": lambda: {
                    "ok": True,
                    "health": client.migration_health(),
                },
            }
        )
    )
    health = infra.db_health()
    assert health["summary"] == {
        "substrate_bridge": "ok",
        "warehouse_status": "ok",
        "migration_health": "ok",
    }
    assert health["checks"]["migration_health"]["health"] == {"migrations": "ok"}


def test_events_query_structured_filters_and_since_ignored(tmp_path):
    client, runner = _client(
        tmp_path, {"events_query": _result({"events": [{"id": "evt_1"}]})}
    )
    result = client.events_query(
        limit=7, surface="muse", kind="note", session_id="s1", since="2026-01-01"
    )
    assert result == {"events": [{"id": "evt_1"}]}
    # `since` is ignored by the backend and never forwarded.
    assert runner.args_for("events_query") == {
        "limit": 7,
        "surface": "muse",
        "kind": "note",
        "session_id": "s1",
    }


def test_bridge_error_mapping(tmp_path):
    missing = SubstrateBridgeClient(tmp_path / "nope.py", run=FakeRunner({}))
    with pytest.raises(SubstrateNotConfiguredError):
        missing.docs_search("q")

    helper = tmp_path / "substrate-mcp.py"
    helper.write_text("# fake\n", encoding="utf-8")

    def dead(argv, timeout):
        return {"exit_code": 1, "stdout": "", "stderr": "boom"}

    with pytest.raises(SubstrateUnreachableError):
        SubstrateBridgeClient(helper, run=dead).docs_search("q")

    client, _ = _client(tmp_path, {"docs_search": _result("x", is_error=True)})
    with pytest.raises(SubstrateToolError):
        client.docs_search("q")

    client, _ = _client(tmp_path, {"docs_search": {"no_content": True}})
    with pytest.raises(SubstrateProtocolError):
        client.docs_search("q")


def test_memory_recall_provenance_adaptation(tmp_path):
    client, runner = _client(
        tmp_path,
        {
            "memory_recall": _result(
                {
                    "results": [
                        {"text": "banked fact", "bank": "sub-claude-code"},
                        {"text": "unattributed fact"},
                    ],
                    "degraded": False,
                }
            )
        },
    )
    adapter = SubstrateHindsightRecall(client)
    assert adapter.bank == MEDIATED_BANK_LABEL
    hits = adapter.recall("fact", limit=5)
    assert runner.args_for("memory_recall") == {"query": "fact", "limit": 5}
    assert hits[0]["bank"] == "sub-claude-code"
    assert hits[1]["bank"] == MEDIATED_BANK_LABEL
    for hit in hits:
        assert hit["provenance"] == MEDIATED_PROVENANCE
        assert "ultrathink" in hit["provenance"]  # named as NOT this bank


def test_recall_memory_hindsight_leg_provenance(tmp_path):
    client, _ = _client(
        tmp_path,
        {
            "memory_recall": _result(
                {"results": [{"text": "mediated fact", "bank": "sub-claude-code"}]}
            )
        },
    )
    store = MemoryStore(tmp_path / "memory")
    backends = resolve_memory_backends(
        local_store=store,
        hindsight=SubstrateHindsightRecall(client),
        scope="default",
        environ={},
    )
    result = recall_memory(backends, "mediated", scope="default", repo=None, limit=5)
    assert result["backends"]["hindsight"] == {
        "state": "answered",
        "attempted": True,
    }
    assert len(result["results"]) == 1
    source = result["results"][0]["sources"][0]
    assert source["backend"] == "hindsight"
    assert source["bank"] == "sub-claude-code"
    assert source["provenance"] == MEDIATED_PROVENANCE


def test_from_env_requires_injection(tmp_path):
    # No injection -> no bridge, even if a helper exists on this machine:
    # an uninjected environment never silently gains a backend.
    assert SubstrateBridgeClient.from_env({}) is None
    helper = tmp_path / "substrate-mcp.py"
    helper.write_text("# fake\n", encoding="utf-8")
    client = SubstrateBridgeClient.from_env({"SUBSTRATE_BRIDGE_HELPER": str(helper)})
    assert client is not None and client.helper_path == helper
    assert (
        SubstrateBridgeClient.from_env(
            {"SUBSTRATE_BRIDGE_HELPER": str(tmp_path / "missing.py")}
        )
        is None
    )
