"""Wave 2 substrate leverage tools: envelope, verdicts, degraded rule.

All coverage runs against a fake client that records calls, so the
no-retry / no-cache behaviour is asserted by call count. Payload shapes
mirror the Wave 1 census evidence (fabric_status, warehouse_status,
memory_search degraded recall, docs_lightrag_query served-empty).
"""

from __future__ import annotations

import pytest

from omega_prime.substrate.client import (
    SubstrateNotConfiguredError,
    SubstrateProtocolError,
    SubstrateToolError,
    SubstrateUnauthorizedError,
    SubstrateUnreachableError,
)
from omega_prime.tools.substrate_leverage import (
    SUBSTRATE_LEVERAGE_TOOL_NAMES,
    leverage_corpus,
    leverage_fabric_status,
    leverage_memory,
    leverage_warehouse,
    register_substrate_leverage_tools,
)

LOCAL_PLANE_NAMES = ("local-databend", "local-nats-jetstream")
SUBSTRATE_INSTANCES = {
    "substrate-solana-devnet",
    "substrate-databend",
    "substrate-timescaledb",
    "substrate-greptimedb",
    "substrate-dragonflydb",
    "substrate-anda",
    "substrate-hindsight",
    "substrate-lightrag",
}


class FakeClient:
    """Scripted leverage client: one outcome per method, calls recorded."""

    def __init__(self, outcomes: dict | None = None) -> None:
        self._outcomes = outcomes or {}
        self.calls: list[tuple] = []

    def _run(self, name: str, *args, **kwargs):
        self.calls.append((name, args, kwargs))
        outcome = self._outcomes.get(name)
        if isinstance(outcome, Exception):
            raise outcome
        return outcome

    def memory_search_result(self, query, scope=None, limit=None, repo=None):
        return self._run("memory_search_result", query)

    def memory_brief(self, repo=None, branch=None, graph_id=None):
        return self._run("memory_brief", repo)

    def docs_lightrag_query(self, question):
        return self._run("docs_lightrag_query", question)

    def docs_rag_state(self):
        return self._run("docs_rag_state")

    def warehouse_status(self):
        return self._run("warehouse_status")

    def warehouse_search(self, query):
        return self._run("warehouse_search", query)

    def warehouse_coverage(self):
        return self._run("warehouse_coverage")

    def fabric_status(self):
        return self._run("fabric_status")

    def count(self, name: str) -> int:
        return sum(1 for call in self.calls if call[0] == name)


def _assert_envelope(envelope: dict, surface: str) -> None:
    assert set(envelope) == {"status", "data", "error", "degraded", "provenance"}
    assert envelope["status"] in (
        "reachable-and-answering",
        "reachable-but-empty",
        "unreachable",
        "not_configured",
        "unknown",
    )
    assert set(envelope["degraded"]) == {"active", "reason", "source_field"}
    provenance = envelope["provenance"]
    assert set(provenance) == {
        "resource",
        "instance",
        "surface",
        "timestamp",
        "freshness",
        "state",
    }
    assert provenance["resource"] == provenance["instance"]
    assert provenance["instance"] in SUBSTRATE_INSTANCES
    assert provenance["instance"] not in LOCAL_PLANE_NAMES
    assert provenance["surface"] == surface
    assert provenance["freshness"] in ("live", "mirror", "stale")
    assert provenance["timestamp"]
    if envelope["status"] != "reachable-and-answering":
        assert envelope["data"] is None


# ---------------------------------------------------------------------------
# Verdict <-> error mapping for all five verdicts (architecture section 5)
# ---------------------------------------------------------------------------


def test_not_configured_verdict() -> None:
    client = FakeClient(
        {"warehouse_status": SubstrateNotConfiguredError("gateway is not configured")}
    )
    envelope = leverage_warehouse(client)
    _assert_envelope(envelope, "warehouse_status")
    assert envelope["status"] == "not_configured"
    assert envelope["error"].startswith("not_configured: ")
    assert client.count("warehouse_status") == 1


def test_unreachable_verdict() -> None:
    client = FakeClient(
        {"docs_lightrag_query": SubstrateUnreachableError("substrate transport failed")}
    )
    envelope = leverage_corpus(client, "Omega Prime")
    _assert_envelope(envelope, "docs_lightrag_query")
    assert envelope["status"] == "unreachable"
    assert envelope["error"].startswith("unreachable: ")


@pytest.mark.parametrize(
    "exc,prefix",
    [
        (
            SubstrateUnauthorizedError("substrate authentication failed"),
            "unauthorized: ",
        ),
        (SubstrateProtocolError("substrate returned HTTP 500"), "protocol_error: "),
        (SubstrateToolError("substrate tool reported an error"), "tool_error: "),
    ],
)
def test_unknown_verdicts_from_client_errors(exc, prefix) -> None:
    client = FakeClient({"memory_search_result": exc})
    envelope = leverage_memory(client, "Omega Prime")
    _assert_envelope(envelope, "memory_search")
    assert envelope["status"] == "unknown"
    assert envelope["error"].startswith(prefix)
    assert envelope["degraded"]["active"] is False


def test_reachable_and_answering_memory() -> None:
    client = FakeClient(
        {
            "memory_search_result": {
                "entries": [{"id": "m1", "text": "a memory", "score": 0.9}],
                "degraded": False,
            }
        }
    )
    envelope = leverage_memory(client, "Omega Prime")
    _assert_envelope(envelope, "memory_search")
    assert envelope["status"] == "reachable-and-answering"
    assert envelope["data"]["entries"][0]["text"] == "a memory"
    assert envelope["error"] is None
    assert envelope["degraded"] == {
        "active": False,
        "reason": None,
        "source_field": None,
    }
    assert envelope["provenance"]["freshness"] == "live"
    assert client.count("memory_brief") == 0


def test_reachable_but_empty_lightrag() -> None:
    # Census 06b: served query, placeholder chunk, graph 0 / 0, no marker.
    client = FakeClient(
        {
            "docs_lightrag_query": {
                "backend": "lightrag",
                "chunks": [
                    {
                        "content": "No relevant context found for the query.",
                        "title": "doc",
                        "sourceUrl": "lightrag:unrecorded",
                        "score": 0,
                    }
                ],
                "graph": {"entities": 0, "relations": 0},
                "state": {
                    "state": "IDLE",
                    "updatedAt": "2026-12-19T23:04:41.354Z",
                    "lastReason": "lightrag_query:served",
                },
            }
        }
    )
    envelope = leverage_corpus(client, "Omega Prime")
    _assert_envelope(envelope, "docs_lightrag_query")
    assert envelope["status"] == "reachable-but-empty"
    assert envelope["data"] is None
    assert envelope["error"] is None
    assert envelope["provenance"]["state"] == "IDLE"
    assert envelope["provenance"]["timestamp"] == "2026-12-19T23:04:41.354Z"
    assert client.count("docs_rag_state") == 0


def test_reachable_but_empty_warehouse_search() -> None:
    client = FakeClient(
        {"warehouse_search": {"state": "ok", "query": "solana anchor", "hits": []}}
    )
    envelope = leverage_warehouse(client, action="search", query="solana anchor")
    _assert_envelope(envelope, "warehouse_search")
    assert envelope["status"] == "reachable-but-empty"
    assert envelope["data"] is None
    assert envelope["provenance"]["freshness"] == "mirror"
    assert envelope["provenance"]["instance"] == "substrate-databend"


def test_warehouse_status_answering_is_mirror() -> None:
    client = FakeClient(
        {
            "warehouse_status": {
                "state": "ok",
                "configured": True,
                "database": "substrate_warehouse",
                "version": "Databend Query v1.2.881",
                "latencyMs": 193,
                "tables": [
                    {
                        "table": "wh_sync_runs",
                        "rows": 220,
                        "newestIngestedAt": "2026-12-19 23:02:15.547000",
                    }
                ],
            }
        }
    )
    envelope = leverage_warehouse(client)
    _assert_envelope(envelope, "warehouse_status")
    assert envelope["status"] == "reachable-and-answering"
    assert envelope["data"]["database"] == "substrate_warehouse"
    assert envelope["data"]["total_rows"] == 220
    assert envelope["provenance"]["freshness"] == "mirror"
    assert envelope["provenance"]["timestamp"] == "2026-12-19T23:02:15.547000Z"
    assert envelope["provenance"]["state"] == "ok"


# ---------------------------------------------------------------------------
# The degraded rule (architecture section 4)
# ---------------------------------------------------------------------------


def test_degraded_empty_is_never_reachable_but_empty() -> None:
    # Census 05: entries [], degraded true, recall-timeout reason; the
    # sibling brief path does not answer either.
    client = FakeClient(
        {
            "memory_search_result": {
                "entries": [],
                "derived": [
                    {
                        "bank": "lightrag",
                        "text": "No relevant context found",
                        "score": 0,
                    }
                ],
                "degraded": True,
                "reason": "recall-timeout: sub-claude-code: budget exceeded",
            },
            "memory_brief": {"text": ""},
        }
    )
    envelope = leverage_memory(client, "Omega Prime")
    _assert_envelope(envelope, "memory_search")
    assert envelope["status"] == "unknown"
    assert envelope["status"] != "reachable-but-empty"
    assert envelope["data"] is None
    assert envelope["error"] is None
    assert envelope["degraded"] == {
        "active": True,
        "reason": "recall-timeout: sub-claude-code: budget exceeded",
        "source_field": "degraded",
    }


def test_sibling_path_answering_still_carries_degraded_block() -> None:
    client = FakeClient(
        {
            "memory_search_result": {
                "entries": [],
                "degraded": True,
                "reason": "recall-timeout: sub-claude-code: budget exceeded",
            },
            "memory_brief": {"text": "## Substrate brief\ncurrent content"},
        }
    )
    envelope = leverage_memory(client, "Omega Prime", repo="o/n")
    _assert_envelope(envelope, "memory_brief")
    assert envelope["status"] == "reachable-and-answering"
    assert envelope["data"]["brief"].startswith("## Substrate brief")
    assert envelope["degraded"]["active"] is True
    assert envelope["degraded"]["reason"] == (
        "recall-timeout: sub-claude-code: budget exceeded"
    )
    assert envelope["degraded"]["source_field"] == "memory_search.degraded"
    assert client.count("memory_search_result") == 1
    assert client.count("memory_brief") == 1


def test_degraded_marker_without_reason_still_active() -> None:
    client = FakeClient(
        {
            "warehouse_status": {
                "state": "ok",
                "configured": True,
                "database": "substrate_warehouse",
                "tables": [],
                "unavailable": ["index: schema_migrations could not be read"],
            }
        }
    )
    envelope = leverage_warehouse(client)
    assert envelope["status"] == "unknown"
    assert envelope["data"] is None
    assert envelope["degraded"]["active"] is True
    assert envelope["degraded"]["source_field"] == "unavailable"
    assert "schema_migrations" in envelope["degraded"]["reason"]


def test_warehouse_nested_unavailable_in_table_entry_is_degraded() -> None:
    # Wave 4 verification case (c2) / defect D2: the migration_health
    # unavailable marker (evidence 13/30) nested inside a warehouse
    # table entry must still trip the degraded rule; the fail-soft
    # table data is not presented as answering data.
    client = FakeClient(
        {
            "warehouse_status": {
                "state": "ok",
                "configured": True,
                "database": "substrate_warehouse",
                "tables": [
                    {
                        "table": "wh_sync_runs",
                        "rows": 220,
                        "newestIngestedAt": "2026-12-19 23:02:15.547000",
                        "unavailable": [
                            "index: schema_migrations could not be read"
                        ],
                    }
                ],
            }
        }
    )
    envelope = leverage_warehouse(client)
    _assert_envelope(envelope, "warehouse_status")
    assert envelope["status"] == "unknown"
    assert envelope["data"] is None
    assert envelope["error"] is None
    assert envelope["degraded"] == {
        "active": True,
        "reason": "index: schema_migrations could not be read",
        "source_field": "tables[].unavailable",
    }
    assert envelope["provenance"]["state"] == "ok"
    assert envelope["provenance"]["freshness"] == "mirror"


def test_warehouse_empty_unavailable_list_in_table_entry_is_not_a_marker() -> None:
    # Control: an empty unavailable list is the field present but
    # carrying no marker (the migration_health shape with nothing
    # unreadable); it must not trip the degraded rule.
    client = FakeClient(
        {
            "warehouse_status": {
                "state": "ok",
                "configured": True,
                "database": "substrate_warehouse",
                "tables": [
                    {
                        "table": "wh_sync_runs",
                        "rows": 220,
                        "newestIngestedAt": "2026-12-19 23:02:15.547000",
                        "unavailable": [],
                    }
                ],
            }
        }
    )
    envelope = leverage_warehouse(client)
    _assert_envelope(envelope, "warehouse_status")
    assert envelope["status"] == "reachable-and-answering"
    assert envelope["degraded"] == {
        "active": False,
        "reason": None,
        "source_field": None,
    }
    assert envelope["data"]["tables"][0]["table"] == "wh_sync_runs"


# ---------------------------------------------------------------------------
# Fabric status: one envelope per resource, health-level depth
# ---------------------------------------------------------------------------

_FABRIC_PAYLOAD = {
    "checkedAt": "2026-12-19T23:05:07.263Z",
    "resources": [
        {
            "resource": "dragonfly",
            "state": "ok",
            "source": "health().dragonflyReadiness",
            "checkedAt": "2026-12-19T23:05:07.263Z",
        },
        {
            "resource": "timescaledb-index",
            "state": "ok",
            "source": "health().index",
            "checkedAt": "2026-12-19T23:05:07.263Z",
        },
        {
            "resource": "greptime",
            "state": "ok",
            "source": "health().greptime",
            "checkedAt": "2026-12-19T23:05:07.263Z",
        },
        {
            "resource": "anda",
            "state": "ok",
            "source": "probe().anda",
            "checkedAt": "2026-12-19T23:05:07.263Z",
            "detail": {
                "version": "0.14.2",
                "lifecycle": "ready",
                "operations": {"success": 131, "degraded": 0},
            },
        },
        {
            "resource": "tei",
            "state": "unavailable",
            "source": "probe().tei: timeout",
            "checkedAt": "2026-12-19T23:05:07.263Z",
        },
    ],
}


def test_fabric_status_one_envelope_per_leverage_resource() -> None:
    client = FakeClient({"fabric_status": _FABRIC_PAYLOAD})
    envelopes = leverage_fabric_status(client)
    instances = [envelope["provenance"]["instance"] for envelope in envelopes]
    # tei is not one of the eight leverage resources: no envelope for it.
    # The four reported resources come first, in payload order; the
    # three known resources the payload omits (lightrag, hindsight,
    # databend) follow as absence envelopes (defect D1).
    assert instances == [
        "substrate-dragonflydb",
        "substrate-timescaledb",
        "substrate-greptimedb",
        "substrate-anda",
        "substrate-lightrag",
        "substrate-hindsight",
        "substrate-databend",
    ]
    for envelope in envelopes[:4]:
        _assert_envelope(envelope, "fabric_status")
        assert envelope["status"] == "reachable-and-answering"
        assert envelope["provenance"]["state"] == "ok"
        assert envelope["provenance"]["timestamp"] == "2026-12-19T23:05:07.263Z"
    for envelope in envelopes[4:]:
        _assert_envelope(envelope, "fabric_status")
        assert envelope["status"] == "unknown"
        assert envelope["data"] is None
    assert client.count("fabric_status") == 1


def test_fabric_unavailable_probe_is_unknown_and_degraded() -> None:
    payload = {
        "checkedAt": "2026-12-19T23:05:07.263Z",
        "resources": [
            {
                "resource": "greptime",
                "state": "unavailable",
                "source": "probe().greptime: timeout",
                "checkedAt": "2026-12-19T23:05:07.263Z",
            },
            {
                "resource": "databend",
                "state": "ok",
                "source": "probe().databend",
                "checkedAt": "2026-12-19T23:05:07.263Z",
            },
        ],
    }
    client = FakeClient({"fabric_status": payload})
    envelopes = leverage_fabric_status(client)
    by_instance = {e["provenance"]["instance"]: e for e in envelopes}
    greptime = by_instance["substrate-greptimedb"]
    databend = by_instance["substrate-databend"]
    assert greptime["status"] == "unknown"
    assert greptime["data"] is None
    assert greptime["degraded"]["active"] is True
    assert greptime["degraded"]["source_field"] == "state"
    assert greptime["provenance"]["state"] == "unavailable"
    # Sibling envelopes are unaffected by one resource's degradation.
    assert databend["status"] == "reachable-and-answering"
    assert databend["degraded"]["active"] is False


# Full fabric payload shaped from evidence 24 (2026-12-20 probe): all
# seven leverage resources present and ok, plus the non-leverage tei.
_FABRIC_FULL_PAYLOAD = {
    "checkedAt": "2026-12-20T00:36:13.746Z",
    "resources": [
        {
            "resource": "dragonfly",
            "state": "ok",
            "source": "health().dragonflyReadiness",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "timescaledb-index",
            "state": "ok",
            "source": "health().index",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "greptime",
            "state": "ok",
            "source": "health().greptime",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "lightrag",
            "state": "ok",
            "source": "health().planes.lightrag",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "hindsight",
            "state": "ok",
            "source": "health().planes.hindsight",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "anda",
            "state": "ok",
            "source": "probe().anda",
            "checkedAt": "2026-12-20T00:36:13.746Z",
            "detail": {
                "version": "0.14.2",
                "lifecycle": "ready",
                "operations": {"success": 134, "degraded": 0},
            },
        },
        {
            "resource": "tei",
            "state": "unavailable",
            "source": "probe().tei: timeout",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
        {
            "resource": "databend",
            "state": "ok",
            "source": "probe().databend",
            "checkedAt": "2026-12-20T00:36:13.746Z",
        },
    ],
}


def test_fabric_missing_resource_gets_unknown_absence_envelope() -> None:
    # Wave 4 verification case (b) / defect D1: evidence 24 payload
    # with the anda entry removed entirely. Absence must be
    # representable: one envelope per known resource, anda's naming
    # its own absence.
    payload = {
        "checkedAt": _FABRIC_FULL_PAYLOAD["checkedAt"],
        "resources": [
            entry
            for entry in _FABRIC_FULL_PAYLOAD["resources"]
            if entry["resource"] != "anda"
        ],
    }
    client = FakeClient({"fabric_status": payload})
    envelopes = leverage_fabric_status(client)
    assert len(envelopes) == 7
    by_instance = {e["provenance"]["instance"]: e for e in envelopes}
    assert set(by_instance) == {
        "substrate-dragonflydb",
        "substrate-timescaledb",
        "substrate-greptimedb",
        "substrate-lightrag",
        "substrate-hindsight",
        "substrate-anda",
        "substrate-databend",
    }
    anda = by_instance["substrate-anda"]
    _assert_envelope(anda, "fabric_status")
    assert anda["status"] == "unknown"
    assert anda["data"] is None
    assert anda["error"] == "unknown: resource absent from fabric payload"
    assert anda["degraded"] == {"active": False, "reason": None, "source_field": None}
    assert anda["provenance"]["timestamp"] == "2026-12-20T00:36:13.746Z"
    assert anda["provenance"]["state"] is None
    # Present resources are unaffected by the sibling's absence.
    for instance, envelope in by_instance.items():
        if instance != "substrate-anda":
            assert envelope["status"] == "reachable-and-answering"
    assert client.count("fabric_status") == 1


def test_fabric_status_error_maps_to_single_envelope() -> None:
    client = FakeClient(
        {"fabric_status": SubstrateNotConfiguredError("gateway is not configured")}
    )
    envelopes = leverage_fabric_status(client)
    assert len(envelopes) == 1
    assert envelopes[0]["status"] == "not_configured"
    assert envelopes[0]["provenance"]["surface"] == "fabric_status"


# ---------------------------------------------------------------------------
# Naming, validation, no-retry / no-cache
# ---------------------------------------------------------------------------


def test_no_local_plane_names_anywhere() -> None:
    client = FakeClient({"fabric_status": _FABRIC_PAYLOAD})
    rendered = repr(leverage_fabric_status(client))
    for name in LOCAL_PLANE_NAMES:
        assert name not in rendered


def test_validation_failure_makes_no_client_call() -> None:
    client = FakeClient({})
    envelope = leverage_memory(client, "")
    assert envelope["status"] == "unknown"
    assert "query" in envelope["error"]
    assert client.calls == []
    envelope = leverage_warehouse(client, action="search", query="")
    assert envelope["status"] == "unknown"
    assert client.calls == []


def test_no_retry_and_no_cache_by_call_count() -> None:
    client = FakeClient(
        {"warehouse_status": SubstrateUnreachableError("substrate transport failed")}
    )
    first = leverage_warehouse(client)
    second = leverage_warehouse(client)
    assert first["status"] == second["status"] == "unreachable"
    # One attempt per tool call, and no cached envelope is ever reused:
    # the second tool call hit the client again.
    assert client.count("warehouse_status") == 2


def test_registration_names() -> None:
    class Registry:
        def __init__(self) -> None:
            self.registered: dict = {}

        def register(self, name, description, parameters, handler, **kwargs):
            self.registered[name] = handler

    registry = Registry()
    names = register_substrate_leverage_tools(registry, FakeClient({}))
    assert names == list(SUBSTRATE_LEVERAGE_TOOL_NAMES)
    assert set(registry.registered) == {
        "substrate_leverage_memory",
        "substrate_leverage_corpus",
        "substrate_leverage_warehouse",
        "substrate_leverage_fabric_status",
    }
