"""Turn-loop hooking points, stubbed to the seam (Leg 3).

Full conversion of the agent turn loop is the continuum programme's
Wave 5 work. What lives here now is the translation surface the loop
will call: the turn-loop vocabulary maps onto the kernel's through
``TURN_LOOP_TO_CONTINUUM`` (``paused -> held``, ``finished ->
landed``, ``failed -> held``), and each hook is a seam transition —
a PauseGate wait becomes a recorded HOLD/RESUME pair instead of a
polling lock, so a pause survives the process as a ledger state.

Hooks accept anything with the seam transition surface: a
:class:`~omega_prime.harness.ops.ContinuumOps`, a
:class:`~omega_prime.harness.service.HarnessService`, or a raw
binding. They drive it as the ``operator`` principal (the loop's host
acts for the operator of the dispatch).
"""

from __future__ import annotations

from typing import Any

from .seam import TURN_LOOP_TO_CONTINUUM

__all__ = [
    "TURN_LOOP_TO_CONTINUUM",
    "SeamTurnLoopHook",
    "on_pause_gate_engaged",
    "on_pause_gate_resumed",
    "on_turn_failed",
    "on_turn_finished",
]

PRINCIPAL = "operator"


def _drive(target: Any, method: str, *args, **kwargs):
    ops = getattr(target, "ops", target)  # HarnessService -> ops
    fn = getattr(ops, method, None)
    if fn is not None:
        return fn(PRINCIPAL, *args, **kwargs)
    # Raw binding fallback: transitions without the ops receipt layer.
    event = {"hold": "HOLD", "block": "BLOCK", "resume": "RESUME",
             "land": "LAND"}[method]
    return target.transition(args[0], event, kwargs.get("payload"))


def on_pause_gate_engaged(target: Any, node_id: str, *,
                          reason: str = "pause gate engaged") -> Any:
    """Turn-loop ``paused`` -> continuum HOLD (origin recorded)."""
    ops = getattr(target, "ops", target)
    if hasattr(ops, "hold"):
        return ops.hold(PRINCIPAL, node_id, reason)
    return target.transition(node_id, "HOLD", {"reason": reason})


def on_pause_gate_resumed(target: Any, node_id: str) -> Any:
    """PauseGate release -> continuum RESUME (to the recorded origin)."""
    ops = getattr(target, "ops", target)
    if hasattr(ops, "resume"):
        return ops.resume(PRINCIPAL, node_id)
    return target.transition(node_id, "RESUME", {})


def on_turn_finished(target: Any, node_id: str, *,
                     evidence_ref: str | None = None) -> Any:
    """Turn-loop ``finished`` -> continuum LAND.

    Landing stays evidence-guarded: without a resolvable evidence
    ref the seam refuses, exactly as for any other LAND.
    """
    ops = getattr(target, "ops", target)
    if hasattr(ops, "land"):
        return ops.land(PRINCIPAL, node_id, evidence_ref or "")
    return target.transition(node_id, "LAND",
                             {"evidence_ref": evidence_ref or ""})


def on_turn_failed(target: Any, node_id: str, *,
                   reason: str = "turn failed") -> Any:
    """Turn-loop ``failed`` -> continuum held (never a terminal
    ``failed`` state; SPEC §2/§4.3)."""
    ops = getattr(target, "ops", target)
    if hasattr(ops, "hold"):
        return ops.hold(PRINCIPAL, node_id, reason)
    return target.transition(node_id, "HOLD", {"reason": reason})


class SeamTurnLoopHook:
    """Attach-point stub for a PauseGate-shaped object.

    Wraps any gate with ``on_change`` (the repo's
    ``omega_prime.agent.harness.PauseGate`` listener surface): a
    pause notification drives HOLD, a resume notification drives
    RESUME, both through the seam for ``node_id``. The gate itself is
    never modified; full loop conversion remains Wave 5 work.
    """

    def __init__(self, target: Any, node_id: str, *,
                 reason: str = "pause gate engaged"):
        self.target = target
        self.node_id = node_id
        self.reason = reason
        self._unsubscribe = None

    def attach(self, gate: Any) -> SeamTurnLoopHook:
        def _listener(paused: bool) -> None:
            if paused:
                on_pause_gate_engaged(self.target, self.node_id,
                                      reason=self.reason)
            else:
                on_pause_gate_resumed(self.target, self.node_id)

        self._unsubscribe = gate.on_change(_listener)
        return self

    def detach(self) -> None:
        if self._unsubscribe is not None:
            self._unsubscribe()
            self._unsubscribe = None

    # Direct-call forms (hosts that poll the gate instead of listening).
    def pause(self):
        return on_pause_gate_engaged(self.target, self.node_id,
                                     reason=self.reason)

    def resume(self):
        return on_pause_gate_resumed(self.target, self.node_id)
