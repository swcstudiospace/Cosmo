"""Swarm workpools — the harness's pool projection over Swarm (design §3).

A **workpool** is a harness-side projection, never a server-side
object (Swarm has no pool object and this module does not invent
one): one Swarm correlation id, a versioned manifest, and one
continuum node per work unit on the pool's graph. The binding
``node_id <-> task_id`` is recorded at dispatch time; a unit is
dispatched exactly once (the harness's propose step precedes
dispatch; a re-dispatch is a new node, per kernel §2).

The surface is the programme's admitted boundary only — reads
``swarm_live`` / ``swarm_status`` / ``swarm_verify`` / ``swarm_state``;
writes ``swarm_dispatch`` / ``swarm_transition`` / ``swarm_ingest`` —
reached through the swarm connector helper
(``custom.swarm/bin/swarm-status.py``), the same seam the connector
doc defines. Signed assignment (``swarm_assignment``) and gate
verdicts (``swarm_gate``) stay blocked for this programme and are
neither used nor assumed: pool completion does not need them,
because with ``gates: []`` the store's own reconcile moves
APPROVED -> DONE after a ``task.result`` v1 ingest, and the proof
verdict is *read* via ``swarm_verify`` (X6) — the harness reads
verdicts, it never states one.

Every ``swarm_transition`` the pool drives carries a reason (a
transition without a reason is not a harness transition, §3.4).
LAND of a pool node enforces the §3.5 four-part rule: the task reads
DONE, the correlation's X6 verdict is present, the harness writes
its §7.3-shaped evidence receipt citing ``task_id`` + correlation,
and the evidence ref resolves through the ops layer's two-layer
guard. Swarm never spawns executors for the pool: the executing
session is a Muse session working under the registry identity
recorded as the unit's ``agent_id``; Swarm is where the record of
that work lives.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from dataclasses import dataclass, field
from datetime import date
from pathlib import Path
from typing import Any, Protocol

from . import receipts as receipt_mod
from .ops import ContinuumOps
from .seam import STATES

__all__ = [
    "LEGAL_TRANSITIONS",
    "MANIFEST_VERSION",
    "RESULT_STATES",
    "SWARM_STATES",
    "SWARM_TO_CONTINUUM",
    "HelperSwarmClient",
    "PoolError",
    "PoolLandError",
    "PoolManifest",
    "PoolSyncError",
    "SwarmCallError",
    "SwarmClient",
    "UnitSpec",
    "Workpool",
    "correlation_for",
    "plan_sync_events",
]

MANIFEST_VERSION = "1.0.0"

#: The 14 Swarm task states (``swarm/taskstore.py`` TaskState).
SWARM_STATES: frozenset[str] = frozenset({
    "CREATED", "VALIDATED", "PLANNED", "CLAIMED", "IN_PROGRESS",
    "IN_REVIEW", "CHANGES_REQUESTED", "APPROVED", "DONE", "BLOCKED",
    "FAILED", "RETRY", "ESCALATED", "CANCELLED",
})

#: Legal moves, mirrored from ``swarm/taskstore.py`` LEGAL_TRANSITIONS.
#: Swarm's Python is the enforcer; the mirror exists so the pool can
#: pre-flight a move and fail with a pool-shaped error, and so test
#: fakes enforce the same machine.
LEGAL_TRANSITIONS: dict[str, frozenset[str]] = {
    "CREATED": frozenset({"VALIDATED", "CANCELLED"}),
    "VALIDATED": frozenset({"PLANNED", "BLOCKED", "CANCELLED"}),
    "PLANNED": frozenset({"CLAIMED", "BLOCKED", "FAILED", "CANCELLED"}),
    "CLAIMED": frozenset({"IN_PROGRESS", "FAILED", "RETRY", "BLOCKED",
                          "CANCELLED"}),
    "IN_PROGRESS": frozenset({"IN_REVIEW", "FAILED", "RETRY", "BLOCKED",
                              "CANCELLED"}),
    "IN_REVIEW": frozenset({"APPROVED", "CHANGES_REQUESTED", "FAILED",
                            "CANCELLED"}),
    "CHANGES_REQUESTED": frozenset({"IN_PROGRESS", "ESCALATED", "CANCELLED"}),
    "APPROVED": frozenset({"DONE", "CANCELLED"}),
    "BLOCKED": frozenset({"PLANNED", "CLAIMED", "CANCELLED", "ESCALATED"}),
    "FAILED": frozenset({"RETRY", "ESCALATED", "CANCELLED"}),
    "RETRY": frozenset({"PLANNED", "CLAIMED", "ESCALATED"}),
    "ESCALATED": frozenset({"PLANNED", "CANCELLED"}),
    "DONE": frozenset(),
    "CANCELLED": frozenset(),
}

#: Swarm state -> continuum state (design §3.4). DONE maps to landed
#: but sync never lands a node: landing is ``land_unit``'s guarded
#: act (§3.5), so sync stops at active and records ``swarm_done``.
SWARM_TO_CONTINUUM: dict[str, str] = {
    "CREATED": "proposed",
    "VALIDATED": "proposed",
    "PLANNED": "proposed",
    "CLAIMED": "active",
    "IN_PROGRESS": "active",
    "IN_REVIEW": "active",
    "APPROVED": "active",
    "DONE": "landed",
    "BLOCKED": "held",
    "CHANGES_REQUESTED": "held",
    "FAILED": "held",
    "RETRY": "held",
    "ESCALATED": "gated",
    "CANCELLED": "held",
}

#: Which continuum event realises a held target, by Swarm state.
_HOLD_EVENT: dict[str, str] = {
    "BLOCKED": "BLOCK",
    "CHANGES_REQUESTED": "HOLD",
    "FAILED": "HOLD",
    "RETRY": "HOLD",
    "CANCELLED": "HOLD",
}

#: task.result v1 states the ingest seam accepts.
RESULT_STATES: frozenset[str] = frozenset(
    {"IN_PROGRESS", "IN_REVIEW", "FAILED", "BLOCKED"})


class PoolError(RuntimeError):
    """A pool-level refusal (bad shape, double dispatch, unknown unit)."""


class PoolSyncError(PoolError):
    """Swarm and the continuum disagree in a shape sync cannot converge."""


class PoolLandError(PoolError):
    """One leg of the §3.5 LAND rule is not satisfied."""


class SwarmCallError(RuntimeError):
    """The connector helper call failed; carries the script's verdict."""

    def __init__(self, tool: str, message: str, payload: Any = None):
        super().__init__(f"{tool}: {message}")
        self.tool = tool
        self.payload = payload


# ----------------------------------------------------------------------
# Swarm client — the admitted surface, via the connector helper
# ----------------------------------------------------------------------

class SwarmClient(Protocol):
    """The admitted Swarm surface as the pool consumes it."""

    def dispatch(self, *, correlation_id: str, task_suffix: str,
                 prefix: str, capability: str, agent_id: str, title: str,
                 risk_class: str = "low", priority: str | None = None,
                 acceptance: list[str] | None = None,
                 dry_run: bool = False) -> dict[str, Any]: ...

    def transition(self, task_id: str, state: str, reason: str,
                   dry_run: bool = False) -> dict[str, Any]: ...

    def ingest(self, task_id: str, result: dict[str, Any]) -> dict[str, Any]: ...

    def status(self, correlation_id: str) -> dict[str, Any]: ...

    def verify(self, correlation_id: str) -> dict[str, Any]: ...

    def live(self) -> dict[str, Any]: ...

    def state(self) -> dict[str, Any]: ...


_DEFAULT_HELPER = "~/workspace/custom-connectors/custom.swarm/bin/swarm-status.py"


class HelperSwarmClient:
    """Swarm via the connector helper subprocess (the connector's seam).

    Mirrors the substrate bridge pattern: the helper path comes from
    ``OMEGA_SWARM_HELPER`` when set, else the estate's connector
    helper. JSON-returning tools are parsed; ``swarm_verify`` returns
    the X6 verdict as text and is wrapped as ``{"raw": ...}``.
    """

    def __init__(self, helper: str | None = None, *,
                 timeout: float = 180.0):
        self.helper = os.path.expanduser(
            helper or os.environ.get("OMEGA_SWARM_HELPER") or _DEFAULT_HELPER)
        self.timeout = timeout

    def _call(self, tool: str, arguments: dict[str, Any]) -> dict[str, Any]:
        argv = [sys.executable, self.helper, "call-tool", "--name", tool,
                "--arguments", json.dumps(arguments)]
        try:
            proc = subprocess.run(argv, capture_output=True, text=True,
                                  timeout=self.timeout)
        except subprocess.TimeoutExpired as exc:
            raise SwarmCallError(
                tool, f"helper call exceeded {self.timeout}s") from exc
        out = (proc.stdout or "").strip()
        if proc.returncode != 0:
            raise SwarmCallError(
                tool, f"helper exit {proc.returncode}: "
                      f"{out[:400] or (proc.stderr or '')[:400]}")
        try:
            parsed = json.loads(out)
        except json.JSONDecodeError:
            return {"raw": out}
        if isinstance(parsed, dict) and parsed.get("status") == "fail":
            raise SwarmCallError(tool, f"script verdict fail: "
                                       f"{str(parsed)[:400]}", payload=parsed)
        return parsed if isinstance(parsed, dict) else {"raw": parsed}

    def dispatch(self, *, correlation_id: str, task_suffix: str,
                 prefix: str, capability: str, agent_id: str, title: str,
                 risk_class: str = "low", priority: str | None = None,
                 acceptance: list[str] | None = None,
                 dry_run: bool = False) -> dict[str, Any]:
        args: dict[str, Any] = {
            "correlation_id": correlation_id, "task_suffix": task_suffix,
            "prefix": prefix, "capability": capability,
            "agent_id": agent_id, "title": title,
            "risk_class": risk_class, "dry_run": dry_run}
        if priority is not None:
            args["priority"] = priority
        if acceptance:
            args["acceptance"] = list(acceptance)
        return self._call("swarm_dispatch", args)

    def transition(self, task_id: str, state: str, reason: str,
                   dry_run: bool = False) -> dict[str, Any]:
        if state not in SWARM_STATES:
            raise SwarmCallError("swarm_transition",
                                 f"unknown swarm state {state!r}")
        if not reason or not reason.strip():
            raise SwarmCallError(
                "swarm_transition",
                "a harness transition always carries a reason (§3.4)")
        return self._call("swarm_transition", {
            "task_id": task_id, "state": state, "reason": reason,
            "dry_run": dry_run})

    def ingest(self, task_id: str, result: dict[str, Any]) -> dict[str, Any]:
        return self._call("swarm_ingest", {"task_id": task_id,
                                           "result": result})

    def status(self, correlation_id: str) -> dict[str, Any]:
        return self._call("swarm_status", {"correlation_id": correlation_id})

    def verify(self, correlation_id: str) -> dict[str, Any]:
        return self._call("swarm_verify", {"correlation_id": correlation_id})

    def live(self) -> dict[str, Any]:
        return self._call("swarm_live", {})

    def state(self) -> dict[str, Any]:
        return self._call("swarm_state", {})


# ----------------------------------------------------------------------
# Manifest — the pool's registration record (harness-side, versioned)
# ----------------------------------------------------------------------

def correlation_for(slug: str, on: date | None = None) -> str:
    """Pool correlation naming (§3.2): ``muse-harness-<slug>-<yyyymmdd>``."""
    return f"muse-harness-{slug}-{(on or date.today()):%Y%m%d}"


@dataclass
class UnitSpec:
    suffix: str
    title: str
    capability: str
    agent_id: str
    risk_class: str = "low"
    priority: str | None = None
    acceptance: list[str] = field(default_factory=list)

    def task_id(self, prefix: str) -> str:
        return f"{prefix}-{self.suffix}"

    def to_dict(self) -> dict[str, Any]:
        return {"suffix": self.suffix, "title": self.title,
                "capability": self.capability, "agent_id": self.agent_id,
                "risk_class": self.risk_class, "priority": self.priority,
                "acceptance": list(self.acceptance)}

    @classmethod
    def from_dict(cls, row: dict[str, Any]) -> UnitSpec:
        return cls(suffix=row["suffix"], title=row["title"],
                   capability=row["capability"], agent_id=row["agent_id"],
                   risk_class=row.get("risk_class", "low"),
                   priority=row.get("priority"),
                   acceptance=list(row.get("acceptance") or []))


@dataclass
class PoolManifest:
    """The pool definition (§3.2): identity, bounds, unit roster."""

    slug: str
    prefix: str
    correlation_id: str
    version: str = MANIFEST_VERSION
    capabilities: list[str] = field(default_factory=list)
    agents: list[str] = field(default_factory=list)
    risk_ceiling: str = "low"
    priority_default: str = "P2"
    units: list[UnitSpec] = field(default_factory=list)

    @property
    def pool_id(self) -> str:
        """The pool is a graph; its graph id is the correlation id."""
        return self.correlation_id

    def add_unit(self, spec: UnitSpec) -> UnitSpec:
        if any(u.suffix == spec.suffix for u in self.units):
            raise PoolError(f"unit {spec.suffix!r} already in manifest")
        if spec.risk_class not in ("low", "medium", "high"):
            raise PoolError(f"unknown risk class {spec.risk_class!r}")
        order = {"low": 0, "medium": 1, "high": 2}
        if order[spec.risk_class] > order[self.risk_ceiling]:
            raise PoolError(
                f"unit risk {spec.risk_class} exceeds pool ceiling "
                f"{self.risk_ceiling}")
        self.units.append(spec)
        if spec.capability not in self.capabilities:
            self.capabilities.append(spec.capability)
        if spec.agent_id not in self.agents:
            self.agents.append(spec.agent_id)
        return spec

    def unit(self, suffix: str) -> UnitSpec:
        for u in self.units:
            if u.suffix == suffix:
                return u
        raise PoolError(f"no unit {suffix!r} in pool manifest")

    def to_dict(self) -> dict[str, Any]:
        return {"manifest_version": self.version, "slug": self.slug,
                "prefix": self.prefix, "correlation_id": self.correlation_id,
                "pool_id": self.pool_id, "risk_ceiling": self.risk_ceiling,
                "priority_default": self.priority_default,
                "capabilities": list(self.capabilities),
                "agents": list(self.agents),
                "units": [u.to_dict() for u in self.units]}

    @classmethod
    def from_dict(cls, row: dict[str, Any]) -> PoolManifest:
        m = cls(slug=row["slug"], prefix=row["prefix"],
                correlation_id=row["correlation_id"],
                version=row.get("manifest_version", MANIFEST_VERSION),
                risk_ceiling=row.get("risk_ceiling", "low"),
                priority_default=row.get("priority_default", "P2"))
        for u in row.get("units") or []:
            m.add_unit(UnitSpec.from_dict(u))
        return m

    def save(self, path: str | Path) -> Path:
        p = Path(path)
        p.write_text(json.dumps(self.to_dict(), indent=2) + "\n",
                     encoding="utf-8")
        return p

    @classmethod
    def load(cls, path: str | Path) -> PoolManifest:
        return cls.from_dict(json.loads(Path(path).read_text(encoding="utf-8")))


# ----------------------------------------------------------------------
# Sync — Swarm state converged onto the continuum machine
# ----------------------------------------------------------------------

def plan_sync_events(node_state: str, swarm_state: str, *,
                     hold_origin: str | None = None) -> list[str]:
    """The continuum events that converge ``node_state`` onto the
    continuum image of ``swarm_state`` (design §3.4).

    Pure and total over the shapes the pool can produce; shapes that
    cannot converge raise :class:`PoolSyncError` rather than guessing.
    DONE is not handled here — sync never lands (see ``land_unit``).
    A Swarm re-plan (PLANNED after the node already activated) does
    not un-activate the node: activation is a recorded fact, and the
    node's history is the truth.
    """
    if swarm_state not in SWARM_STATES:
        raise PoolSyncError(f"unknown swarm state {swarm_state!r}")
    if node_state not in STATES:
        raise PoolSyncError(f"unknown continuum state {node_state!r}")
    if node_state == "landed":
        raise PoolSyncError(
            f"landed is final; swarm state {swarm_state} cannot move it")
    if swarm_state == "DONE":
        return []  # landable, not landed: land_unit owns the LAND
    target = SWARM_TO_CONTINUUM[swarm_state]
    if target == "held":
        if node_state == "held":
            return []
        if node_state in ("active", "gated"):
            return [_HOLD_EVENT[swarm_state]]
        raise PoolSyncError(
            f"swarm {swarm_state} (held) cannot converge a "
            f"{node_state} node: pool discipline activates a unit "
            f"before it can hold")
    if target == "gated":
        if node_state == "gated":
            return []
        if node_state == "active":
            return ["GATE"]
        if node_state == "held":
            # RESUME returns to the recorded origin; only an origin of
            # active can then take GATE.
            if hold_origin == "gated":
                return ["RESUME"]
            if hold_origin == "active":
                return ["RESUME", "GATE"]
            raise PoolSyncError(
                f"swarm ESCALATED cannot converge a held node with "
                f"origin {hold_origin!r}")
        raise PoolSyncError(
            "swarm ESCALATED cannot converge a proposed node: pool "
            "discipline activates a unit before it can escalate")
    if target == "active":
        if node_state == "active":
            return []
        if node_state == "proposed":
            return ["ACTIVATE"]
        if node_state == "held":
            return ["RESUME"]
        if node_state == "gated":
            # The escalation was answered on the Swarm side
            # (ESCALATED -> PLANNED -> CLAIMED): the gate answer is
            # recorded as GATE_APPROVE so the question's history
            # closes on the node as it does in the store.
            return ["GATE_APPROVE"]
    if target == "proposed":
        if node_state == "proposed":
            return []
        if node_state == "active":
            return []  # swarm re-plan; activation stands (see docstring)
        if node_state == "held":
            return ["RESUME"]  # back to the recorded origin
        if node_state == "gated":
            return ["GATE_APPROVE"]
    raise PoolSyncError(  # pragma: no cover - exhausted above
        f"no convergence from {node_state} to swarm {swarm_state}")


# ----------------------------------------------------------------------
# The workpool
# ----------------------------------------------------------------------

class Workpool:
    """A pool projection driven through the harness operations.

    ``ops`` is the harness's :class:`ContinuumOps` (a
    ``HarnessService`` is accepted and unwrapped). All continuum
    movement goes through the ops layer — operator principal, seam
    driver discipline, §7.3 receipts — never around it.
    """

    def __init__(self, ops: ContinuumOps | Any, client: SwarmClient,
                 manifest: PoolManifest, *, principal: str = "operator"):
        self.ops: ContinuumOps = getattr(ops, "ops", ops)
        self.client = client
        self.manifest = manifest
        self.principal = principal

    # -- registration ----------------------------------------------------
    def _node(self, task_id: str):
        return self.ops.binding.get_node(task_id)

    def register_unit(self, spec: UnitSpec) -> dict[str, Any]:
        """Propose the unit's node (propose precedes dispatch, §3.3)."""
        self.manifest.add_unit(spec)
        task_id = spec.task_id(self.manifest.prefix)
        view = self.ops.propose(
            self.principal, graph_id=self.manifest.pool_id,
            node_id=task_id, kind="abstract", surface="swarm",
            surface_id=task_id)
        node = self._node(task_id)
        node.meta["unit"] = spec.to_dict()
        node.meta["correlation_id"] = self.manifest.correlation_id
        node.meta["dispatched"] = False
        return view

    def adopt_unit(self, spec: UnitSpec) -> dict[str, Any]:
        """Project a node over a task that already exists in the store.

        The pool is a projection (§3.2): a task dispatched before the
        projection was built (e.g. recorded directly through the
        connector at wave start) is adopted by proposing its node and
        syncing from the store's current state.
        """
        task = self._task(spec.task_id(self.manifest.prefix))
        if task is None:
            raise PoolError(
                f"cannot adopt {spec.task_id(self.manifest.prefix)}: "
                f"no such task in the store")
        view = self.register_unit(spec)
        self._node(spec.task_id(self.manifest.prefix)).meta["dispatched"] = True
        self.sync_unit(spec.task_id(self.manifest.prefix))
        return view

    # -- dispatch ----------------------------------------------------------
    def dispatch_unit(self, task_id: str) -> dict[str, Any]:
        node = self._node(task_id)
        if node.meta.get("dispatched"):
            raise PoolError(
                f"{task_id} already dispatched: a unit is dispatched "
                f"exactly once (a re-dispatch is a new node)")
        spec = UnitSpec.from_dict(node.meta["unit"])
        out = self.client.dispatch(
            correlation_id=self.manifest.correlation_id,
            task_suffix=spec.suffix, prefix=self.manifest.prefix,
            capability=spec.capability, agent_id=spec.agent_id,
            title=spec.title, risk_class=spec.risk_class,
            priority=spec.priority or self.manifest.priority_default,
            acceptance=list(spec.acceptance) or None)
        node.meta["dispatched"] = True
        self.sync_unit(task_id)
        return out

    # -- store reads ---------------------------------------------------------
    def _task(self, task_id: str) -> dict[str, Any] | None:
        status = self.client.status(self.manifest.correlation_id)
        for row in status.get("tasks") or []:
            if row.get("task_id") == task_id:
                return row
        return None

    def task_state(self, task_id: str) -> str:
        task = self._task(task_id)
        if task is None:
            raise PoolError(f"no task {task_id} in the store")
        return str(task["state"])

    def verify_pool(self) -> dict[str, Any]:
        """The correlation's X6 proof verdict, read — never stated."""
        try:
            out = self.client.verify(self.manifest.correlation_id)
        except SwarmCallError as exc:
            return {"correlation_id": self.manifest.correlation_id,
                    "present": False, "raw": "", "error": str(exc)}
        raw = str(out.get("raw") or "")
        present = ("proof verdict" in raw
                   and self.manifest.correlation_id in raw)
        return {"correlation_id": self.manifest.correlation_id,
                "present": present, "raw": raw}

    # -- transitions -----------------------------------------------------
    def transition_unit(self, task_id: str, state: str, reason: str,
                        *, question: str = "") -> dict[str, Any]:
        """Drive one legal Swarm transition (reason always supplied),
        then converge the node."""
        current = self.task_state(task_id)
        if state not in LEGAL_TRANSITIONS.get(current, frozenset()):
            raise PoolError(
                f"swarm transition {current} -> {state} is not legal "
                f"for {task_id}")
        out = self.client.transition(task_id, state, reason)
        self.sync_unit(task_id, reason=reason, question=question)
        return out

    def claim_unit(self, task_id: str, reason: str) -> dict[str, Any]:
        return self.transition_unit(task_id, "CLAIMED", reason)

    def start_unit(self, task_id: str, reason: str) -> dict[str, Any]:
        return self.transition_unit(task_id, "IN_PROGRESS", reason)

    def block_unit(self, task_id: str, reason: str) -> dict[str, Any]:
        return self.transition_unit(task_id, "BLOCKED", reason)

    def release_unit(self, task_id: str, reason: str) -> dict[str, Any]:
        """BLOCKED -> CLAIMED: the block clears and the node resumes
        to its recorded origin."""
        return self.transition_unit(task_id, "CLAIMED", reason)

    def escalate_unit(self, task_id: str, question: str) -> dict[str, Any]:
        """ESCALATED (legal from CHANGES_REQUESTED / FAILED / BLOCKED /
        RETRY): the node gates with the escalation question (§3.4)."""
        return self.transition_unit(task_id, "ESCALATED", question,
                                    question=question)

    def cancel_unit(self, task_id: str, reason: str) -> dict[str, Any]:
        """CANCELLED: the node stays held, reason cancelled-superseded;
        never landed, never deleted (§3.4)."""
        return self.transition_unit(task_id, "CANCELLED", reason)

    # -- results -----------------------------------------------------------
    def submit_result(self, task_id: str, *, summary_md: str,
                      state: str = "IN_REVIEW",
                      outputs: list | None = None,
                      metrics: dict | None = None,
                      needs: list | None = None,
                      error: str | None = None) -> dict[str, Any]:
        """Ingest a ``task.result`` v1 for the unit, then sync.

        With ``gates: []`` the store's reconcile moves an accepted
        IN_REVIEW result APPROVED -> DONE itself (§3.5); sync records
        that as landable and ``land_unit`` performs the guarded LAND.
        """
        if state not in RESULT_STATES:
            raise PoolError(f"task.result state {state!r} not in "
                            f"{sorted(RESULT_STATES)}")
        # task.result v1: outputs[] entries are objects
        # ({kind, uri, version, digest}); a bare path string from a
        # caller is normalised to a file output object.
        normalised = [
            o if isinstance(o, dict) else {"kind": "file", "uri": str(o)}
            for o in (outputs or [])]
        result: dict[str, Any] = {"task_id": task_id, "state": state,
                                  "summary_md": summary_md,
                                  "outputs": normalised,
                                  "metrics": dict(metrics or {})}
        if needs is not None:
            result["needs"] = list(needs)
        if error is not None:
            result["error"] = error
        out = self.client.ingest(task_id, result)
        self.sync_unit(task_id)
        return out

    # -- sync ----------------------------------------------------------------
    def sync_unit(self, task_id: str, *, reason: str = "",
                  question: str = "") -> dict[str, Any]:
        """Converge the node onto the task's current Swarm state."""
        node = self._node(task_id)
        swarm_state = self.task_state(task_id)
        node.meta["swarm_state"] = swarm_state
        if swarm_state == "DONE":
            node.meta["swarm_done"] = True
            return node.view()
        events = plan_sync_events(
            node.machine.state, swarm_state,
            hold_origin=node.machine.hold_origin)
        for event in events:
            if event == "GATE":
                self.ops.gate(self.principal, task_id,
                              question or node.meta.get("escalation_question")
                              or f"{task_id} escalated in Swarm — "
                                 f"operator decision required")
            elif event in ("HOLD", "BLOCK"):
                why = reason or {
                    "BLOCKED": "blocked in Swarm",
                    "CHANGES_REQUESTED": "changes requested in Swarm review",
                    "FAILED": "failed in Swarm",
                    "RETRY": "retry requested in Swarm",
                    "CANCELLED": "cancelled-superseded",
                }.get(swarm_state, f"held by swarm state {swarm_state}")
                if swarm_state == "CANCELLED":
                    why = "cancelled-superseded"
                    node.meta["superseded"] = True
                if event == "BLOCK":
                    self.ops.block(self.principal, task_id, why)
                else:
                    self.ops.hold(self.principal, task_id, why)
            elif event == "ACTIVATE":
                self.ops.activate(self.principal, task_id)
            elif event == "RESUME":
                self.ops.resume(self.principal, task_id)
            elif event == "GATE_APPROVE":
                self.ops.gate_answer(self.principal, task_id, approved=True,
                                     answer="escalation released in Swarm")
            else:  # pragma: no cover - plan_sync_events is closed
                raise PoolSyncError(f"unhandled sync event {event}")
        node.meta["swarm_state"] = self.task_state(task_id)
        return node.view()

    # -- landing -------------------------------------------------------------
    def land_unit(self, task_id: str, *, commands: list,
                  claims: list, unverified: list | None = None,
                  detail: str = "") -> dict[str, Any]:
        """Land a pool node under the §3.5 four-part rule.

        (1) the task reads DONE via ``swarm_status``; (2) the
        correlation's X6 verdict is present via ``swarm_verify``;
        (3) the harness writes its evidence receipt citing
        ``task_id`` + correlation id; (4) the ref resolves through
        the ops layer (§1.5) as ``continuum.land`` runs.

        ``commands``/``claims`` are desk-receipt evidence: every
        cited command must be a captured execution
        (``omega_prime.receipts.append_execution``) or the desk
        validator refuses the ref at step (4) and the LAND is
        refused — the guard working as designed.
        """
        node = self._node(task_id)
        task = self._task(task_id)
        if task is None or task.get("state") != "DONE":
            raise PoolLandError(
                f"§3.5(1): {task_id} reads "
                f"{(task or {}).get('state')!r}, not DONE — no LAND")
        verdict = self.verify_pool()
        if not verdict["present"]:
            raise PoolLandError(
                f"§3.5(2): no X6 proof verdict present for "
                f"{self.manifest.correlation_id} — no LAND")
        ledger = self.ops.ledger
        if ledger is None:
            raise PoolLandError(
                "§3.5(3): the ops layer has no receipts ledger — no LAND")
        verdict_line = next(
            (ln.strip() for ln in verdict["raw"].splitlines()
             if "proof verdict" in ln), "proof verdict present")
        receipt = receipt_mod.write_evidence_receipt(
            ledger, correlation_id=self.manifest.correlation_id,
            caller=self.principal, dispatch_id=node.dispatch_id,
            detail=(detail or
                    f"workpool LAND evidence for {task_id} "
                    f"(correlation {self.manifest.correlation_id}): "
                    f"task DONE in the Task Store; X6 {verdict_line}"),
            commands=commands, claims=claims, unverified=unverified,
            tool="continuum.workpool-land")
        ref = receipt_mod.evidence_ref(receipt)
        landed = self.ops.land(self.principal, task_id, ref)
        node.meta["land_receipt_id"] = receipt["receipt_id"]
        node.meta["land_evidence_ref"] = ref
        return {"node": landed, "evidence_ref": ref,
                "receipt_id": receipt["receipt_id"],
                "verdict_line": verdict_line}

    # -- projection ---------------------------------------------------------
    def pool_status(self) -> dict[str, Any]:
        """The pool projection: manifest + per-unit node/store states."""
        status = self.client.status(self.manifest.correlation_id)
        by_id = {row.get("task_id"): row for row in status.get("tasks") or []}
        units = []
        for spec in self.manifest.units:
            task_id = spec.task_id(self.manifest.prefix)
            try:
                view = self._node(task_id).view()
                node_state = view["state"]
            except Exception:
                node_state = None
            task = by_id.get(task_id) or {}
            units.append({
                "task_id": task_id, "suffix": spec.suffix,
                "capability": spec.capability, "agent_id": spec.agent_id,
                "node_state": node_state,
                "swarm_state": task.get("state"),
                "attempt": task.get("attempt")})
        graphs = [g for g in self.ops.graphs(self.principal)
                  if g["graph_id"] == self.manifest.pool_id]
        return {"manifest": self.manifest.to_dict(), "units": units,
                "graph": graphs[0] if graphs else None,
                "store_counts": status.get("counts"),
                "store_complete": status.get("complete")}
