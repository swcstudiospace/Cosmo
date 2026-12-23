"""The continuum seam — the ONLY module that knows which binding is live.

Vocabulary is the kernel's, verbatim (kernel SPEC 1.0.0, §2/§3):
states ``proposed / active / gated / held / landed``; events
``ACTIVATE, GATE, GATE_APPROVE, GATE_REJECT, HOLD, BLOCK, RESUME,
REPROPOSE, LAND``. No local synonyms are introduced at this surface;
the mappings below translate to the GPSL / dispatch / turn-loop
vocabularies underneath.

Two bindings behind one interface (:class:`ContinuumBinding`):

- :class:`LocalBinding` — live now. GPSL ``PhaseMachine`` for phase
  nodes plus the interface ``SqliteLedger`` for dispatch nodes.
- :class:`KernelLedgerBinding` — designed-in target. Same interface
  against the kernel ledger tables (``continuum_graphs`` /
  ``continuum_transitions`` / ``continuum_snapshots`` /
  ``continuum_receipts``) and flow subjects
  ``continuum.machine.<node_id>``. Enabled by configuration through
  :func:`select_binding`; when the kernel tables are not reachable it
  raises :class:`NotBoundError` on selection rather than falling back
  silently.

Driver discipline (SPEC §6), both bindings, in order: (1) machine
transition first — a refusal stops the line and grows no history;
(2) for ``LAND``, resolve the evidence ref *before* the machine is
touched; (3) ledger insert; (4) flow publish; (5) snapshot persist.
``seam_version`` is carried in every harness receipt (see
``receipts.py``).
"""

from __future__ import annotations

import secrets
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any

__all__ = [
    "DISPATCH_HITL_WAIT",
    "DISPATCH_MACHINE_VERSION",
    "DISPATCH_TO_CONTINUUM",
    "EVENTS",
    "GPSL_TO_CONTINUUM",
    "KERNEL_SPEC_VERSION",
    "PHASE_MACHINE_VERSION",
    "SEAM_VERSION",
    "STATES",
    "TERMINAL_STATES",
    "TRANSITION_TABLE",
    "TURN_LOOP_TO_CONTINUUM",
    "ContinuumBinding",
    "ContinuumEvent",
    "ContinuumMachine",
    "ContinuumState",
    "KernelLedgerBinding",
    "LocalBinding",
    "NotBoundError",
    "SeamRefusal",
    "TransitionRecord",
    "select_binding",
]

SEAM_VERSION = "1.0.0"
KERNEL_SPEC_VERSION = "1.0.0"
PHASE_MACHINE_VERSION = "1.1.0"
DISPATCH_MACHINE_VERSION = "1.0.0"


class ContinuumState(StrEnum):
    PROPOSED = "proposed"
    ACTIVE = "active"
    GATED = "gated"
    HELD = "held"
    LANDED = "landed"


class ContinuumEvent(StrEnum):
    ACTIVATE = "ACTIVATE"
    GATE = "GATE"
    GATE_APPROVE = "GATE_APPROVE"
    GATE_REJECT = "GATE_REJECT"
    HOLD = "HOLD"
    BLOCK = "BLOCK"
    RESUME = "RESUME"
    REPROPOSE = "REPROPOSE"
    LAND = "LAND"


STATES: frozenset[str] = frozenset(str(s) for s in ContinuumState)
EVENTS: frozenset[str] = frozenset(str(e) for e in ContinuumEvent)
#: ``landed`` is the only terminal state (SPEC §2). ``held`` never is.
TERMINAL_STATES: frozenset[str] = frozenset({"landed"})

#: event -> (allowed origin states, fixed target or None when the
#: target is the recorded hold origin — RESUME only).
TRANSITION_TABLE: dict[str, tuple[frozenset[str], str | None]] = {
    "ACTIVATE": (frozenset({"proposed"}), "active"),
    "GATE": (frozenset({"active"}), "gated"),
    "GATE_APPROVE": (frozenset({"gated"}), "active"),
    "GATE_REJECT": (frozenset({"gated"}), "held"),
    "HOLD": (frozenset({"active", "gated"}), "held"),
    "BLOCK": (frozenset({"active", "gated"}), "held"),
    "RESUME": (frozenset({"held"}), None),  # -> recorded origin state
    "REPROPOSE": (frozenset({"held"}), "proposed"),  # the only backward edge
    "LAND": (frozenset({"active"}), "landed"),
}

# -- adapter mappings (kernel adapter, omega-prime) --------------------
#: GPSL PhaseMachine states -> continuum states.
GPSL_TO_CONTINUUM: dict[str, str] = {
    "planned": "proposed",
    "dispatched": "active",
    "executing": "active",
    "verifying": "active",
    "gated": "gated",
    "shipped": "landed",
    "blocked": "held",
}

#: Interface dispatch statuses -> continuum states.
DISPATCH_TO_CONTINUUM: dict[str, str] = {
    "QUEUED": "proposed",
    "CLAIMED": "active",
    "RUNNING": "active",
    "WAITING_HITL": "gated",
    "COMPLETED": "landed",
    "FAILED": "held",
    "CANCELLED": "held",
}

#: The dispatch machine's name for the WAITING_HITL position.
DISPATCH_HITL_WAIT = "hitl_wait"

#: Agent turn-loop / Rust LoopEngine RunState -> continuum states.
TURN_LOOP_TO_CONTINUUM: dict[str, str] = {
    "idle": "proposed",
    "running": "active",
    "paused": "held",
    "finished": "landed",
    "failed": "held",
}


class NotBoundError(RuntimeError):
    """The selected continuum binding is not reachable in this environment."""


class SeamRefusal(Exception):
    """A named refusal from the seam. Refusals are never mirrored."""

    def __init__(self, reason: str, *, code: str = "GATE_REFUSAL",
                 node_id: str | None = None, event: str | None = None):
        super().__init__(f"{code}: {reason}")
        self.code = code
        self.reason = reason
        self.node_id = node_id
        self.event = event


@dataclass(frozen=True)
class TransitionRecord:
    seq: int
    node_id: str
    event: str
    from_state: str
    to_state: str
    at: float
    payload: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {"seq": self.seq, "node_id": self.node_id, "event": self.event,
                "from_state": self.from_state, "to_state": self.to_state,
                "at": self.at, "payload": dict(self.payload),
                "seam_version": SEAM_VERSION,
                "kernel_version": KERNEL_SPEC_VERSION,
                "machine_version": PHASE_MACHINE_VERSION}


@dataclass
class ContinuumMachine:
    """The kernel phase machine (SPEC §2-§4) as a pure Python actor.

    ``send`` either appends exactly one history record and moves, or
    raises :class:`SeamRefusal` and grows no history (SPEC §3).
    """

    state: str = "proposed"
    hold_origin: str | None = None
    hold_reason: str | None = None
    hold_kind: str | None = None
    gate_question: str | None = None
    history: list[TransitionRecord] = field(default_factory=list)
    node_id: str = ""
    clock: Callable[[], float] = time.time

    def send(self, event: str, payload: dict[str, Any] | None = None) -> TransitionRecord:
        payload = dict(payload or {})
        ev = str(ContinuumEvent(event)) if str(event) in EVENTS else None
        if ev is None:
            raise SeamRefusal(f"unknown continuum event {event!r}",
                              node_id=self.node_id, event=str(event))
        if self.state in TERMINAL_STATES:
            raise SeamRefusal(f"landed is final; {ev} refused",
                              node_id=self.node_id, event=ev)
        allowed, fixed_target = TRANSITION_TABLE[ev]
        if self.state not in allowed:
            raise SeamRefusal(
                f"{ev} not allowed from {self.state}",
                node_id=self.node_id, event=ev)
        # Payload guards (machine layer; LAND layer 1 lives here).
        if ev == "GATE" and not str(payload.get("question") or "").strip():
            raise SeamRefusal("GATE requires a recorded question",
                              node_id=self.node_id, event=ev)
        if ev in ("GATE_REJECT", "HOLD", "BLOCK") and \
                not str(payload.get("reason") or "").strip():
            raise SeamRefusal(f"{ev} requires a reason",
                              node_id=self.node_id, event=ev)
        if ev == "LAND" and not str(payload.get("evidence_ref") or "").strip():
            raise SeamRefusal("LAND requires a non-empty evidence ref",
                              node_id=self.node_id, event=ev)
        if ev == "RESUME" and not self.hold_origin:
            raise SeamRefusal("RESUME requires a recorded hold origin",
                              node_id=self.node_id, event=ev)
        origin = self.state
        target = self.hold_origin if ev == "RESUME" else fixed_target
        assert target is not None
        record = TransitionRecord(
            seq=len(self.history), node_id=self.node_id, event=ev,
            from_state=origin, to_state=target, at=self.clock(),
            payload=payload)
        # Context bookkeeping (SPEC §4.2: holds record origin + reason;
        # a hold from gated preserves the open gate question).
        if ev in ("HOLD", "BLOCK", "GATE_REJECT"):
            self.hold_origin = origin
            self.hold_reason = str(payload.get("reason") or "")
            self.hold_kind = "blocked" if ev == "BLOCK" else "hold"
            if ev == "GATE_REJECT":
                self.hold_kind = "gate_reject"
        elif ev == "GATE":
            self.gate_question = str(payload["question"])
        elif ev == "RESUME":
            self.hold_origin = None
            self.hold_reason = None
            self.hold_kind = None
            if target != "gated":
                self.gate_question = self.gate_question  # kept in history only
        elif ev == "REPROPOSE":
            self.hold_origin = None
            self.hold_reason = None
            self.hold_kind = None
            self.gate_question = None
        elif ev == "GATE_APPROVE":
            self.gate_question = None
        self.state = target
        self.history.append(record)
        return record

    def snapshot(self) -> dict[str, Any]:
        """A cache of machine state — never the truth (SPEC §4.4)."""
        return {"node_id": self.node_id, "state": self.state,
                "hold_origin": self.hold_origin,
                "hold_reason": self.hold_reason, "hold_kind": self.hold_kind,
                "gate_question": self.gate_question,
                "history_len": len(self.history),
                "seam_version": SEAM_VERSION}

    @classmethod
    def restore(cls, snapshot: dict[str, Any], *,
                  clock: Callable[[], float] = time.time) -> ContinuumMachine:
        m = cls(state=snapshot["state"], node_id=snapshot["node_id"], clock=clock)
        m.hold_origin = snapshot.get("hold_origin")
        m.hold_reason = snapshot.get("hold_reason")
        m.hold_kind = snapshot.get("hold_kind")
        m.gate_question = snapshot.get("gate_question")
        return m


# ----------------------------------------------------------------------
# Binding interface
# ----------------------------------------------------------------------

@dataclass
class NodeRecord:
    node_id: str
    graph_id: str
    kind: str  # "phase" | "dispatch" | "turn" | "abstract"
    machine: ContinuumMachine
    dispatch_id: str | None = None
    surface: str | None = None
    surface_id: str | None = None
    meta: dict[str, Any] = field(default_factory=dict)

    def view(self) -> dict[str, Any]:
        m = self.machine
        return {"node_id": self.node_id, "graph_id": self.graph_id,
                "kind": self.kind, "state": m.state,
                "hold_origin": m.hold_origin, "hold_reason": m.hold_reason,
                "hold_kind": m.hold_kind, "gate_question": m.gate_question,
                "dispatch_id": self.dispatch_id, "surface": self.surface,
                "surface_id": self.surface_id,
                "history": [r.to_dict() for r in m.history],
                "snapshot": m.snapshot()}


class ContinuumBinding:
    """One seam interface, implemented by both bindings."""

    name = "abstract"

    def __init__(self, *, clock: Callable[[], float] = time.time,
                 evidence_resolver: Callable[[str], dict | None] | None = None):
        self.clock = clock
        self.nodes: dict[str, NodeRecord] = {}
        self.graphs: dict[str, dict[str, Any]] = {}
        self.snapshots: dict[str, dict[str, Any]] = {}
        self._evidence_resolver = evidence_resolver

    # -- evidence ------------------------------------------------------
    def resolve_evidence(self, ref: str) -> dict | None:
        """Layer-2 LAND guard: the ref must resolve (binding-specific)."""
        if self._evidence_resolver is None:
            return None
        return self._evidence_resolver(ref)

    # -- graph / node CRUD ----------------------------------------------
    def create_node(self, *, graph_id: str, node_id: str | None = None,
                    kind: str = "abstract", dispatch_id: str | None = None,
                    surface: str | None = None,
                    surface_id: str | None = None,
                    initial_state: str = "proposed") -> NodeRecord:
        node_id = node_id or ("node-" + secrets.token_hex(6))
        if node_id in self.nodes:
            raise SeamRefusal(f"node {node_id} already exists", node_id=node_id)
        if initial_state not in STATES:
            raise SeamRefusal(f"unknown continuum state {initial_state!r}",
                              node_id=node_id)
        machine = ContinuumMachine(state=initial_state, node_id=node_id,
                                   clock=self.clock)
        rec = NodeRecord(node_id=node_id, graph_id=graph_id, kind=kind,
                         machine=machine, dispatch_id=dispatch_id,
                         surface=surface, surface_id=surface_id)
        self.nodes[node_id] = rec
        self.graphs.setdefault(graph_id, {"graph_id": graph_id})
        self._register_node(rec)
        self.snapshots[node_id] = machine.snapshot()
        return rec

    def get_node(self, node_id: str) -> NodeRecord:
        rec = self.nodes.get(node_id)
        if rec is None:
            raise SeamRefusal(f"no such continuum node {node_id}",
                              code="UPSTREAM_ERROR", node_id=node_id)
        return rec

    def list_graphs(self) -> list[dict[str, Any]]:
        out = []
        for gid in self.graphs:
            counts: dict[str, int] = dict.fromkeys(sorted(STATES), 0)
            for rec in self.nodes.values():
                if rec.graph_id == gid:
                    counts[rec.machine.state] += 1
            out.append({"graph_id": gid, "node_counts": counts,
                        "nodes": sum(counts.values())})
        return out

    # -- the driver ------------------------------------------------------
    def transition(self, node_id: str, event: str,
                   payload: dict[str, Any] | None = None) -> TransitionRecord:
        """SPEC §6 order: evidence resolve (LAND) -> machine -> ledger
        insert -> flow publish -> snapshot. A refusal stops the line."""
        rec = self.get_node(node_id)
        payload = dict(payload or {})
        ev = str(event)
        if ev == "LAND":
            ref = str(payload.get("evidence_ref") or "")
            if ref and self.resolve_evidence(ref) is None:
                raise SeamRefusal(
                    f"LAND evidence ref does not resolve: {ref}",
                    node_id=node_id, event=ev)
        before = len(rec.machine.history)
        record = rec.machine.send(ev, payload)  # raises on refusal
        if len(rec.machine.history) != before + 1:  # pragma: no cover
            raise SeamRefusal("machine history did not grow",
                              node_id=node_id, event=ev)
        self._ledger_insert(rec, record)
        self._flow_publish(rec, record)
        self.snapshots[node_id] = rec.machine.snapshot()
        self._persist_snapshot(rec)
        return record

    # -- binding hooks (overridden per binding) ---------------------------
    def _register_node(self, rec: NodeRecord) -> None:
        pass

    def _ledger_insert(self, rec: NodeRecord, record: TransitionRecord) -> None:
        pass

    def _flow_publish(self, rec: NodeRecord, record: TransitionRecord) -> None:
        pass

    def _persist_snapshot(self, rec: NodeRecord) -> None:
        pass

    def health(self) -> dict[str, Any]:
        return {"binding": self.name, "seam_version": SEAM_VERSION,
                "kernel_spec_version": KERNEL_SPEC_VERSION,
                "graphs": len(self.graphs), "nodes": len(self.nodes)}


# ----------------------------------------------------------------------
# Local binding (live now)
# ----------------------------------------------------------------------

# GPSL step sequences mirroring a continuum transition, keyed by
# (continuum event, current GPSL state). Verdicts are supplied by the
# mirror: entering gated needs a present verdict; shipping needs the
# passing verdict the harness LAND guard already evidenced — recorded
# as the estate's score-skip form (green CI, no score) so the GPSL
# guard stays a pure function of its inputs, exactly as designed.
def _gpsl_steps(event: str, gpsl_state: str) -> list[tuple[str, str | None]]:
    from omega_prime.gpsl.machine import GateVerdict
    _ = GateVerdict  # verdicts chosen in _gpsl_mirror
    table: dict[tuple[str, str], list[str]] = {
        ("ACTIVATE", "planned"): ["dispatched", "executing"],
        ("ACTIVATE", "dispatched"): ["executing"],
        ("GATE", "executing"): ["verifying", "gated"],
        ("GATE", "verifying"): ["gated"],
        ("GATE_APPROVE", "gated"): ["executing"],
        ("GATE_REJECT", "gated"): ["blocked"],
        ("HOLD", "planned"): ["blocked"],
        ("HOLD", "dispatched"): ["blocked"],
        ("HOLD", "executing"): ["blocked"],
        ("HOLD", "verifying"): ["blocked"],
        ("HOLD", "gated"): ["blocked"],
        ("BLOCK", "planned"): ["blocked"],
        ("BLOCK", "dispatched"): ["blocked"],
        ("BLOCK", "executing"): ["blocked"],
        ("BLOCK", "verifying"): ["blocked"],
        ("BLOCK", "gated"): ["blocked"],
        ("REPROPOSE", "blocked"): ["planned"],
        ("LAND", "executing"): ["verifying", "gated", "shipped"],
        ("LAND", "verifying"): ["gated", "shipped"],
        ("LAND", "gated"): ["shipped"],
    }
    if event == "RESUME":
        return []  # handled by _gpsl_mirror (origin-dependent)
    return [(s, None) for s in table.get((event, gpsl_state), [])]


class LocalBinding(ContinuumBinding):
    """Continuum over GPSL PhaseMachine + the interface SqliteLedger.

    Phase nodes carry a real ``PhaseMachine`` whose state, mapped
    through :data:`GPSL_TO_CONTINUUM`, follows the continuum machine.
    Dispatch nodes take their initial state from the linked dispatch's
    status through :data:`DISPATCH_TO_CONTINUUM`. Ledger inserts for
    dispatch-linked nodes append to the interface ledger's event log
    for that dispatch; flow publishes go to the injected bus (the
    in-memory bus in tests, JetStream in production wiring).
    """

    name = "local"

    def __init__(self, *, ledger=None, bus=None,
                 clock: Callable[[], float] = time.time,
                 evidence_resolver=None):
        super().__init__(clock=clock, evidence_resolver=evidence_resolver)
        self.ledger = ledger
        self.bus = bus
        self.gpsl: dict[str, Any] = {}  # node_id -> PhaseMachine

    def _register_node(self, rec: NodeRecord) -> None:
        if rec.kind == "phase":
            from omega_prime.gpsl.machine import PhaseMachine, State
            start = {"proposed": State.PLANNED, "active": State.EXECUTING,
                     "gated": State.GATED, "held": State.BLOCKED,
                     "landed": State.SHIPPED}[rec.machine.state]
            self.gpsl[rec.node_id] = PhaseMachine(state=start)
        if rec.dispatch_id and self.ledger is not None:
            d = self.ledger.get_dispatch(rec.dispatch_id)
            if d is not None and rec.meta.get("adopt_dispatch_state", True):
                mapped = DISPATCH_TO_CONTINUUM.get(d["status"])
                if mapped and not rec.machine.history:
                    rec.machine.state = mapped

    # GPSL mirror, in two halves around the continuum commit:
    # _gpsl_plan pre-flights every step with can() (no movement — a
    # step that would refuse stops the line before anything moves);
    # _gpsl_apply runs the planned steps only after the continuum
    # machine has committed, so a continuum refusal never leaves the
    # GPSL machine moved on its own.
    def _gpsl_plan(self, rec: NodeRecord, event: str) -> list:
        machine = self.gpsl.get(rec.node_id)
        if machine is None:
            return []
        from omega_prime.gpsl.machine import GateVerdict
        present = GateVerdict()
        passing = GateVerdict(ci="green", score_skipped=True)

        def verdict_for(target: str):
            if target == "gated":
                return present
            if target == "shipped":
                return passing
            return None

        if event == "RESUME":
            origin = rec.machine.hold_origin
            if str(machine.state) != "blocked":
                targets: list[str] = []
            elif origin == "gated":
                targets = ["executing", "verifying", "gated"]
            elif origin == "proposed":
                targets = ["planned"]
            else:
                targets = ["executing"]
        else:
            targets = [s for s, _ in _gpsl_steps(event, str(machine.state))]
        steps = [(t, verdict_for(t)) for t in targets]
        from omega_prime.gpsl.machine import EDGES_BY_PAIR, GUARDS, State
        state = str(machine.state)
        for target, verdict in steps:
            edge = EDGES_BY_PAIR.get((State(state), State(target)))
            if edge is None or (edge.guard is not None
                                and not GUARDS[edge.guard](verdict)):
                raise SeamRefusal(
                    f"GPSL mirror cannot take {state} -> {target} "
                    f"for continuum {event}",
                    node_id=rec.node_id, event=event)
            state = target
        return steps

    def _gpsl_apply(self, rec: NodeRecord, steps: list) -> None:
        machine = self.gpsl.get(rec.node_id)
        if machine is None:
            return
        for target, verdict in steps:
            machine.transition(target, verdict=verdict,
                               actor="harness-seam")

    def transition(self, node_id: str, event: str,
                   payload: dict[str, Any] | None = None) -> TransitionRecord:
        rec = self.get_node(node_id)
        steps: list = []
        if rec.node_id in self.gpsl:
            # LAND evidence resolves before the machine (SPEC §6.3);
            # super().transition re-checks it on the way through.
            if str(event) == "LAND":
                ref = str((payload or {}).get("evidence_ref") or "")
                if ref and self.resolve_evidence(ref) is None:
                    raise SeamRefusal(
                        f"LAND evidence ref does not resolve: {ref}",
                        node_id=node_id, event="LAND")
            steps = self._gpsl_plan(rec, str(event))
        record = super().transition(node_id, event, payload)
        self._gpsl_apply(rec, steps)
        return record

    def _ledger_insert(self, rec: NodeRecord, record: TransitionRecord) -> None:
        if self.ledger is not None and rec.dispatch_id:
            self.ledger.append_event(rec.dispatch_id, {
                "class": "continuum.transition",
                "dispatch_id": rec.dispatch_id, "author": "harness",
                "ts": record.at, "node_id": rec.node_id,
                "event": record.event, "from_state": record.from_state,
                "to_state": record.to_state, "payload": record.payload,
                "seam_version": SEAM_VERSION})

    def _flow_publish(self, rec: NodeRecord, record: TransitionRecord) -> None:
        if self.bus is not None:
            subject = (f"op.event.{rec.dispatch_id}" if rec.dispatch_id
                       else f"continuum.machine.{rec.node_id}")
            self.bus.publish(subject, {
                "class": "continuum.transition", "node_id": rec.node_id,
                "dispatch_id": rec.dispatch_id, "event": record.event,
                "from_state": record.from_state, "to_state": record.to_state,
                "ts": record.at, "seam_version": SEAM_VERSION})


# ----------------------------------------------------------------------
# Kernel-ledger binding (target; configuration-enabled)
# ----------------------------------------------------------------------

class KernelLedgerBinding(ContinuumBinding):
    """The same seam against the kernel ledger + flow (SPEC §6-§8).

    ``client`` is the kernel-ledger client: it must expose
    ``tables_available()``, ``insert_graph``, ``insert_transition``,
    ``upsert_snapshot``, ``get_receipt`` and ``publish`` (flow).
    Construction or use with an unreachable client raises
    :class:`NotBoundError` — never a silent local fallback.
    """

    name = "kernel-ledger"

    def __init__(self, *, client=None, clock: Callable[[], float] = time.time,
                 evidence_resolver=None):
        super().__init__(clock=clock, evidence_resolver=evidence_resolver)
        if client is None:
            raise NotBoundError(
                "kernel-ledger binding selected but no kernel ledger "
                "client is configured in this environment")
        try:
            available = bool(client.tables_available())
        except Exception as exc:
            raise NotBoundError(
                f"kernel ledger tables are not reachable: {exc}") from exc
        if not available:
            raise NotBoundError(
                "kernel ledger tables (continuum_graphs/transitions/"
                "snapshots/receipts) are not reachable in this environment")
        self.client = client

    def resolve_evidence(self, ref: str) -> dict | None:
        if self._evidence_resolver is not None:
            return self._evidence_resolver(ref)
        prefix = "ledger://receipts/"
        if not ref.startswith(prefix):
            return None
        try:
            return self.client.get_receipt(ref[len(prefix):])
        except Exception:
            return None

    def _register_node(self, rec: NodeRecord) -> None:
        self.client.insert_graph({
            "graph_id": rec.graph_id, "node_id": rec.node_id,
            "kind": rec.kind, "state": rec.machine.state,
            "kernel_version": KERNEL_SPEC_VERSION,
            "machine_version": PHASE_MACHINE_VERSION,
            "seam_version": SEAM_VERSION})

    def _ledger_insert(self, rec: NodeRecord, record: TransitionRecord) -> None:
        row = record.to_dict()
        row["graph_id"] = rec.graph_id
        self.client.insert_transition(row)  # continuum_transitions, seq=history len-1

    def _flow_publish(self, rec: NodeRecord, record: TransitionRecord) -> None:
        self.client.publish(f"continuum.machine.{rec.node_id}",
                            record.to_dict())

    def _persist_snapshot(self, rec: NodeRecord) -> None:
        self.client.upsert_snapshot(rec.machine.snapshot())


def select_binding(config: dict[str, Any] | None = None, *, ledger=None,
                   bus=None, kernel_client=None,
                   clock: Callable[[], float] = time.time,
                   evidence_resolver=None) -> ContinuumBinding:
    """Configuration act, not a code change at call sites.

    ``config = {"binding": "local"}`` (default) or
    ``{"binding": "kernel-ledger", ...}``. The local binding is the
    default until configured. Selecting the kernel binding constructs
    the in-repo :class:`~omega_prime.harness.kernel_client.KernelClient`
    when no explicit ``kernel_client`` is passed; an unreachable plane
    raises :class:`NotBoundError`.
    """
    config = dict(config or {})
    name = config.get("binding", "local")
    if name == "local":
        return LocalBinding(ledger=ledger, bus=bus, clock=clock,
                            evidence_resolver=evidence_resolver)
    if name in ("kernel-ledger", "kernel"):
        if kernel_client is None:
            # Configuration-selected wiring (harness W5): construct the
            # in-repo kernel-ledger client (kernel_client.py, built by
            # the Graph Phase Continuum programme's W5 against this
            # seam's contract). An explicit client still wins; an
            # unreachable plane raises NotBoundError from the binding
            # constructor — never a silent local fallback.
            from .kernel_client import KernelClient
            kernel_client = KernelClient()
        return KernelLedgerBinding(client=kernel_client, clock=clock,
                                   evidence_resolver=evidence_resolver)
    raise NotBoundError(f"unknown continuum binding {name!r}")
