"""Substrate leverage tool family: envelope-shaped reads of Substrate.

Implements the seam contract in ``docs/substrate-leverage/architecture.md``.
Four read-only tools reach Substrate's VPS resources through the injected
``SubstrateClient`` and return the contract envelope::

    {status, data, error, degraded{active, reason, source_field},
     provenance{resource, instance, surface, timestamp, freshness, state}}

``status`` is exactly one of the five census verdicts
(``reachable-and-answering``, ``reachable-but-empty``, ``unreachable``,
``not_configured``, ``unknown``); ``data`` is non-null only for
``reachable-and-answering``. The degraded rule is load-bearing: an upstream
degraded marker discards the fail-soft payload, never reads as
``reachable-but-empty``, and yields ``unknown`` unless a sibling path in the
same call answered un-degraded (that path's envelope still carries the
degraded block).

Bounds: one attempt per surface, no retries, no local caching of Substrate
data, no background polling. Every VPS resource is named ``substrate-*``;
Omega Prime's local plane (``local-databend`` / ``local-nats-jetstream``)
is never referenced by any leverage tool. DragonflyDB is health-bit only
(deliberate non-access: no key/queue/raw cache access) and Anda is
awareness-only (no inference or decision calls); both are observed solely
through ``fabric_status``.
"""

from __future__ import annotations

import math
from datetime import UTC, datetime
from typing import Any

from omega_prime.credentials.redact import redact_text
from omega_prime.substrate.client import (
    SubstrateError,
    SubstrateNotConfiguredError,
    SubstrateProtocolError,
    SubstrateToolError,
    SubstrateUnauthorizedError,
    SubstrateUnreachableError,
)

# Bounds (architecture section 6). The transport timeout is inherited from
# the client's existing default (SubstrateClient timeout=5.0); a leverage
# tool never silently widens it. The recall budget and the fabric probe
# timeout are upstream-owned, so they are recorded as None: the tools make
# one call, accept the upstream bound as binding, and surface its expiry
# through the degraded rule rather than re-issuing with an invented budget.
LEVERAGE_TRANSPORT_TIMEOUT = 5.0
LEVERAGE_MEMORY_RECALL_BUDGET = None
LEVERAGE_FABRIC_PROBE_TIMEOUT = None
LEVERAGE_RESULT_CAP = 1500
LEVERAGE_ERROR_CAP = 500
_LEVERAGE_LIST_CAP = 50
_LABEL_CAP = 500

VERDICTS = (
    "reachable-and-answering",
    "reachable-but-empty",
    "unreachable",
    "not_configured",
    "unknown",
)

SUBSTRATE_LEVERAGE_TOOL_NAMES = (
    "substrate_leverage_memory",
    "substrate_leverage_corpus",
    "substrate_leverage_warehouse",
    "substrate_leverage_fabric_status",
)

# Fabric probe name -> contract instance name (architecture section 2).
# Probes with no leverage instance (tei, tailscale-proxy, corpus, outbox,
# nats, archive) are not leverage resources and produce no envelope.
_FABRIC_INSTANCES = {
    "dragonfly": "substrate-dragonflydb",
    "timescaledb-index": "substrate-timescaledb",
    "greptime": "substrate-greptimedb",
    "lightrag": "substrate-lightrag",
    "hindsight": "substrate-hindsight",
    "anda": "substrate-anda",
    "databend": "substrate-databend",
}


def _now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _cap_error(text: str) -> str:
    return redact_text(text)[:LEVERAGE_ERROR_CAP]


def _error_string(exc: Exception) -> str:
    """Map a client exception to its existing error string (section 5)."""
    if isinstance(exc, SubstrateNotConfiguredError):
        state = "not_configured"
    elif isinstance(exc, SubstrateUnauthorizedError):
        state = "unauthorized"
    elif isinstance(exc, SubstrateProtocolError):
        state = "protocol_error"
    elif isinstance(exc, SubstrateToolError):
        state = "tool_error"
    elif isinstance(exc, (SubstrateUnreachableError, SubstrateError)):
        state = "unreachable"
    else:
        state = "unreachable"
    return _cap_error(f"{state}: {exc}")


def _status_for_exception(exc: Exception) -> str:
    if isinstance(exc, SubstrateNotConfiguredError):
        return "not_configured"
    if isinstance(exc, SubstrateUnreachableError):
        return "unreachable"
    if isinstance(
        exc, (SubstrateUnauthorizedError, SubstrateProtocolError, SubstrateToolError)
    ):
        return "unknown"
    return "unreachable"


def _degraded_block(active: bool, reason: Any = None, source_field: Any = None) -> dict:
    return {
        "active": bool(active),
        "reason": (
            _cap_error(reason)
            if active and isinstance(reason, str) and reason
            else None
        ),
        "source_field": source_field if active else None,
    }


def _envelope(
    status: str,
    resource: str,
    surface: str,
    *,
    data: Any = None,
    error: str | None = None,
    degraded: dict | None = None,
    timestamp: str | None = None,
    freshness: str = "live",
    state: str | None = None,
) -> dict:
    if status != "reachable-and-answering":
        data = None
    return {
        "status": status,
        "data": data,
        "error": error,
        "degraded": degraded if degraded is not None else _degraded_block(False),
        "provenance": {
            "resource": resource,
            "instance": resource,
            "surface": surface,
            "timestamp": timestamp or _now_iso(),
            "freshness": freshness,
            "state": state,
        },
    }


def _exception_envelope(exc: Exception, resource: str, surface: str) -> dict:
    return _envelope(
        _status_for_exception(exc),
        resource,
        surface,
        error=_error_string(exc),
    )


def _argument_envelope(argument: str, resource: str, surface: str) -> dict:
    return _envelope(
        "unknown", resource, surface, error=_cap_error(f"{argument} is invalid")
    )


# Collection fields whose per-item entries are shaped by these tools
# (warehouse tables/hits, memory entries, corpus chunks, fabric
# resources). Degraded detection scans exactly one level into these
# collections — the payload shapes the leverage tools consume — and
# never recurses into arbitrary nested user data.
_NESTED_COLLECTION_FIELDS = ("tables", "hits", "entries", "chunks", "resources")


def _unavailable_block(unavailable: Any, source_field: str) -> dict | None:
    if isinstance(unavailable, list) and unavailable:
        reason = "; ".join(str(item) for item in unavailable if item)
        return _degraded_block(True, reason or None, source_field)
    return None


def _detect_degraded(payload: Any) -> dict:
    """Find an upstream degraded marker in a payload (section 4 rule 1).

    Recognised shapes: ``degraded: true`` (reason in ``reason``), a
    ``degraded`` count above zero inside a ``detail`` block, a
    non-empty ``unavailable`` list inside an otherwise successful
    payload, and a non-empty ``unavailable`` list nested inside an
    entry of one of the shaped collections in
    ``_NESTED_COLLECTION_FIELDS`` (for example ``tables[].unavailable``,
    the per-table shape of the ``migration_health`` marker). Returns a
    degraded block; never guesses a reason.
    """
    if not isinstance(payload, dict):
        return _degraded_block(False)
    if payload.get("degraded") is True:
        return _degraded_block(True, payload.get("reason"), "degraded")
    detail = payload.get("detail")
    if isinstance(detail, dict):
        count = detail.get("degraded")
        if (
            isinstance(count, (int, float))
            and not isinstance(count, bool)
            and count > 0
        ):
            return _degraded_block(True, detail.get("reason"), "detail.degraded")
    for container in (payload, detail if isinstance(detail, dict) else {}):
        block = _unavailable_block(container.get("unavailable"), "unavailable")
        if block is not None:
            return block
    for field in _NESTED_COLLECTION_FIELDS:
        entries = payload.get(field)
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            block = _unavailable_block(
                entry.get("unavailable"), f"{field}[].unavailable"
            )
            if block is not None:
                return block
    return _degraded_block(False)


def _cap_text(value: Any) -> str | None:
    if not isinstance(value, str) or value == "":
        return None
    return redact_text(value)[:LEVERAGE_RESULT_CAP]


def _cap_label(value: Any) -> str | None:
    if not isinstance(value, str) or value == "":
        return None
    return redact_text(value)[:_LABEL_CAP]


def _finite_number(value: Any) -> int | float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    if isinstance(value, float) and not math.isfinite(value):
        return None
    return value


# --------------------------------------------------------------------------
# Memory (substrate-hindsight): memory_search + memory_brief
# --------------------------------------------------------------------------


def leverage_memory(
    client: Any, query: str, repo: str | None = None, limit: int | None = None
) -> dict:
    """Recall shared memory, applying the degraded rule to the search path.

    Uses the fail-closed ``memory_search`` payload (never the fail-open
    ``brief`` path). When recall is degraded, the sibling ``memory_brief``
    path is tried once in the same call: if it answers, its envelope is
    ``reachable-and-answering`` and still carries the degraded block.
    """
    resource = "substrate-hindsight"
    if not isinstance(query, str) or query == "":
        return _argument_envelope("query", resource, "memory_search")
    try:
        payload = client.memory_search_result(query, limit=limit, repo=repo)
    except SubstrateError as exc:
        return _exception_envelope(exc, resource, "memory_search")
    except ValueError as exc:
        return _argument_envelope(str(exc), resource, "memory_search")
    if not isinstance(payload, dict):
        return _envelope(
            "unknown",
            resource,
            "memory_search",
            error=_cap_error(
                "protocol_error: memory_search returned a malformed result"
            ),
        )
    degraded = _detect_degraded(payload)
    entries = payload.get("entries")
    if not degraded["active"]:
        if isinstance(entries, list) and entries:
            data = {
                "entries": [
                    _shape_entry(entry) for entry in entries[:_LEVERAGE_LIST_CAP]
                ],
                "truncated": len(entries) > _LEVERAGE_LIST_CAP,
            }
            return _envelope(
                "reachable-and-answering", resource, "memory_search", data=data
            )
        if isinstance(entries, list):
            return _envelope("reachable-but-empty", resource, "memory_search")
        return _envelope(
            "unknown",
            resource,
            "memory_search",
            error=_cap_error(
                "protocol_error: memory_search returned malformed entries"
            ),
        )
    # Degraded recall: the fail-soft payload is discarded. Try the sibling
    # brief path once; its answer may carry data, with the degraded block
    # still active and naming the degraded path.
    try:
        brief = client.memory_brief(repo=repo)
    except SubstrateError:
        brief = None
    except ValueError:
        brief = None
    brief_text = brief.get("text") if isinstance(brief, dict) else None
    if isinstance(brief_text, str) and brief_text.strip():
        sibling_degraded = _degraded_block(
            True, degraded["reason"], "memory_search.degraded"
        )
        return _envelope(
            "reachable-and-answering",
            resource,
            "memory_brief",
            data={"brief": _cap_text(brief_text)},
            degraded=sibling_degraded,
        )
    return _envelope("unknown", resource, "memory_search", degraded=degraded)


def _shape_entry(entry: Any) -> dict:
    if not isinstance(entry, dict):
        return {"text": _cap_text(entry) if isinstance(entry, str) else None}
    shaped: dict[str, Any] = {}
    for key in ("text", "content", "summary"):
        text = _cap_text(entry.get(key))
        if text is not None:
            shaped["text"] = text
            break
    for key in ("id", "bank", "scope", "kind"):
        label = _cap_label(entry.get(key))
        if label is not None:
            shaped[key] = label
    score = _finite_number(entry.get("score"))
    if score is not None:
        shaped["score"] = score
    return shaped


# --------------------------------------------------------------------------
# Corpus (substrate-lightrag): docs_lightrag_query + docs_rag_state
# --------------------------------------------------------------------------


def leverage_corpus(client: Any, question: str) -> dict:
    """Query the LightRAG corpus. A served query with an empty graph is
    ``reachable-but-empty`` (the canonical case), never an error."""
    resource = "substrate-lightrag"
    if not isinstance(question, str) or question == "":
        return _argument_envelope("question", resource, "docs_lightrag_query")
    try:
        payload = client.docs_lightrag_query(question)
    except SubstrateError as exc:
        return _exception_envelope(exc, resource, "docs_lightrag_query")
    except ValueError as exc:
        return _argument_envelope(str(exc), resource, "docs_lightrag_query")
    if not isinstance(payload, dict):
        return _envelope(
            "unknown",
            resource,
            "docs_lightrag_query",
            error=_cap_error(
                "protocol_error: docs_lightrag_query returned a malformed result"
            ),
        )
    degraded = _detect_degraded(payload)
    state_raw = payload.get("state")
    state_block: dict = state_raw if isinstance(state_raw, dict) else {}
    state = (
        state_block.get("state") if isinstance(state_block.get("state"), str) else None
    )
    timestamp = (
        state_block.get("updatedAt")
        if isinstance(state_block.get("updatedAt"), str)
        else None
    )
    if not state_block:
        # The query payload carried no state block; ask the state surface
        # once so provenance state/timestamp come from the surface itself.
        try:
            rag_state = client.docs_rag_state()
        except SubstrateError:
            rag_state = None
        if isinstance(rag_state, dict):
            state = (
                rag_state.get("state")
                if isinstance(rag_state.get("state"), str)
                else state
            )
            timestamp = (
                rag_state.get("updatedAt")
                if isinstance(rag_state.get("updatedAt"), str)
                else timestamp
            )
    if degraded["active"]:
        return _envelope(
            "unknown",
            resource,
            "docs_lightrag_query",
            degraded=degraded,
            timestamp=timestamp,
            state=state,
        )
    graph_raw = payload.get("graph")
    graph: dict = graph_raw if isinstance(graph_raw, dict) else {}
    entities = _finite_number(graph.get("entities")) or 0
    relations = _finite_number(graph.get("relations")) or 0
    chunks_raw = payload.get("chunks")
    chunks: list = chunks_raw if isinstance(chunks_raw, list) else []
    real_chunks = [
        chunk
        for chunk in chunks
        if isinstance(chunk, dict) and (_finite_number(chunk.get("score")) or 0) > 0
    ]
    if entities == 0 and relations == 0 and not real_chunks:
        return _envelope(
            "reachable-but-empty",
            resource,
            "docs_lightrag_query",
            timestamp=timestamp,
            state=state,
        )
    data = {
        "chunks": [
            {
                "content": _cap_text(chunk.get("content")),
                "title": _cap_label(chunk.get("title")),
                "source": _cap_label(chunk.get("sourceUrl")),
                "score": _finite_number(chunk.get("score")),
            }
            for chunk in chunks[:_LEVERAGE_LIST_CAP]
            if isinstance(chunk, dict)
        ],
        "graph": {"entities": entities, "relations": relations},
        "truncated": len(chunks) > _LEVERAGE_LIST_CAP,
    }
    return _envelope(
        "reachable-and-answering",
        resource,
        "docs_lightrag_query",
        data=data,
        timestamp=timestamp,
        state=state,
    )


# --------------------------------------------------------------------------
# Warehouse (substrate-databend): warehouse_status / _search / _coverage
# --------------------------------------------------------------------------


def leverage_warehouse(
    client: Any, action: str = "status", query: str | None = None
) -> dict:
    """Read Substrate's Databend warehouse (database substrate_warehouse).

    Reaches the warehouse only through the connector-evidenced
    ``warehouse_*`` surfaces on the client. This is the VPS warehouse;
    no local Databend or local BendSQL path exists here.
    """
    resource = "substrate-databend"
    if action not in ("status", "search", "coverage"):
        return _argument_envelope("action", resource, "warehouse_status")
    surface = f"warehouse_{action}"
    if action == "search" and (not isinstance(query, str) or query == ""):
        return _argument_envelope("query", resource, surface)
    try:
        if action == "status":
            payload = client.warehouse_status()
        elif action == "coverage":
            payload = client.warehouse_coverage()
        else:
            payload = client.warehouse_search(query)
    except SubstrateError as exc:
        return _exception_envelope(exc, resource, surface)
    except ValueError as exc:
        return _argument_envelope(str(exc), resource, surface)
    if not isinstance(payload, dict):
        return _envelope(
            "unknown",
            resource,
            surface,
            error=_cap_error(f"protocol_error: {surface} returned a malformed result"),
        )
    degraded = _detect_degraded(payload)
    state = payload.get("state") if isinstance(payload.get("state"), str) else None
    timestamp = _warehouse_timestamp(payload)
    if degraded["active"]:
        return _envelope(
            "unknown",
            resource,
            surface,
            degraded=degraded,
            timestamp=timestamp,
            freshness="mirror",
            state=state,
        )
    if action == "search":
        hits = payload.get("hits")
        if not isinstance(hits, list):
            return _envelope(
                "unknown",
                resource,
                surface,
                error=_cap_error(
                    "protocol_error: warehouse_search returned malformed hits"
                ),
                timestamp=timestamp,
                freshness="mirror",
                state=state,
            )
        if not hits:
            return _envelope(
                "reachable-but-empty",
                resource,
                surface,
                timestamp=timestamp,
                freshness="mirror",
                state=state,
            )
        data = {
            "hits": [_shape_entry(hit) for hit in hits[:_LEVERAGE_LIST_CAP]],
            "truncated": len(hits) > _LEVERAGE_LIST_CAP,
        }
        return _envelope(
            "reachable-and-answering",
            resource,
            surface,
            data=data,
            timestamp=timestamp,
            freshness="mirror",
            state=state,
        )
    tables = payload.get("tables")
    if not isinstance(tables, list):
        return _envelope(
            "unknown",
            resource,
            surface,
            error=_cap_error(f"protocol_error: {surface} returned malformed tables"),
            timestamp=timestamp,
            freshness="mirror",
            state=state,
        )
    shaped_tables = [
        {
            "table": _cap_label(table.get("table")),
            "rows": _finite_number(table.get("rows")),
            "newest_ingested_at": (
                table.get("newestIngestedAt")
                if isinstance(table.get("newestIngestedAt"), str)
                else None
            ),
        }
        for table in tables[:_LEVERAGE_LIST_CAP]
        if isinstance(table, dict)
    ]
    data = {
        "state": state,
        "configured": payload.get("configured") is True,
        "database": _cap_label(payload.get("database")),
        "version": _cap_label(payload.get("version")),
        "latency_ms": _finite_number(payload.get("latencyMs")),
        "tables": shaped_tables,
        "total_rows": sum(
            table["rows"] for table in shaped_tables if isinstance(table["rows"], int)
        ),
        "truncated": len(tables) > _LEVERAGE_LIST_CAP,
    }
    return _envelope(
        "reachable-and-answering",
        resource,
        surface,
        data=data,
        timestamp=timestamp,
        freshness="mirror",
        state=state,
    )


def _warehouse_timestamp(payload: dict) -> str | None:
    """Newest warehouse ingestion time across tables, as an ISO timestamp."""
    tables = payload.get("tables")
    if not isinstance(tables, list):
        return None
    newest: str | None = None
    for table in tables:
        if not isinstance(table, dict):
            continue
        value = table.get("newestIngestedAt")
        if isinstance(value, str) and value and (newest is None or value > newest):
            newest = value
    if newest is None:
        return None
    return newest.replace(" ", "T", 1) + "Z" if "T" not in newest else newest


# --------------------------------------------------------------------------
# Fabric status: one envelope per resource in the known leverage set
# --------------------------------------------------------------------------


def leverage_fabric_status(client: Any) -> list:
    """One envelope per leverage resource in the known fabric set.

    Health-level depth only: TimescaleDB, GreptimeDB, DragonflyDB and
    Anda are reported at health depth through this surface, and their
    envelopes name ``fabric_status`` as the surface that answered.

    A known resource that is entirely absent from the payload still
    gets an envelope (architecture section 3: one envelope per
    resource): ``status: unknown``, ``data: null``, an error naming
    the absence, and degraded inactive. Silence about a missing
    resource would be indistinguishable from "not a resource".
    """
    try:
        payload = client.fabric_status()
    except SubstrateError as exc:
        return [_exception_envelope(exc, "substrate-databend", "fabric_status")]
    if not isinstance(payload, dict):
        return [
            _envelope(
                "unknown",
                "substrate-databend",
                "fabric_status",
                error=_cap_error(
                    "protocol_error: fabric_status returned a malformed result"
                ),
            )
        ]
    checked_at = (
        payload.get("checkedAt") if isinstance(payload.get("checkedAt"), str) else None
    )
    resources = payload.get("resources")
    envelopes: list[dict] = []
    seen: set[str] = set()
    if isinstance(resources, list):
        for entry in resources:
            if not isinstance(entry, dict):
                continue
            fabric_name = entry.get("resource")
            instance = (
                _FABRIC_INSTANCES.get(fabric_name)
                if isinstance(fabric_name, str)
                else None
            )
            if instance is None:
                continue
            seen.add(instance)
            envelopes.append(_fabric_envelope(instance, entry, checked_at))
    for instance in _FABRIC_INSTANCES.values():
        if instance not in seen:
            envelopes.append(
                _envelope(
                    "unknown",
                    instance,
                    "fabric_status",
                    error=_cap_error(
                        "unknown: resource absent from fabric payload"
                    ),
                    timestamp=checked_at,
                )
            )
    return envelopes


def _fabric_envelope(instance: str, entry: dict, checked_at: str | None) -> dict:
    state = entry.get("state") if isinstance(entry.get("state"), str) else None
    timestamp = (
        entry.get("checkedAt")
        if isinstance(entry.get("checkedAt"), str)
        else checked_at
    )
    degraded = _detect_degraded(entry)
    if state == "unavailable":
        # An upstream probe timeout arrives as state: unavailable (the TEI
        # shape): unknown verdict, degraded active, source_field "state".
        degraded = _degraded_block(True, entry.get("source"), "state")
        return _envelope(
            "unknown",
            instance,
            "fabric_status",
            degraded=degraded,
            timestamp=timestamp,
            state=state,
        )
    if state == "ok":
        detail = entry.get("detail")
        data = {
            "state": state,
            "source": _cap_label(entry.get("source")),
            "detail": _shape_detail(detail) if isinstance(detail, dict) else None,
        }
        return _envelope(
            "reachable-and-answering",
            instance,
            "fabric_status",
            data=data,
            degraded=degraded,
            timestamp=timestamp,
            state=state,
        )
    return _envelope(
        "unknown",
        instance,
        "fabric_status",
        degraded=degraded,
        timestamp=timestamp,
        state=state,
    )


def _shape_detail(detail: dict) -> dict:
    shaped: dict[str, Any] = {}
    for key, value in detail.items():
        if isinstance(value, str):
            shaped[key] = _cap_label(value)
        elif isinstance(value, (bool, int, float)):
            shaped[key] = value if isinstance(value, bool) else _finite_number(value)
        elif isinstance(value, dict):
            shaped[key] = _shape_detail(value)
    return shaped


# --------------------------------------------------------------------------
# Registration
# --------------------------------------------------------------------------


def register_substrate_leverage_tools(registry: Any, client: Any) -> list[str]:
    """Register the four substrate leverage tools over an injected client."""

    def substrate_leverage_memory_tool(
        query: str, repo: str | None = None, limit: int | None = None
    ) -> dict:
        return leverage_memory(client, query, repo=repo, limit=limit)

    def substrate_leverage_corpus_tool(question: str) -> dict:
        return leverage_corpus(client, question)

    def substrate_leverage_warehouse_tool(
        action: str = "status", query: str | None = None
    ) -> dict:
        return leverage_warehouse(client, action=action, query=query)

    def substrate_leverage_fabric_status_tool() -> list:
        return leverage_fabric_status(client)

    handlers = {
        "substrate_leverage_memory": substrate_leverage_memory_tool,
        "substrate_leverage_corpus": substrate_leverage_corpus_tool,
        "substrate_leverage_warehouse": substrate_leverage_warehouse_tool,
        "substrate_leverage_fabric_status": substrate_leverage_fabric_status_tool,
    }
    if set(handlers) != set(SUBSTRATE_LEVERAGE_TOOL_NAMES):
        raise RuntimeError(
            "substrate leverage handlers drifted from SUBSTRATE_LEVERAGE_TOOL_NAMES"
        )
    for name in SUBSTRATE_LEVERAGE_TOOL_NAMES:
        description, parameters = _SCHEMAS[name]
        registry.register(name, description, parameters, handlers[name])
    return list(SUBSTRATE_LEVERAGE_TOOL_NAMES)


def _string(description: str) -> dict:
    return {"type": "string", "description": description}


_SCHEMAS: dict[str, tuple[str, dict]] = {
    "substrate_leverage_memory": (
        "Recall Substrate shared memory (Hindsight) with the leverage "
        "envelope: verdict status, degraded block, and provenance. A "
        "degraded recall never reads as empty; it returns unknown unless "
        "the brief path answered in the same call.",
        {
            "type": "object",
            "properties": {
                "query": _string("Natural-language recall query."),
                "repo": _string("Optional repository filter / brief repo."),
                "limit": {
                    "type": "integer",
                    "description": "Optional maximum number of entries.",
                },
            },
            "required": ["query"],
        },
    ),
    "substrate_leverage_corpus": (
        "Query Substrate's LightRAG corpus with the leverage envelope. A "
        "served query whose graph holds no entities or relations is "
        "reachable-but-empty, a first-class result, not an error.",
        {
            "type": "object",
            "properties": {
                "question": _string("Natural-language question for LightRAG."),
            },
            "required": ["question"],
        },
    ),
    "substrate_leverage_warehouse": (
        "Read Substrate's Databend warehouse (database substrate_warehouse) "
        "through the warehouse_status, warehouse_search, or "
        "warehouse_coverage surface, with the leverage envelope. Mirror "
        "reads report freshness mirror. This is the VPS warehouse, never "
        "Omega Prime's local Databend.",
        {
            "type": "object",
            "properties": {
                "action": {
                    "type": "string",
                    "description": "One of status, search, coverage.",
                    "default": "status",
                },
                "query": _string("Search query; required when action is search."),
            },
            "required": [],
        },
    ),
    "substrate_leverage_fabric_status": (
        "Report Substrate fabric health as one leverage envelope per "
        "resource (Databend, TimescaleDB, GreptimeDB, DragonflyDB, "
        "LightRAG, Hindsight, Anda). Health-level depth only: DragonflyDB "
        "is a health bit with no raw access, and Anda is awareness-only.",
        {"type": "object", "properties": {}, "required": []},
    ),
}

__all__ = [
    "LEVERAGE_ERROR_CAP",
    "LEVERAGE_FABRIC_PROBE_TIMEOUT",
    "LEVERAGE_MEMORY_RECALL_BUDGET",
    "LEVERAGE_RESULT_CAP",
    "LEVERAGE_TRANSPORT_TIMEOUT",
    "SUBSTRATE_LEVERAGE_TOOL_NAMES",
    "VERDICTS",
    "leverage_corpus",
    "leverage_fabric_status",
    "leverage_memory",
    "leverage_warehouse",
    "register_substrate_leverage_tools",
]
