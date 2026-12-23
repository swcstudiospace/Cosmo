"""Substrate bridge client: the ``SubstrateClient`` duck type over the connector.

The production substrate-mcp server listens only on VPS loopback and is
reached by Muse solely through the Substrate connector helper
(``substrate-mcp.py``), which rides the Tailscale SSH wrapper and reads the
surface token on the VPS itself — no token ever lands on this machine and
no new listener is opened. This module follows the ULTRATHINK_ROOT bridge
precedent: one host-side client implementing the existing duck-typed
interface (``docs_search``, ``memory_search``, ``memory_write``,
``graph_*``, ``health``) by subprocess-invoking that helper, instead of
per-tool bridging duplicated at every seam.

Activation follows the ULTRATHINK_ROOT precedent exactly: the bridge is
live only when the connector layer injects ``SUBSTRATE_BRIDGE_HELPER``
into the host's environment (the omega connector helper sets it to the
Substrate connector helper's installed location, mirroring its
``ULTRATHINK_ROOT`` injection). Without that injection the host keeps
its existing ``not_configured`` behaviour — an uninjected environment
never silently gains a backend, which also keeps tests hermetic. A
client constructed with a missing helper path raises
:class:`SubstrateNotConfiguredError` on use.

Helper protocol: ``substrate-mcp.py call-tool --name <method>
--arguments <json>`` prints the MCP ``tools/call`` result as JSON
(``{"content": [{"type": "text", "text": "<payload json>"}], ...}``) and
exits non-zero on a tool error. Responses are mapped onto the same typed
errors the HTTP ``SubstrateClient`` raises, so callers cannot tell the
two transports apart.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import uuid
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any, Literal, overload

from omega_prime.substrate.client import (
    DEFAULT_SURFACE,
    MEMORY_KINDS,
    SubstrateNotConfiguredError,
    SubstrateProtocolError,
    SubstrateToolError,
    SubstrateUnreachableError,
    _check_graph_ref,
    _check_lease_id,
    _tool_text,
)

HELPER_ENV = "SUBSTRATE_BRIDGE_HELPER"
DEFAULT_HELPER = (
    Path.home()
    / "workspace"
    / "custom-connectors"
    / "custom.substrate"
    / "bin"
    / "substrate-mcp.py"
)

# Provenance for the substrate-mediated hindsight leg (Ruling 2, W2): the
# connector's ``memory_recall`` fans out over the server-side
# ``sub-<surface>`` banks, NOT the host's direct ``ultrathink`` bank.
MEDIATED_BANK_LABEL = "substrate-mediated"
MEDIATED_PROVENANCE = (
    "substrate-mediated hindsight bank (sub-<surface> banks via the "
    "Substrate connector's memory_recall; not the host's 'ultrathink' bank)"
)


def _default_run(argv: list[str], timeout: float) -> dict[str, Any]:
    try:
        run = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"exit_code": 127, "stdout": "", "stderr": str(exc)}
    return {"exit_code": run.returncode, "stdout": run.stdout, "stderr": run.stderr}


class SubstrateBridgeClient:
    """``SubstrateClient``-shaped client over the connector helper subprocess."""

    def __init__(
        self,
        helper_path: str | Path | None = None,
        *,
        run: Callable[..., dict[str, Any]] | None = None,
        surface: str = DEFAULT_SURFACE,
        timeout: float = 150.0,
    ) -> None:
        if not isinstance(surface, str) or surface.strip() == "":
            raise ValueError("surface must be a non-empty string")
        self._helper = Path(helper_path) if helper_path is not None else None
        self._run = run or _default_run
        self._surface = surface
        self._timeout = timeout

    @classmethod
    def from_env(
        cls,
        environ: Mapping[str, str] | None = None,
        *,
        timeout: float | None = None,
    ) -> SubstrateBridgeClient | None:
        """The bridge client when the connector layer injected the helper.

        ``SUBSTRATE_BRIDGE_HELPER`` names the helper path; the values
        ``"1"``/``"default"`` select the installed default location.
        No injection (or a path that does not exist) means no bridge.
        ``timeout`` overrides the per-call subprocess timeout (the class
        default of 150 s otherwise); desk-read callers pass a shorter
        bound so a slow server leg cannot hold the desk hostage.
        """
        env = os.environ if environ is None else environ
        injected = (env.get(HELPER_ENV) or "").strip()
        if not injected:
            return None
        helper = DEFAULT_HELPER if injected in ("1", "default") else Path(injected)
        if not helper.is_file():
            return None
        if timeout is None:
            return cls(helper)
        return cls(helper, timeout=timeout)

    @property
    def timeout(self) -> float:
        return self._timeout

    @property
    def surface(self) -> str:
        return self._surface

    @property
    def helper_path(self) -> Path | None:
        return self._helper

    def _resolve_helper(self) -> Path:
        helper = self._helper or DEFAULT_HELPER
        if not helper.is_file():
            raise SubstrateNotConfiguredError(
                "substrate gateway is not configured: no Substrate connector "
                f"helper at {helper} (set {HELPER_ENV})"
            )
        return helper

    # -- transport ------------------------------------------------------

    def _invoke(self, name: str, arguments: dict[str, Any]) -> Any:
        helper = self._resolve_helper()
        argv = [
            sys.executable,
            str(helper),
            "call-tool",
            "--name",
            name,
            "--arguments",
            json.dumps(arguments),
        ]
        result = self._run(argv, self._timeout)
        if not isinstance(result, dict) or result.get("exit_code") != 0:
            raise SubstrateUnreachableError("substrate bridge transport failed")
        stdout = result.get("stdout")
        if not isinstance(stdout, str) or not stdout.strip():
            raise SubstrateProtocolError("substrate bridge returned no output")
        try:
            decoded = json.loads(stdout)
        except json.JSONDecodeError:
            raise SubstrateProtocolError(
                "substrate bridge returned invalid JSON"
            ) from None
        return decoded

    @overload
    def _call_tool(
        self, name: str, arguments: dict, *, allow_list: Literal[False] = False
    ) -> dict: ...

    @overload
    def _call_tool(
        self, name: str, arguments: dict, *, allow_list: Literal[True]
    ) -> dict | list: ...

    def _call_tool(
        self, name: str, arguments: dict, *, allow_list: bool = False
    ) -> dict | list:
        """One helper ``call-tool`` round trip. Failures raise ``SubstrateError``."""
        response = self._invoke(name, arguments)
        if isinstance(response, dict) and response.get("isError") is True:
            raise SubstrateToolError("substrate tool reported an error")
        text = _tool_text({"result": response}) if isinstance(response, dict) else None
        if text is None:
            raise SubstrateProtocolError("substrate tool returned a malformed result")
        try:
            decoded = json.loads(text)
        except json.JSONDecodeError:
            raise SubstrateProtocolError(
                "substrate tool returned invalid JSON"
            ) from None
        if isinstance(decoded, dict) or (allow_list and isinstance(decoded, list)):
            return decoded
        raise SubstrateProtocolError("substrate tool returned no result object")

    def _call_tool_text(self, name: str, arguments: dict) -> str:
        response = self._invoke(name, arguments)
        if isinstance(response, dict) and response.get("isError") is True:
            raise SubstrateToolError("substrate tool reported an error")
        text = _tool_text({"result": response}) if isinstance(response, dict) else None
        if text is None:
            raise SubstrateProtocolError("substrate tool returned a malformed result")
        return text

    def call_tool(self, name: str, payload: dict, timeout: float = 10) -> dict:
        """Generic seam used by the lead desk adapter (``graph_register`` etc.)."""
        _ = timeout
        if name in {"graph_release", "graph_complete"}:
            return {"content": self._call_tool_text(name, payload)}
        return {"content": self._call_tool(name, payload)}

    # -- SubstrateClient duck type ---------------------------------------

    def health(self) -> dict:
        """Bridge liveness: the helper's ``list-tools`` round trip.

        The bridge has no ``/healthz`` route of its own (no listener is
        opened); a successful tools/list through the helper proves the
        SSH + server path end to end.
        """
        helper = self._resolve_helper()
        result = self._run([sys.executable, str(helper), "list-tools"], self._timeout)
        if not isinstance(result, dict) or result.get("exit_code") != 0:
            raise SubstrateUnreachableError("substrate bridge transport failed")
        try:
            decoded = json.loads(str(result.get("stdout") or ""))
        except json.JSONDecodeError:
            raise SubstrateProtocolError(
                "substrate bridge returned invalid JSON"
            ) from None
        count = decoded.get("count") if isinstance(decoded, dict) else None
        return {"ok": True, "bridge": "substrate-connector", "tools": count}

    def docs_search(self, query: str) -> dict:
        """Call ``docs_search``. Failures raise ``SubstrateError``."""
        if not isinstance(query, str) or query == "":
            raise ValueError("query must be a non-empty string")
        return self._call_tool("docs_search", {"question": query})

    def memory_search(
        self,
        query: str,
        scope: str | None = None,
        limit: int | None = None,
        *,
        repo: str | None = None,
    ) -> list:
        """Call ``memory_search``. Failures raise ``SubstrateError``."""
        if not isinstance(query, str) or query == "":
            raise ValueError("query must be a non-empty string")
        arguments: dict[str, Any] = {"query": query}
        if scope is not None:
            arguments["scope"] = scope
        if limit is not None:
            arguments["limit"] = limit
        if repo is not None:
            arguments["repo"] = repo
        result = self._call_tool("memory_search", arguments, allow_list=True)
        if isinstance(result, list):
            return result
        entries = result.get("entries")
        if not isinstance(entries, list):
            raise SubstrateProtocolError(
                "substrate memory_search returned malformed entries"
            )
        return entries

    def memory_write(
        self,
        scope: str,
        kind: str,
        text: str,
        *,
        trust: str | None = None,
        ttl: str | None = None,
        source_event: str | None = None,
        expected_version: Any = None,
        idempotency_key: str | None = None,
    ) -> dict:
        """Call ``memory_write``. Fail-closed: failures raise ``SubstrateError``."""
        if not isinstance(scope, str) or scope == "":
            raise ValueError("scope must be a non-empty string")
        if kind not in MEMORY_KINDS:
            raise ValueError(f"unknown memory kind {kind!r}")
        if not isinstance(text, str) or text == "":
            raise ValueError("text must be a non-empty string")
        arguments: dict[str, Any] = {"scope": scope, "kind": kind, "text": text}
        if trust is not None:
            arguments["trust"] = trust
        if ttl is not None:
            arguments["ttl"] = ttl
        if source_event is not None:
            arguments["source_event"] = source_event
        if expected_version is not None:
            arguments["expected_version"] = expected_version
        arguments["idempotency_key"] = (
            idempotency_key if idempotency_key is not None else str(uuid.uuid4())
        )
        return self._call_tool("memory_write", arguments)

    def graph_claim(
        self, graph_id: str, node_id: str, session_id: str, ttl_seconds: int = 3600
    ) -> dict:
        _check_graph_ref(graph_id, node_id)
        if not isinstance(session_id, str) or session_id == "":
            raise ValueError("session_id must be a non-empty string")
        if isinstance(ttl_seconds, bool) or not isinstance(ttl_seconds, int):
            raise ValueError("ttl_seconds must be an integer")
        return self._call_tool(
            "graph_claim",
            {
                "graph_id": graph_id,
                "node_id": node_id,
                "session_id": session_id,
                "surface": self._surface,
                "ttl_seconds": ttl_seconds,
            },
        )

    def graph_release(self, graph_id: str, node_id: str, lease_id: str) -> str:
        _check_graph_ref(graph_id, node_id)
        _check_lease_id(lease_id)
        return self._call_tool_text(
            "graph_release",
            {"graph_id": graph_id, "node_id": node_id, "lease_id": lease_id},
        )

    def graph_complete(self, graph_id: str, node_id: str, lease_id: str) -> str:
        _check_graph_ref(graph_id, node_id)
        _check_lease_id(lease_id)
        return self._call_tool_text(
            "graph_complete",
            {"graph_id": graph_id, "node_id": node_id, "lease_id": lease_id},
        )

    def graph_heartbeat(self, graph_id: str, node_id: str, lease_id: str) -> dict:
        _check_graph_ref(graph_id, node_id)
        _check_lease_id(lease_id)
        return self._call_tool(
            "graph_heartbeat",
            {"graph_id": graph_id, "node_id": node_id, "lease_id": lease_id},
        )

    def graph_register(self, payload: dict) -> dict:
        """Call ``graph_register`` with the lead seam's payload shape."""
        return self._call_tool("graph_register", payload)

    # -- W2 structured reads ----------------------------------------------

    def events_query(
        self,
        *,
        limit: int | None = None,
        surface: str | None = None,
        kind: str | None = None,
        session_id: str | None = None,
        since: str | None = None,
    ) -> dict | list:
        """Structured ``events_query`` over the substrate event ledger.

        Ruling 1 (W2): this replaces the retired raw GreptimeDB SQL
        contract. ``since`` is accepted for caller compatibility but is
        IGNORED — the backend's structured query has no such filter, and
        it is never forwarded.
        """
        _ = since  # ignored by the backend, by design (see docstring)
        arguments: dict[str, Any] = {}
        if limit is not None:
            arguments["limit"] = limit
        if surface is not None:
            arguments["surface"] = surface
        if kind is not None:
            arguments["kind"] = kind
        if session_id is not None:
            arguments["session_id"] = session_id
        return self._call_tool("events_query", arguments, allow_list=True)

    def memory_recall(self, query: str, *, limit: int | None = None) -> dict | list:
        """Call ``memory_recall`` (the substrate-mediated hindsight fan-out)."""
        if not isinstance(query, str) or query == "":
            raise ValueError("query must be a non-empty string")
        arguments: dict[str, Any] = {"query": query}
        if limit is not None:
            arguments["limit"] = limit
        return self._call_tool("memory_recall", arguments, allow_list=True)

    def warehouse_status(self) -> dict:
        return self._call_tool("warehouse_status", {})

    def migration_health(self) -> dict:
        return self._call_tool("migration_health", {})


class SubstrateHindsightRecall:
    """``HindsightService``-shaped adapter over the bridge's ``memory_recall``.

    Ruling 2 (W2): the hindsight leg of ``lead_memory_recall`` is served
    by the Substrate connector's ``memory_recall``, which fans out over
    the server-side ``sub-<surface>`` banks. Every hit is annotated with
    that provenance: ``bank`` falls back to :data:`MEDIATED_BANK_LABEL`
    when the server did not attribute one, and ``provenance`` always
    states the mediation, so a hit never reads as coming from the host's
    direct ``ultrathink`` bank.
    """

    bank = MEDIATED_BANK_LABEL

    def __init__(self, bridge: SubstrateBridgeClient) -> None:
        self._bridge = bridge

    def recall(self, query: str, *, limit: int = 5) -> list[dict]:
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
            raise ValueError("limit must be a positive integer")
        result = self._bridge.memory_recall(query, limit=limit)
        if isinstance(result, list):
            hits: Any = result
        elif isinstance(result, dict):
            hits = result.get("results")
        else:
            hits = None
        if not isinstance(hits, list) or any(
            not isinstance(hit, dict) or not isinstance(hit.get("text"), str)
            for hit in hits
        ):
            raise SubstrateProtocolError(
                "substrate memory_recall returned malformed results"
            )
        annotated: list[dict] = []
        for hit in hits[:limit]:
            row = dict(hit)
            row.setdefault("bank", MEDIATED_BANK_LABEL)
            row["provenance"] = MEDIATED_PROVENANCE
            annotated.append(row)
        return annotated


__all__ = [
    "DEFAULT_HELPER",
    "HELPER_ENV",
    "MEDIATED_BANK_LABEL",
    "MEDIATED_PROVENANCE",
    "SubstrateBridgeClient",
    "SubstrateHindsightRecall",
]
