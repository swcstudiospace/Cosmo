"""Continuum operations — the §1.3 operation set over the seam.

Reads (``consumer`` + ``operator``): ``continuum.graphs``,
``continuum.node``, ``continuum.receipts``, ``continuum.health``.
Steers (``operator`` only): ``continuum.propose``,
``continuum.activate``, ``continuum.gate``, ``continuum.hold``,
``continuum.block``, ``continuum.resume``, ``continuum.repropose``,
``continuum.land``, ``continuum.steer``.

Every steer, in order: (1) operator-principal check; (2) the seam's
driver discipline (machine first — refusal stops the line; ledger
insert; flow publish; snapshot), with LAND's evidence resolved
*before* the machine is touched; (3) a §7.3 invocation receipt in the
interface receipts ledger; (4) projection onto the interface event
surface (``op.event.<dispatch_id>`` / ``op.dispatch.state``) through
the interface service's own emit path — the service stays the single
writer of interface records.

``continuum.gate`` records the question on the node and raises it via
the interface HITL relay (``hitl.question`` → answer →
``GATE_APPROVE`` → active / ``GATE_REJECT`` → held with origin
``gated``, question preserved). ``continuum.steer`` emits a
``steering.intent`` event on the node's dispatch, pulled at turn
boundaries, never pushed.
"""

from __future__ import annotations

import time
import uuid
from collections.abc import Callable
from typing import Any

from omega_prime.interface.errors import GATE_REFUSAL, RefusalError

from . import receipts as receipt_mod
from .seam import ContinuumBinding, SeamRefusal

READ_PRINCIPALS = {"operator", "consumer"}
STEER_PRINCIPALS = {"operator"}


class ContinuumOps:
    def __init__(self, binding: ContinuumBinding, service=None, *,
                 checker: receipt_mod.ReceiptChecker | None = None,
                 clock: Callable[[], float] = time.time):
        self.binding = binding
        self.service = service  # InterfaceService (single writer)
        self.checker = checker
        self.clock = clock
        if binding._evidence_resolver is None and service is not None \
                and binding.name != "kernel-ledger":
            # Local binding: LAND refs resolve against the interface
            # receipts ledger (design §1.5). The kernel-ledger binding
            # resolves ledger://receipts/<id> against continuum_receipts
            # through its client (design §1.5) — never swap that out,
            # or a kernel-bound LAND would consult the wrong ledger.
            binding._evidence_resolver = self._resolve_evidence

    # -- plumbing ---------------------------------------------------------
    @property
    def ledger(self):
        return self.service.ledger if self.service is not None else None

    def _resolve_evidence(self, ref: str):
        if self.ledger is None:
            return None
        return receipt_mod.resolve_evidence_ref(
            self.ledger, ref, checker=self.checker)

    def _refuse(self, principal: str, route: str, reason: str,
                code: str = GATE_REFUSAL):
        if self.ledger is not None:
            self.ledger.add_refusal({"principal": principal, "route": route,
                                     "error_code": code, "reason": reason,
                                     "ts": self.clock()})
        raise RefusalError(code, reason)

    def _check(self, principal: str, route: str, allowed: set[str]) -> None:
        if principal not in allowed:
            self._refuse(principal, route,
                         f"principal {principal!r} may not {route}")

    def _correlation(self, node) -> str:
        if node.dispatch_id and self.ledger is not None:
            d = self.ledger.get_dispatch(node.dispatch_id)
            if d:
                return d["correlation_id"]
        return node.meta.get("correlation_id") or uuid.uuid4().hex

    def _project(self, node, record, principal: str) -> None:
        """Project the transition onto the interface event surface."""
        payload = {"stage": record.to_state, "status": record.to_state,
                   "node_id": node.node_id, "event": record.event,
                   "from_state": record.from_state,
                   "to_state": record.to_state}
        if self.service is not None and node.dispatch_id:
            d = self.ledger.get_dispatch(node.dispatch_id)
            if d is not None:
                self.service._emit(d, "job.stage", payload, principal)
                return
        if getattr(self.binding, "bus", None) is not None:
            subject = (f"op.event.{node.dispatch_id}" if node.dispatch_id
                       else "op.dispatch.state")
            self.binding.bus.publish(subject, {
                "class": "job.stage", "dispatch_id": node.dispatch_id,
                "author": principal, "ts": record.at, **payload})
            self.binding.bus.publish("op.dispatch.state", {
                "class": "job.stage", "dispatch_id": node.dispatch_id,
                "author": principal, "ts": record.at, **payload})

    def _steer_op(self, principal: str, route: str, node_id: str,
                  event: str, payload: dict[str, Any] | None = None,
                  detail: str = "") -> dict[str, Any]:
        self._check(principal, route, STEER_PRINCIPALS)
        node = self._node_or_refuse(principal, route, node_id)
        started = self.clock()
        try:
            record = self.binding.transition(node_id, event, payload)
        except SeamRefusal as exc:
            if self.ledger is not None:
                self.ledger.add_refusal({
                    "principal": principal, "route": route,
                    "error_code": exc.code, "reason": exc.reason,
                    "ts": self.clock()})
            raise RefusalError(exc.code, exc.reason) from exc
        if self.ledger is not None:
            receipt_mod.write_invocation_receipt(
                self.ledger, correlation_id=self._correlation(node),
                caller=principal, dispatch_id=node.dispatch_id,
                name=route, outcome="ok",
                duration_ms=int((self.clock() - started) * 1000),
                detail=detail or f"{event} {record.from_state} -> {record.to_state}",
                node_id=node_id, event=event, clock=self.clock)
        self._project(node, record, principal)
        return {**node.view(), "transition": record.to_dict()}

    def _node_or_refuse(self, principal: str, route: str, node_id: str):
        try:
            return self.binding.get_node(node_id)
        except SeamRefusal as exc:
            self._refuse(principal, route, exc.reason, code=exc.code)

    # -- reads --------------------------------------------------------------
    def graphs(self, principal: str) -> list[dict[str, Any]]:
        self._check(principal, "continuum.graphs", READ_PRINCIPALS)
        return self.binding.list_graphs()

    def node(self, principal: str, node_id: str) -> dict[str, Any]:
        self._check(principal, "continuum.node", READ_PRINCIPALS)
        return self._node_or_refuse(principal, "continuum.node", node_id).view()

    def receipts(self, principal: str, node_id: str | None = None,
                 dispatch_id: str | None = None) -> list[dict[str, Any]]:
        self._check(principal, "continuum.receipts", READ_PRINCIPALS)
        if self.ledger is None:
            return []
        rows = self.ledger.receipts()
        if node_id is not None:
            rows = [r for r in rows if r.get("node_id") == node_id]
        if dispatch_id is not None:
            rows = [r for r in rows if r.get("dispatch_id") == dispatch_id]
        return rows

    def health(self, principal: str = "consumer") -> dict[str, Any]:
        self._check(principal, "continuum.health", READ_PRINCIPALS)
        out: dict[str, Any] = {"seam": self.binding.health()}
        if self.service is not None:
            out["interface"] = self.service.health()
        return out

    # -- steers ---------------------------------------------------------------
    def propose(self, principal: str, *, graph_id: str,
                node_id: str | None = None, kind: str = "abstract",
                dispatch_id: str | None = None, surface: str | None = None,
                surface_id: str | None = None) -> dict[str, Any]:
        route = "continuum.propose"
        self._check(principal, route, STEER_PRINCIPALS)
        try:
            rec = self.binding.create_node(
                graph_id=graph_id, node_id=node_id, kind=kind,
                dispatch_id=dispatch_id, surface=surface,
                surface_id=surface_id)
        except SeamRefusal as exc:
            self._refuse(principal, route, exc.reason, code=exc.code)
        if self.ledger is not None:
            receipt_mod.write_invocation_receipt(
                self.ledger, correlation_id=self._correlation(rec),
                caller=principal, dispatch_id=dispatch_id, name=route,
                detail=f"node {rec.node_id} proposed on graph {graph_id}",
                node_id=rec.node_id, event="PROPOSE", clock=self.clock)
        return rec.view()

    def activate(self, principal: str, node_id: str) -> dict[str, Any]:
        return self._steer_op(principal, "continuum.activate", node_id,
                              "ACTIVATE")

    def gate(self, principal: str, node_id: str, question: str) -> dict[str, Any]:
        route = "continuum.gate"
        out = self._steer_op(principal, route, node_id, "GATE",
                             {"question": question},
                             detail=f"gate question raised: {question}")
        node = self.binding.get_node(node_id)
        # Raise the question through the interface HITL relay (§5):
        # hitl.question on the node's dispatch; the answer comes back
        # through gate_answer(). Without a dispatch, the question is
        # recorded on the node and published on the bus surface.
        if self.service is not None and node.dispatch_id:
            hitl = self.service.raise_hitl(principal, node.dispatch_id,
                                           question)
            node.meta["hitl_id"] = hitl["hitl_id"]
            out["hitl_id"] = hitl["hitl_id"]
        elif getattr(self.binding, "bus", None) is not None:
            self.binding.bus.publish(
                f"op.event.{node.dispatch_id or node_id}",
                {"class": "hitl.question", "dispatch_id": node.dispatch_id,
                 "node_id": node_id, "question": question,
                 "author": principal, "ts": self.clock()})
        return out

    def gate_answer(self, principal: str, node_id: str, *, approved: bool,
                    answer: str = "", reason: str = "") -> dict[str, Any]:
        """The HITL answer leg: GATE_APPROVE -> active, GATE_REJECT ->
        held (origin gated, question preserved)."""
        route = "continuum.gate"
        self._check(principal, route, STEER_PRINCIPALS)
        node = self._node_or_refuse(principal, route, node_id)
        if self.service is not None and node.dispatch_id \
                and node.meta.get("hitl_id"):
            self.service.answer_hitl(principal, node.dispatch_id,
                                     node.meta["hitl_id"], answer)
            node.meta.pop("hitl_id", None)
        if approved:
            return self._steer_op(principal, route, node_id, "GATE_APPROVE",
                                  {"note": answer})
        return self._steer_op(principal, route, node_id, "GATE_REJECT",
                              {"reason": reason or answer or "gate rejected"})

    def hold(self, principal: str, node_id: str, reason: str) -> dict[str, Any]:
        return self._steer_op(principal, "continuum.hold", node_id, "HOLD",
                              {"reason": reason})

    def block(self, principal: str, node_id: str, reason: str) -> dict[str, Any]:
        return self._steer_op(principal, "continuum.block", node_id, "BLOCK",
                              {"reason": reason})

    def resume(self, principal: str, node_id: str) -> dict[str, Any]:
        return self._steer_op(principal, "continuum.resume", node_id, "RESUME")

    def repropose(self, principal: str, node_id: str,
                    note: str = "") -> dict[str, Any]:
        return self._steer_op(principal, "continuum.repropose", node_id,
                              "REPROPOSE", {"note": note})

    def land(self, principal: str, node_id: str, evidence_ref: str) -> dict[str, Any]:
        route = "continuum.land"
        self._check(principal, route, STEER_PRINCIPALS)
        self._node_or_refuse(principal, route, node_id)
        # SPEC §6 step 3: resolve the evidence BEFORE the machine is
        # touched; a fabricated/invalid ref is refused here and the
        # refusal recorded (§10.3) — no transition is mirrored.
        # Resolution is binding-specific (design §1.5): under the
        # kernel-ledger binding the ref resolves against
        # continuum_receipts through the binding's client; under the
        # local binding it resolves against the interface receipts
        # ledger (with the desk receipt checker).
        if self.binding.name == "kernel-ledger":
            if not evidence_ref or \
                    self.binding.resolve_evidence(evidence_ref) is None:
                self._refuse(
                    principal, route,
                    f"LAND evidence ref does not resolve: {evidence_ref}")
        elif self.ledger is not None:
            resolved = receipt_mod.resolve_evidence_ref(
                self.ledger, evidence_ref, checker=self.checker,
                record_refusal=True, principal=principal, route=route,
                clock=self.clock)
            if resolved is None:
                raise RefusalError(
                    GATE_REFUSAL,
                    f"LAND evidence ref does not resolve: {evidence_ref}")
        return self._steer_op(principal, route, node_id, "LAND",
                              {"evidence_ref": evidence_ref},
                              detail=f"landed with evidence {evidence_ref}")

    def steer(self, principal: str, node_id: str, text: str) -> dict[str, Any]:
        """Steering, not a transition: a ``steering.intent`` event on
        the node's dispatch, pulled at turn boundaries, never pushed."""
        route = "continuum.steer"
        self._check(principal, route, STEER_PRINCIPALS)
        node = self._node_or_refuse(principal, route, node_id)
        if self.service is not None and node.dispatch_id:
            record = self.service.steer(principal, node.dispatch_id, text)
            return {"node_id": node_id, "steering": record}
        event = {"class": "steering.intent", "node_id": node_id,
                 "dispatch_id": node.dispatch_id, "author": principal,
                 "ts": self.clock(), "text": text,
                 "seq": len(node.meta.setdefault("steers", [])) + 1}
        node.meta["steers"].append(event)
        if getattr(self.binding, "bus", None) is not None:
            self.binding.bus.publish(
                f"op.event.{node.dispatch_id or node_id}", event)
        return {"node_id": node_id, "steering": event}

    def pull_steers(self, node_id: str, since_seq: int = 0) -> list[dict[str, Any]]:
        node = self.binding.get_node(node_id)
        if self.service is not None and node.dispatch_id:
            return self.service.pull_steers(node.dispatch_id, since_seq)
        return [s for s in node.meta.get("steers", [])
                if s["seq"] > since_seq]
