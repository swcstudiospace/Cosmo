"""Swarm bridge: agent-swarm decomposition and Task Store tools.

Shells to an agent-swarm checkout's own scripts (``scripts/orch_plan.py``
and ``scripts/orch_status.py``) behind an injected runner, at the process
edge — the same pattern as the Ultrathink bridge, and the connection the
repository's SEED-003 seed prescribed (controller role via
orch_plan/orch_status; signing material never reaches Omega Prime).

Swarm is the decomposition and record layer: ``orch_plan`` turns a brief
into a task DAG (a pattern DAG, or one task per parallel slice), and the
Task Store carries each task's lifecycle and the X6 proof verdict. Swarm
never spawns Omega Prime's seats: the host spawns them (see
``omega_prime.agent.swarm_fanout``), and these tools record what the
seats actually did.

Configuration is ``SWARM_ROOT``: the agent-swarm checkout on this host.
Unset, every tool answers ``not_configured`` — no remote transport is
invented here. Input files for path-taking flags (dispatch plans, ingest
results) are bridge-owned: written under ``<root>/.swarm/results/`` by
this module, never a model-supplied path.
"""

from __future__ import annotations

import json
import re
import subprocess
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from omega_prime.tools.registry import ToolRegistry

SWARM_TOOL_NAMES = (
    "swarm_decompose",
    "swarm_dispatch",
    "swarm_transition",
    "swarm_ingest",
    "swarm_status",
    "swarm_verify",
)

APPROVAL_TOOLS = frozenset(
    {"swarm_decompose", "swarm_dispatch", "swarm_transition", "swarm_ingest"}
)

PATTERNS = (
    "feature",
    "hotfix",
    "dependency",
    "cloud-native",
    "cluster",
    "web3",
    "parallel",
)
RISK_CLASSES = ("low", "medium", "high")
PRIORITIES = ("P0", "P1", "P2", "P3")
TASK_STATES = (
    "CREATED",
    "VALIDATED",
    "PLANNED",
    "CLAIMED",
    "IN_PROGRESS",
    "IN_REVIEW",
    "CHANGES_REQUESTED",
    "APPROVED",
    "DONE",
    "BLOCKED",
    "FAILED",
    "RETRY",
    "ESCALATED",
    "CANCELLED",
)
RESULT_STATES = ("IN_PROGRESS", "IN_REVIEW", "FAILED", "BLOCKED")

_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
_SUFFIX_RE = re.compile(r"^(?!.*\.\.)[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_CAPABILITY_RE = re.compile(r"^[a-z][a-z0-9_.]{0,63}$")
_AGENT_RE = re.compile(r"^A(0[1-9]|[12][0-9]|30)$")
_SLICE_ID_RE = re.compile(r"^[a-z][a-z0-9-]{0,31}$")
OUTPUT_TAIL = 2000
MAX_INPUT_BYTES = 100_000


def _error(code: str, reason: str, **extra: Any) -> dict[str, Any]:
    return {"error": f"{code}: {reason}", **extra}


def _default_run(
    argv: list[str], timeout: int = 120, env: Mapping[str, str] | None = None
) -> dict[str, Any]:
    merged = None
    if env:
        import os

        merged = {**os.environ, **dict(env)}
    try:
        run = subprocess.run(
            argv, capture_output=True, text=True, timeout=timeout, env=merged
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return {"exit_code": 127, "stdout": "", "stderr": str(exc)}
    return {"exit_code": run.returncode, "stdout": run.stdout, "stderr": run.stderr}


def _default_write(path: Path, text: str) -> None:
    """Write atomically (temp file + rename): parallel bridge writers
    under one correlation must never see a half-written input file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.replace(path)


@dataclass
class SwarmContext:
    """Checkout root, runner, file writer, timeout, environment mapping."""

    root: str | Path = ""
    run: Any = None
    write: Any = None
    timeout: int = 240
    env: Mapping[str, str] = field(default_factory=dict)


class SwarmClient:
    """agent-swarm script verbs bound to one context.

    The argv shapes are the Omp extension's (``omp/src/tools.ts`` in the
    agent-swarm tree): ``--flag=value`` forms, inline brief text only,
    bridge-owned input files. Exit 1 from a script is its ``status:
    "fail"`` data and is returned as data; other non-zero exits are
    upstream errors.
    """

    def __init__(self, ctx: SwarmContext) -> None:
        self.ctx = ctx

    def _script(self, name: str) -> str | None:
        root = str(self.ctx.root or "")
        if not root:
            return None
        return str(Path(root) / "scripts" / name)

    def _call(self, script: str, args: list[str]) -> dict[str, Any]:
        exe = self._script(script)
        if exe is None:
            return _error(
                "not_configured", "agent-swarm checkout root is not configured"
            )
        run = self.ctx.run if self.ctx.run is not None else _default_run
        # Every script argv carries --root=<checkout> (the seam map's
        # contract: script modes are defined after --root=<git toplevel>).
        argv = ["python3", exe, f"--root={self.ctx.root}", *args]
        try:
            result = run(argv, self.ctx.timeout, env=dict(self.ctx.env) or None)
        except TypeError:
            result = run(argv, self.ctx.timeout)
        if not isinstance(result, dict):
            return _error("upstream_error", "runner returned no result")
        stdout = str(result.get("stdout") or "")
        if result.get("exit_code") not in (0, 1, 2):
            tail = str(result.get("stderr") or stdout)[-OUTPUT_TAIL:]
            return _error(
                "upstream_error",
                f"{script} exited {result.get('exit_code')}",
                output_tail=tail,
            )
        try:
            parsed = json.loads(stdout)
        except ValueError:
            if result.get("exit_code") != 0:
                tail = str(result.get("stderr") or stdout)[-OUTPUT_TAIL:]
                return _error(
                    "upstream_error",
                    f"{script} exited {result.get('exit_code')}",
                    output_tail=tail,
                )
            return {"ok": True, "output": stdout[-OUTPUT_TAIL:]}
        if isinstance(parsed, dict):
            return parsed
        return {"ok": True, "result": parsed}

    def _bridge_file(self, kind: str, key: str, payload: Any) -> str | None:
        """Write one bridge-owned input file under ``.swarm/results/``."""
        root = str(self.ctx.root or "")
        if not root:
            return None
        raw = json.dumps(payload)
        if len(raw.encode("utf-8")) > MAX_INPUT_BYTES:
            raise ValueError(f"{kind} payload exceeds {MAX_INPUT_BYTES} bytes")
        safe = re.sub(r"[^A-Za-z0-9._-]", "_", key)[:100]
        path = Path(root) / ".swarm" / "results" / f"{kind}-{safe}.json"
        write = self.ctx.write if self.ctx.write is not None else _default_write
        write(path, raw)
        return str(path)

    def decompose(
        self,
        brief: str,
        pattern: str,
        risk_class: str,
        correlation_id: str | None = None,
        prefix: str | None = None,
        priority: str | None = None,
        acceptance: list | None = None,
        slices: list | None = None,
        dry_run: bool = False,
    ) -> dict[str, Any]:
        """Decompose a brief into a Swarm task DAG via ``orch_plan``.

        This is Swarm's own decomposition surface: a pattern DAG, or —
        with ``slices`` — one task per parallel slice (disjoint blast
        radii), each assigned to its registry identity. Re-running the
        identical plan reuses it (Swarm decides; the result says so).
        """
        if not isinstance(brief, str) or not brief:
            raise ValueError("brief must be a non-empty string")
        if len(brief.encode("utf-8")) > MAX_INPUT_BYTES:
            raise ValueError(f"brief exceeds {MAX_INPUT_BYTES} bytes")
        if pattern not in PATTERNS:
            raise ValueError(f"pattern must be one of {PATTERNS}")
        if risk_class not in RISK_CLASSES:
            raise ValueError("risk_class must be low, medium or high")
        args = [
            f"--brief-text={brief}",
            f"--pattern={pattern}",
            f"--risk-class={risk_class}",
        ]
        if correlation_id is not None:
            args.append(
                f"--correlation-id={_require_id(correlation_id, 'correlation_id')}"
            )
        if prefix is not None:
            args.append(f"--prefix={_require_id(prefix, 'prefix')}")
        if priority is not None:
            if priority not in PRIORITIES:
                raise ValueError("priority must be P0, P1, P2 or P3")
            args.append(f"--priority={priority}")
        acceptance = acceptance or []
        if len(acceptance) > 50:
            raise ValueError("acceptance must be up to 50 strings")
        for item in acceptance:
            if not isinstance(item, str) or not (1 <= len(item) <= 500):
                raise ValueError("acceptance items must be 1..500 characters")
            args.append(f"--acceptance={item}")
        if slices is not None:
            _validate_slices(slices)
            raw = json.dumps(slices)
            if len(raw.encode("utf-8")) > MAX_INPUT_BYTES:
                raise ValueError(f"slices exceed {MAX_INPUT_BYTES} bytes")
            args.append(f"--slices-json={raw}")
        if dry_run:
            args.append("--dry-run")
        args.append("--json")
        return self._call("orch_plan.py", args)

    def dispatch(
        self,
        correlation_id: str,
        task_suffix: str,
        prefix: str,
        capability: str,
        agent_id: str,
        title: str,
        risk_class: str = "low",
        priority: str | None = None,
        acceptance: list | None = None,
        depends_on: list | None = None,
        dry_run: bool = False,
    ) -> dict[str, Any]:
        """Open exactly one task (custom-plan mode, ``gates: []``).

        The plan JSON is bridge-built and bridge-filed; the created task
        id is ``<prefix>-<task_suffix>`` and lands PLANNED, assigned to
        ``agent_id`` (Swarm refuses an agent that does not offer the
        capability).
        """
        corr = _require_id(correlation_id, "correlation_id")
        if not isinstance(task_suffix, str) or not _SUFFIX_RE.match(task_suffix):
            raise ValueError("task_suffix must be a safe id suffix")
        prefix = _require_id(prefix, "prefix")
        if not isinstance(capability, str) or not _CAPABILITY_RE.match(capability):
            raise ValueError("capability must look like docs.bundle")
        if not isinstance(agent_id, str) or not _AGENT_RE.match(agent_id):
            raise ValueError("agent_id must be a registry identity A01..A30")
        if not isinstance(title, str) or not (1 <= len(title) <= 200):
            raise ValueError("title must be 1..200 characters")
        if risk_class not in RISK_CLASSES:
            raise ValueError("risk_class must be low, medium or high")
        if priority is not None and priority not in PRIORITIES:
            raise ValueError("priority must be P0, P1, P2 or P3")
        acceptance = acceptance or []
        if len(acceptance) > 10 or any(
            not isinstance(a, str) or not (1 <= len(a) <= 200) for a in acceptance
        ):
            raise ValueError("acceptance must be up to 10 short strings")
        deps = depends_on or []
        if any(not isinstance(d, str) or not _ID_RE.match(d) for d in deps):
            raise ValueError("depends_on items must be task ids")
        if len(set(deps)) != len(deps):
            raise ValueError("depends_on must not contain duplicates")
        if f"{prefix}-{task_suffix}" in deps:
            raise ValueError("a task must not depend on itself")
        plan = {
            "tasks": [
                {
                    "id": task_suffix,
                    "capability": capability,
                    "agent": agent_id,
                    "title": title,
                    "depends_on": deps,
                    "gates": [],
                    "risk_class": risk_class,
                    "acceptance": acceptance,
                }
            ]
        }
        plan_path = self._bridge_file("dispatch", f"{corr}-{task_suffix}", plan)
        if plan_path is None:
            return _error(
                "not_configured", "agent-swarm checkout root is not configured"
            )
        args = [
            "--plan",
            plan_path,
            f"--correlation-id={corr}",
            f"--prefix={prefix}",
            f"--risk-class={risk_class}",
        ]
        if priority is not None:
            args.append(f"--priority={priority}")
        if dry_run:
            args.append("--dry-run")
        args.append("--json")
        return self._call("orch_plan.py", args)

    def transition(
        self, task_id: str, state: str, reason: str, dry_run: bool = False
    ) -> dict[str, Any]:
        """Move one task along ``LEGAL_TRANSITIONS`` (claim = CLAIMED)."""
        task_id = _require_id(task_id, "task_id")
        if state not in TASK_STATES:
            raise ValueError(f"state must be one of {TASK_STATES}")
        if not isinstance(reason, str) or not (1 <= len(reason) <= 500):
            raise ValueError("reason must be 1..500 characters")
        args = ["--transition", task_id, state, f"--reason={reason}"]
        if dry_run:
            args.append("--dry-run")
        args.append("--json")
        return self._call("orch_status.py", args)

    def ingest(self, task_id: str, result: dict) -> dict[str, Any]:
        """Apply one ``task.result`` v1 and reconcile its correlation."""
        task_id = _require_id(task_id, "task_id")
        if not isinstance(result, dict):
            raise ValueError("result must be a task.result v1 object")
        if result.get("task_id", task_id) != task_id:
            raise ValueError("result.task_id must equal task_id")
        if result.get("state") not in RESULT_STATES:
            raise ValueError(f"result.state must be one of {RESULT_STATES}")
        result = {**result, "task_id": task_id}
        result_path = self._bridge_file("ingest", task_id, result)
        if result_path is None:
            return _error(
                "not_configured", "agent-swarm checkout root is not configured"
            )
        return self._call(
            "orch_status.py",
            [f"--task-id={task_id}", f"--ingest={result_path}", "--json"],
        )

    def status(self, correlation_id: str | None = None) -> dict[str, Any]:
        """Per-task states, gates and verdicts for one correlation."""
        args: list[str] = []
        if correlation_id is not None:
            args.append(
                f"--correlation-id={_require_id(correlation_id, 'correlation_id')}"
            )
        args.append("--json")
        return self._call("orch_status.py", args)

    def verify(self, correlation_id: str) -> dict[str, Any]:
        """The X6 proof verdict for one correlation. Read-only."""
        corr = _require_id(correlation_id, "correlation_id")
        return self._call("orch_status.py", ["--verify", corr, "--json"])


def _require_id(value: Any, name: str) -> str:
    if not isinstance(value, str) or not _ID_RE.match(value) or ".." in value:
        raise ValueError(f"{name} must be a safe id")
    return value


def _validate_slices(slices: Any) -> None:
    if not isinstance(slices, list) or not (2 <= len(slices) <= 32):
        raise ValueError("slices must be a list of 2..32 slice objects")
    for item in slices:
        if not isinstance(item, dict) or not set(item) <= {
            "id",
            "paths",
            "agent",
            "capability",
            "title",
            "acceptance",
        }:
            raise ValueError(
                "each slice may carry only id, paths, agent, capability, "
                "title, acceptance"
            )
        if not isinstance(item.get("id"), str) or not _SLICE_ID_RE.match(item["id"]):
            raise ValueError("slice.id must match ^[a-z][a-z0-9-]{0,31}$")
        paths = item.get("paths")
        if (
            not isinstance(paths, list)
            or not (1 <= len(paths) <= 64)
            or any(not isinstance(p, str) or not (1 <= len(p) <= 1000) for p in paths)
        ):
            raise ValueError("slice.paths must be 1..64 non-empty strings")
        agent = item.get("agent")
        if agent is not None and not (
            isinstance(agent, str) and (_AGENT_RE.match(agent) or _ID_RE.match(agent))
        ):
            raise ValueError("slice.agent must be a registry identity or slug")
        capability = item.get("capability")
        if capability is not None and not (
            isinstance(capability, str) and _CAPABILITY_RE.match(capability)
        ):
            raise ValueError("slice.capability must look like docs.bundle")
        title = item.get("title")
        if title is not None and not (
            isinstance(title, str) and 1 <= len(title) <= 200
        ):
            raise ValueError("slice.title must be 1..200 characters")
        acc = item.get("acceptance")
        if acc is not None and (
            not isinstance(acc, list)
            or len(acc) > 10
            or any(not isinstance(a, str) or not (1 <= len(a) <= 200) for a in acc)
        ):
            raise ValueError("slice.acceptance must be up to 10 short strings")


def register_swarm_tools(registry: ToolRegistry, client: SwarmClient) -> list[str]:
    """Register the 6 swarm bridge tools. Writes need approval."""

    def _wrap(fn, *args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except (ValueError, TypeError, OSError) as exc:
            return {"error": str(exc)}

    handlers: dict[str, Callable[..., Any]] = {
        "swarm_decompose": lambda **kw: _wrap(client.decompose, **kw),
        "swarm_dispatch": lambda **kw: _wrap(client.dispatch, **kw),
        "swarm_transition": lambda **kw: _wrap(client.transition, **kw),
        "swarm_ingest": lambda **kw: _wrap(client.ingest, **kw),
        "swarm_status": lambda **kw: _wrap(client.status, **kw),
        "swarm_verify": lambda **kw: _wrap(client.verify, **kw),
    }
    if set(handlers) != set(SWARM_TOOL_NAMES):
        raise RuntimeError("swarm tool handlers drifted from SWARM_TOOL_NAMES")
    for name in SWARM_TOOL_NAMES:
        description, parameters = _SCHEMAS[name]
        registry.register(
            name,
            description,
            parameters,
            handlers[name],
            requires_approval=(name in APPROVAL_TOOLS),
        )
    return list(SWARM_TOOL_NAMES)


def _object(properties: dict, required: list[str]) -> dict:
    return {"type": "object", "properties": properties, "required": required}


def _string(description: str) -> dict:
    return {"type": "string", "description": description}


def _strings(description: str) -> dict:
    return {"type": "array", "description": description, "items": {"type": "string"}}


_CORR = _string("Correlation id grouping the run's tasks.")
_SCHEMAS: dict[str, tuple[str, dict]] = {
    "swarm_decompose": (
        "Decompose a brief into a Swarm task DAG (orch_plan pattern DAG, "
        "or one task per parallel slice), each task assigned to a "
        "registry identity under one correlation. Requires approval.",
        _object(
            {
                "brief": _string("The brief text itself, never a path."),
                "pattern": _string(
                    "One of feature, hotfix, dependency, cloud-native, "
                    "cluster, web3, parallel."
                ),
                "risk_class": _string("low, medium or high."),
                "correlation_id": _CORR,
                "prefix": _string("Task id prefix."),
                "priority": _string("P0, P1, P2 or P3."),
                "acceptance": _strings("Acceptance criteria."),
                "slices": {
                    "type": "array",
                    "description": (
                        "Parallel slices: 2..32 objects with id, paths, "
                        "and optional agent, capability, title, acceptance."
                    ),
                    "items": {"type": "object"},
                },
                "dry_run": {"type": "boolean", "description": "Plan only."},
            },
            ["brief", "pattern", "risk_class"],
        ),
    ),
    "swarm_dispatch": (
        "Open exactly one Swarm task under a correlation, assigned to a "
        "registry identity (A01..A30) that offers the capability. The "
        "task lands PLANNED. Requires approval.",
        _object(
            {
                "correlation_id": _CORR,
                "task_suffix": _string(
                    "Row id; the task id is <prefix>-<task_suffix>."
                ),
                "prefix": _string("Task id prefix."),
                "capability": _string(
                    "Capability the agent must offer, e.g. docs.bundle."
                ),
                "agent_id": _string("Registry identity, A01..A30."),
                "title": _string("Task title."),
                "risk_class": _string("low, medium or high."),
                "priority": _string("P0, P1, P2 or P3."),
                "acceptance": _strings("Up to 10 acceptance strings."),
                "depends_on": _strings("Task ids this task depends on."),
                "dry_run": {"type": "boolean", "description": "Plan only."},
            },
            [
                "correlation_id",
                "task_suffix",
                "prefix",
                "capability",
                "agent_id",
                "title",
            ],
        ),
    ),
    "swarm_transition": (
        "Move one Swarm task to a new lifecycle state (claim is the "
        "transition to CLAIMED). Swarm enforces legal transitions and "
        "audits the reason. Requires approval.",
        _object(
            {
                "task_id": _string("Task id."),
                "state": _string("One of the 14 Task Store states."),
                "reason": _string("Why, recorded on the transition."),
                "dry_run": {"type": "boolean", "description": "Validate only."},
            },
            ["task_id", "state", "reason"],
        ),
    ),
    "swarm_ingest": (
        "Apply one task.result v1 for a task and reconcile its "
        "correlation (a task with no unsatisfied gates closes to DONE). "
        "Requires approval.",
        _object(
            {
                "task_id": _string("Task id."),
                "result": {
                    "type": "object",
                    "description": (
                        "task.result v1: task_id, state (IN_PROGRESS, "
                        "IN_REVIEW, FAILED or BLOCKED), optional outputs, "
                        "metrics, summary_md, needs, error."
                    ),
                },
            },
            ["task_id", "result"],
        ),
    ),
    "swarm_status": (
        "Per-task states, gates and verdicts for one correlation "
        "(default: latest). Read-only.",
        _object({"correlation_id": _CORR}, []),
    ),
    "swarm_verify": (
        "The X6 proof verdict for one correlation. Read-only; never writes state.",
        _object({"correlation_id": _CORR}, ["correlation_id"]),
    ),
}


__all__ = [
    "APPROVAL_TOOLS",
    "PATTERNS",
    "SWARM_TOOL_NAMES",
    "SwarmClient",
    "SwarmContext",
    "register_swarm_tools",
]
