"""Ultrathink bridge: plan/track/ship flows as Omega Prime registry tools.

Shells to the ultrathink checkout's CLIs (`bin/ultrathink`,
`bin/ultrathink-mcp`, `bin/ultrathink-ship`) behind an injected
runner. No ultrathink source is vendored: this module only execs
the host-installed checkout, which keeps the AGPL boundary at the
process edge. Tests use fakes only. Ship writes are default-off and require
explicit ULTRATHINK_SHIP='1' or 'true'.
"""

from __future__ import annotations

import json
import re
import subprocess
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from omega_prime.integrations.ultrathink import ship_enabled
from omega_prime.tools.registry import ToolRegistry

ULT_TOOL_NAMES = (
    "ult_status",
    "ult_track_complete",
    "ult_session_mark",
    "ult_ship_assess",
    "ult_ship_pr",
    "ult_ship_review",
    "ult_ship_merge",
    "ult_sessions_list",
    "ult_session_get",
)

APPROVAL_TOOLS = frozenset(
    {
        "ult_track_complete",
        "ult_session_mark",
        "ult_ship_pr",
        "ult_ship_review",
        "ult_ship_merge",
    }
)
_MARKS = ("kicked-off", "synced")
OUTPUT_TAIL = 2000


def _error(code: str, reason: str, **extra: Any) -> dict[str, Any]:
    return {"error": f"{code}: {reason}", **extra}


def _default_run(argv: list[str], timeout: int = 120) -> dict[str, Any]:
    try:
        run = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"exit_code": 127, "stdout": "", "stderr": str(exc)}
    return {"exit_code": run.returncode, "stdout": run.stdout, "stderr": run.stderr}


@dataclass
class UltrathinkContext:
    """Checkout root, runner, timeout, and explicit environment mapping.

    Ship writes are default-off unless ``env`` explicitly enables them.
    """

    root: str | Path = ""
    run: Any = None
    timeout: int = 120
    env: Mapping[str, str] = field(default_factory=dict)


class UltrathinkClient:
    """Ultrathink CLI verbs bound to one context."""

    def __init__(self, ctx: UltrathinkContext) -> None:
        self.ctx = ctx

    def _bin(self, name: str) -> str | None:
        root = str(self.ctx.root or "")
        if not root:
            return None
        return str(Path(root) / "bin" / name)

    def _call(self, binary: str, args: list[str]) -> dict[str, Any]:
        """Call a CLI verb, enforcing the explicit default-off ship opt-in."""
        if (
            binary == "ultrathink-ship"
            and args
            and args[0] in ("pr", "review", "merge")
            and not ship_enabled(self.ctx.env)
        ):
            return _error(
                "ship_disabled",
                "set ULTRATHINK_SHIP=1 or true to enable ship writes",
            )
        exe = self._bin(binary)
        if exe is None:
            return _error(
                "not_configured", "ultrathink checkout root is not configured"
            )
        run = self.ctx.run if self.ctx.run is not None else _default_run
        result = run([exe, *args], self.ctx.timeout)
        if not isinstance(result, dict):
            return _error("upstream_error", "runner returned no result")
        if result.get("exit_code") != 0:
            tail = str(result.get("stderr") or result.get("stdout") or "")[
                -OUTPUT_TAIL:
            ]
            return _error(
                "upstream_error",
                f"{binary} exited {result.get('exit_code')}",
                output_tail=tail,
            )
        stdout = str(result.get("stdout") or "")
        try:
            return {"ok": True, "result": json.loads(stdout)}
        except ValueError:
            return {"ok": True, "output": stdout[-OUTPUT_TAIL:]}

    def status(self) -> dict[str, Any]:
        """Planner/uplift status from the checkout."""
        return self._call("ultrathink", ["status"])

    def track_complete(self, state: str) -> dict[str, Any]:
        """Finish Linear/Notion rows for one session state file. Approval-gated."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        return self._call("ultrathink-mcp", ["track", "complete", "--state", state])

    def session_mark(self, state: str, mark: str) -> dict[str, Any]:
        """Mark one session kicked-off or synced."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        if mark not in _MARKS:
            raise ValueError("mark must be kicked-off or synced")
        return self._call("ultrathink-mcp", ["session", "mark", "--state", state, mark])

    def ship_assess(self, state: str) -> dict[str, Any]:
        """Assess whether one session is ready to ship."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        return self._call("ultrathink-ship", ["assess", "--state", state])

    def ship_pr(self, state: str) -> dict[str, Any]:
        """Push the branch and open (or reuse) the ship PR. Approval-gated."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        return self._call("ultrathink-ship", ["pr", "--state", state])

    def ship_review(self, state: str) -> dict[str, Any]:
        """Run/resume the Greptile review. Approval-gated."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        return self._call("ultrathink-ship", ["review", "--state", state])

    def ship_merge(self, state: str) -> dict[str, Any]:
        """Merge the reviewed PR when policy allows. Approval-gated."""
        if not isinstance(state, str) or not state:
            raise ValueError("state must be a session state path")
        return self._call("ultrathink-ship", ["merge", "--state", state])


# --- Client-loop session reads (pure filesystem, read-only) -----------------
#
# The client-answered planning loop keeps per-session state in one directory:
# ``<id>.json`` (pointer record) and ``<id>.plan.json`` (``{result, graph}``).
# These reads never exec a CLI — in particular they never reuse the ship
# CLI's assess path, which writes a ``ship`` key into the file it reads.
# BLOCKED BY DESIGN: ``<id>.bundle.json``, ``<id>.answers.json`` and
# ``<id>.keys/`` are never opened or served, under any argument — they hold
# raw prompt bundles/keys and the user's HITL answers.

_SESSION_ID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}"
    r"-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
_SESSION_INCLUDES = ("status", "plan", "graph")
_DEFAULT_LIST_LIMIT = 20
_MAX_LIST_LIMIT = 200
_PLAN_TEXT_CAP = 20_000
_PROMPT_EXCERPT_CAP = 200


def _valid_session_id(session_id: Any) -> str:
    if not isinstance(session_id, str) or not _SESSION_ID_RE.match(session_id):
        raise ValueError("session_id must be a session id (UUID shape)")
    return session_id


def _read_json(path: Path) -> dict[str, Any] | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def _graph_of(plan: dict[str, Any]) -> dict[str, Any]:
    """The plan graph, nested at ``result.graph`` (wrapper fallback)."""
    result = plan.get("result")
    if isinstance(result, dict) and isinstance(result.get("graph"), dict):
        return result["graph"]
    wrapper = plan.get("graph")
    if isinstance(wrapper, dict) and isinstance(wrapper.get("graph"), dict):
        return wrapper["graph"]
    return {}


def _counts_of(graph: dict[str, Any]) -> dict[str, Any] | None:
    """Graph counts; edges derive from ``dependsOn`` when not recorded."""
    if not graph:
        return None
    counts = graph.get("counts")
    counts = dict(counts) if isinstance(counts, dict) else {}
    nodes = graph.get("nodes")
    nodes = nodes if isinstance(nodes, list) else []
    waves = graph.get("waves")
    waves = waves if isinstance(waves, list) else []
    counts.setdefault("nodes", len(nodes))
    if "edges" not in counts:
        counts["edges"] = sum(
            len(node.get("dependsOn") or []) for node in nodes if isinstance(node, dict)
        )
    counts.setdefault("waves", len(waves))
    counts.setdefault(
        "steps",
        sum(len(node.get("steps") or []) for node in nodes if isinstance(node, dict)),
    )
    return counts


def _edges_of(graph: dict[str, Any]) -> list[dict[str, str]]:
    nodes = graph.get("nodes")
    edges: list[dict[str, str]] = []
    for node in nodes if isinstance(nodes, list) else []:
        if not isinstance(node, dict):
            continue
        for dep in node.get("dependsOn") or []:
            edges.append({"from": str(dep), "to": str(node.get("id", ""))})
    return edges


@dataclass
class UltrathinkLoopStateReader:
    """Read-only view over the client-loop state dir (``ULTRATHINK_LOOP_STATE_DIR``)."""

    state_dir: str | Path = ""

    def _dir(self) -> Path | None:
        if not str(self.state_dir or ""):
            return None
        path = Path(self.state_dir)
        return path if path.is_dir() else None

    def _load(self, session_id: str) -> tuple[dict[str, Any], dict[str, Any] | None]:
        """(pointer, plan) for one validated id; plan is None when absent."""
        root = self._dir()
        assert root is not None
        pointer = _read_json(root / f"{session_id}.json") or {}
        plan_path = root / f"{session_id}.plan.json"
        plan = _read_json(plan_path) if plan_path.is_file() else None
        return pointer, plan

    def _summary(
        self, session_id: str, pointer: dict[str, Any], plan: dict[str, Any] | None
    ) -> dict[str, Any]:
        result = plan.get("result") if isinstance(plan, dict) else None
        result = result if isinstance(result, dict) else {}
        graph = _graph_of(plan) if isinstance(plan, dict) else {}
        prompt = pointer.get("prompt")
        return {
            "sessionId": session_id,
            "status": result.get("status") or "no-plan",
            "mode": result.get("mode"),
            "hasPlan": plan is not None,
            "hasGraph": bool(graph),
            "counts": _counts_of(graph),
            "promptExcerpt": (prompt or "")[:_PROMPT_EXCERPT_CAP]
            if isinstance(prompt, str)
            else "",
        }

    def sessions_list(self, limit: int = _DEFAULT_LIST_LIMIT) -> dict[str, Any]:
        """Enumerate loop sessions, newest first. No-plan is a normal case."""
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
            raise ValueError("limit must be a positive integer")
        root = self._dir()
        if root is None:
            return _error(
                "not_configured",
                "ultrathink loop state dir is not configured "
                "(set ULTRATHINK_LOOP_STATE_DIR)",
            )
        found: list[tuple[float, str]] = []
        for path in root.glob("*.json"):
            stem = path.name[: -len(".json")]
            if not _SESSION_ID_RE.match(stem):
                continue
            try:
                found.append((path.stat().st_mtime, stem))
            except OSError:
                continue
        found.sort(reverse=True)
        sessions = []
        for _, session_id in found[: min(limit, _MAX_LIST_LIMIT)]:
            pointer, plan = self._load(session_id)
            sessions.append(self._summary(session_id, pointer, plan))
        return {"ok": True, "sessions": sessions}

    def session_get(self, session_id: str, include: str = "status") -> dict[str, Any]:
        """One session's status, plan, or graph. Pure file reads only."""
        session_id = _valid_session_id(session_id)
        if include not in _SESSION_INCLUDES:
            raise ValueError("include must be status, plan, or graph")
        root = self._dir()
        if root is None:
            return _error(
                "not_configured",
                "ultrathink loop state dir is not configured "
                "(set ULTRATHINK_LOOP_STATE_DIR)",
            )
        if not (root / f"{session_id}.json").is_file():
            return _error("not_found", f"no session {session_id}")
        _pointer, plan = self._load(session_id)
        result = plan.get("result") if isinstance(plan, dict) else None
        result = result if isinstance(result, dict) else {}
        graph = _graph_of(plan) if isinstance(plan, dict) else {}
        questions = result.get("questions")
        questions = questions if isinstance(questions, list) else []
        out: dict[str, Any] = {
            "ok": True,
            "sessionId": session_id,
            "status": result.get("status") or "no-plan",
            "mode": result.get("mode"),
            "hasPlan": plan is not None,
            "hasGraph": bool(graph),
            "pendingQuestions": len(questions),
        }
        if include == "plan":
            text = result.get("text")
            text = text if isinstance(text, str) else ""
            out["questions"] = questions
            out["text"] = text[:_PLAN_TEXT_CAP]
            out["textTruncated"] = len(text) > _PLAN_TEXT_CAP
        if include == "graph":
            out["counts"] = _counts_of(graph)
            out["nodes"] = graph.get("nodes") or []
            out["waves"] = graph.get("waves") or []
            out["edges"] = _edges_of(graph)
            out["truncated"] = bool(graph.get("truncated", False))
        return out


def register_ultrathink_tools(
    registry: ToolRegistry,
    client: UltrathinkClient,
    reader: UltrathinkLoopStateReader | None = None,
) -> list[str]:
    """Register the 9 ultrathink bridge tools. Writes need approval."""

    if reader is None:
        reader = UltrathinkLoopStateReader()

    def _wrap(fn, *args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except (ValueError, TypeError) as exc:
            return {"error": str(exc)}

    handlers: dict[str, Callable[..., Any]] = {
        "ult_status": lambda: _wrap(client.status),
        "ult_track_complete": lambda state: _wrap(client.track_complete, state),
        "ult_session_mark": lambda state, mark: _wrap(client.session_mark, state, mark),
        "ult_ship_assess": lambda state: _wrap(client.ship_assess, state),
        "ult_ship_pr": lambda state: _wrap(client.ship_pr, state),
        "ult_ship_review": lambda state: _wrap(client.ship_review, state),
        "ult_ship_merge": lambda state: _wrap(client.ship_merge, state),
        "ult_sessions_list": lambda limit=_DEFAULT_LIST_LIMIT: _wrap(
            reader.sessions_list, limit
        ),
        "ult_session_get": lambda session_id, include="status": _wrap(
            reader.session_get, session_id, include
        ),
    }
    if set(handlers) != set(ULT_TOOL_NAMES):
        raise RuntimeError("Ultrathink tool handlers drifted from ULT_TOOL_NAMES")
    for name in ULT_TOOL_NAMES:
        description, parameters = _SCHEMAS[name]
        registry.register(
            name,
            description,
            parameters,
            handlers[name],
            requires_approval=(name in APPROVAL_TOOLS),
        )
    return list(ULT_TOOL_NAMES)


def _object(properties: dict, required: list[str]) -> dict:
    return {"type": "object", "properties": properties, "required": required}


def _string(description: str) -> dict:
    return {"type": "string", "description": description}


_STATE = _string("Session state file path.")
_SCHEMAS: dict[str, tuple[str, dict]] = {
    "ult_status": ("Ultrathink planner status. Read-only.", _object({}, [])),
    "ult_track_complete": (
        "Finish tracker rows for one session. Requires approval.",
        _object({"state": _STATE}, ["state"]),
    ),
    "ult_session_mark": (
        "Mark one session kicked-off or synced. Requires approval.",
        _object(
            {"state": _STATE, "mark": _string("kicked-off or synced.")},
            ["state", "mark"],
        ),
    ),
    "ult_ship_assess": (
        "Assess ship readiness for one session. Read-only.",
        _object({"state": _STATE}, ["state"]),
    ),
    "ult_ship_pr": (
        "Push and open (or reuse) the ship PR. Requires approval.",
        _object({"state": _STATE}, ["state"]),
    ),
    "ult_ship_review": (
        "Run/resume the Greptile review. Requires approval.",
        _object({"state": _STATE}, ["state"]),
    ),
    "ult_ship_merge": (
        "Merge the reviewed PR when policy allows. Requires approval.",
        _object({"state": _STATE}, ["state"]),
    ),
    "ult_sessions_list": (
        "List client-loop planning sessions from the loop state dir. Read-only.",
        _object(
            {
                "limit": {
                    "type": "integer",
                    "description": "Max sessions to return, newest first.",
                }
            },
            [],
        ),
    ),
    "ult_session_get": (
        "Read one client-loop session's status, plan, or graph. Read-only.",
        _object(
            {
                "session_id": _string("Session id (UUID shape)."),
                "include": {
                    "type": "string",
                    "enum": list(_SESSION_INCLUDES),
                    "description": "status (default), plan, or graph.",
                },
            },
            ["session_id"],
        ),
    ),
}


__all__ = [
    "ULT_TOOL_NAMES",
    "UltrathinkClient",
    "UltrathinkContext",
    "UltrathinkLoopStateReader",
    "register_ultrathink_tools",
]
