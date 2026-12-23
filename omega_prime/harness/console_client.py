"""Console client — the harness continuum surface for a control
surface (Space/console), per contract C-10: the control surface is a
``consumer``/``operator`` client of the interface contract, never
reaching into the service.

This client is the in-repo form of that surface (harness W5, the leg
deferred from W3 by design §6.2 so the client is designed once
against the proven service surface). It maps 1:1 onto
:class:`~omega_prime.harness.service.HarnessService`'s ``continuum_*``
methods and returns their results unshaped — no second vocabulary, no
drift-prone re-modelling. Reads run as the ``consumer`` principal;
steers require an ``operator``-principal client and are refused
locally otherwise (the service enforces the same rule server-side;
the local refusal keeps a mis-wired console honest at the call site).

The binding behind the service is configuration (design §1.4): the
client neither knows nor cares whether the local or the kernel-ledger
binding is live — ``continuum_health`` reports which.
"""

from __future__ import annotations

from typing import Any

from omega_prime.interface.errors import GATE_REFUSAL, RefusalError

from .service import HarnessService

__all__ = ["ConsoleClient"]


class ConsoleClient:
    """Reads + steers over a HarnessService, as one principal."""

    def __init__(self, service: HarnessService, *, principal: str = "consumer"):
        if principal not in ("consumer", "operator"):
            raise RefusalError(
                GATE_REFUSAL,
                f"console client principal must be consumer or operator, "
                f"got {principal!r}")
        self.service = service
        self.principal = principal

    @classmethod
    def from_service(cls, interface_service, *, principal: str = "consumer",
                     config: dict[str, Any] | None = None,
                     kernel_client=None) -> ConsoleClient:
        """Build the HarnessService (binding per ``config``) and wrap it."""
        service = HarnessService(interface_service, config=config,
                                 kernel_client=kernel_client)
        return cls(service, principal=principal)

    # -- reads (consumer + operator) ------------------------------------
    def graphs(self) -> list[dict[str, Any]]:
        return self.service.continuum_graphs(self.principal)

    def node(self, node_id: str) -> dict[str, Any]:
        return self.service.continuum_node(self.principal, node_id)

    def receipts(self, node_id: str | None = None,
                 dispatch_id: str | None = None) -> list[dict[str, Any]]:
        return self.service.continuum_receipts(
            self.principal, node_id=node_id, dispatch_id=dispatch_id)

    def health(self) -> dict[str, Any]:
        return self.service.continuum_health(self.principal)

    # -- steers (operator only) ------------------------------------------
    def _require_operator(self, route: str) -> None:
        if self.principal != "operator":
            raise RefusalError(
                GATE_REFUSAL,
                f"console client principal {self.principal!r} may not {route}; "
                f"steers require an operator-principal client")

    def propose(self, **kwargs) -> dict[str, Any]:
        self._require_operator("continuum.propose")
        return self.service.continuum_propose(self.principal, **kwargs)

    def activate(self, node_id: str) -> dict[str, Any]:
        self._require_operator("continuum.activate")
        return self.service.continuum_activate(self.principal, node_id)

    def gate(self, node_id: str, question: str) -> dict[str, Any]:
        self._require_operator("continuum.gate")
        return self.service.continuum_gate(self.principal, node_id, question)

    def gate_answer(self, node_id: str, **kwargs) -> dict[str, Any]:
        """The HITL answer leg (contract §5): approve -> active,
        reject -> held with the question preserved."""
        self._require_operator("continuum.gate")
        return self.service.continuum_gate_answer(self.principal, node_id,
                                                  **kwargs)

    def hold(self, node_id: str, reason: str) -> dict[str, Any]:
        self._require_operator("continuum.hold")
        return self.service.continuum_hold(self.principal, node_id, reason)

    def block(self, node_id: str, reason: str) -> dict[str, Any]:
        self._require_operator("continuum.block")
        return self.service.continuum_block(self.principal, node_id, reason)

    def resume(self, node_id: str) -> dict[str, Any]:
        self._require_operator("continuum.resume")
        return self.service.continuum_resume(self.principal, node_id)

    def repropose(self, node_id: str, note: str = "") -> dict[str, Any]:
        self._require_operator("continuum.repropose")
        return self.service.continuum_repropose(self.principal, node_id,
                                                note)

    def land(self, node_id: str, evidence_ref: str) -> dict[str, Any]:
        self._require_operator("continuum.land")
        return self.service.continuum_land(self.principal, node_id,
                                           evidence_ref)

    def steer(self, node_id: str, text: str) -> dict[str, Any]:
        self._require_operator("continuum.steer")
        return self.service.continuum_steer(self.principal, node_id, text)
