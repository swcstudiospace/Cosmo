"""HarnessService — the harness facade over InterfaceService.

The interface service stays the single writer of interface records
(contract §1.2): the harness holds a reference to it, drives its
public surface (dispatch / HITL / steer / health) through the ops
layer, and writes nothing behind its back. Harness state lives in
the seam binding (ledger + flow + machine history), never in a new
store of the harness's own.

The §7.4 category gate is unchanged: harness operations are
interface-service operations by the ``operator`` principal, not
roster-tool invocations; any harness-driven execution that invokes
roster tools still goes through ``InterfaceService.invoke_tool`` and
``categories.classify()`` exactly as today. ``categories.py`` is not
modified by this package.

Binding selection is configuration (design §1.4): the local binding
is the default; ``config={"binding": "kernel-ledger"}`` selects the
kernel-ledger binding, and ``select_binding`` constructs the in-repo
``KernelClient`` when no explicit ``kernel_client`` is passed.
"""

from __future__ import annotations

import time
from collections.abc import Callable
from typing import Any

from .ops import ContinuumOps
from .seam import ContinuumBinding, select_binding


class HarnessService:
    def __init__(self, interface_service, *, binding: ContinuumBinding | None = None,
                 config: dict[str, Any] | None = None, kernel_client=None,
                 checker=None, clock: Callable[[], float] = time.time):
        self.interface = interface_service
        self.clock = clock
        if binding is None:
            binding = select_binding(
                config, ledger=interface_service.ledger,
                bus=interface_service.bus, kernel_client=kernel_client,
                clock=clock)
        self.binding = binding
        self.ops = ContinuumOps(binding, interface_service,
                                checker=checker, clock=clock)

    # -- continuum.* surface (design §1.3) -------------------------------
    def continuum_graphs(self, principal: str):
        return self.ops.graphs(principal)

    def continuum_node(self, principal: str, node_id: str):
        return self.ops.node(principal, node_id)

    def continuum_receipts(self, principal: str, node_id: str | None = None,
                           dispatch_id: str | None = None):
        return self.ops.receipts(principal, node_id=node_id,
                                 dispatch_id=dispatch_id)

    def continuum_health(self, principal: str = "consumer"):
        return self.ops.health(principal)

    def continuum_propose(self, principal: str, **kwargs):
        return self.ops.propose(principal, **kwargs)

    def continuum_activate(self, principal: str, node_id: str):
        return self.ops.activate(principal, node_id)

    def continuum_gate(self, principal: str, node_id: str, question: str):
        return self.ops.gate(principal, node_id, question)

    def continuum_gate_answer(self, principal: str, node_id: str, **kwargs):
        return self.ops.gate_answer(principal, node_id, **kwargs)

    def continuum_hold(self, principal: str, node_id: str, reason: str):
        return self.ops.hold(principal, node_id, reason)

    def continuum_block(self, principal: str, node_id: str, reason: str):
        return self.ops.block(principal, node_id, reason)

    def continuum_resume(self, principal: str, node_id: str):
        return self.ops.resume(principal, node_id)

    def continuum_repropose(self, principal: str, node_id: str, note: str = ""):
        return self.ops.repropose(principal, node_id, note)

    def continuum_land(self, principal: str, node_id: str, evidence_ref: str):
        return self.ops.land(principal, node_id, evidence_ref)

    def continuum_steer(self, principal: str, node_id: str, text: str):
        return self.ops.steer(principal, node_id, text)

    def health(self):
        return self.ops.health("operator")
