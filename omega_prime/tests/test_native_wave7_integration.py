"""Wave 7 integration pins: the pause/steer end state, decided from the code.

Wave 6 left `PauseGate` / `LiveSteerChannel` (the O-2 core classes)
un-interposed into the production loop and recorded an "API-shape
divergence". Wave 7 examined the code and decided the question: the
divergence is real, structural, and the end state is deliberate. These
tests pin the facts the decision rests on, so a future change that
alters any of them must revisit the decision on purpose rather than
drift into it. The full reasoning lives in the Wave 7 phase record
(`.planning/phases/wave7-integration-gates.md`).

The facts pinned here:

1. The core gate is **poll-driven and never blocks** (pyo3-contract:
   "Never block the event loop"). It exposes state queries and a
   transition log, and has no `wait_until_resumed` and no listener
   subscription — on either engine.
2. The production loop's pause contract is the opposite shape:
   `conversation_loop` calls `pause_gate.wait_until_resumed(interrupt)`
   at the top of every iteration and the harness tool wrappers call it
   before every tool execution. That blocking, interrupt-aware protocol
   is `harness.PauseGate`'s, and only `harness.PauseGate`'s.
3. The core steering channel is a **claim/settle** protocol for an
   external split-phase driver (`begin_claim` / `accept` / `reject`).
   It carries no credential surface at all, while the production
   steer's invariants live in `PromptQueue`: steering is
   credential-bound (the token authorizes, never the origin label).
   Routing production steering through the channel would strip those
   invariants.
4. The gate **is** interposed in the engine it was built for: the
   turn cycle parks when the gate is engaged, before a model call and
   before a tool batch.
5. The Wave 6 core bundle carries no pause/steer member, and
   `attach_core` does not touch the agent's `pause_gate` slot — the
   bundle is not where these classes live, and attaching unused
   objects would be inventory, not capability.
"""

from __future__ import annotations

import dataclasses

import pytest

from omega_prime import native
from omega_prime.agent import harness
from omega_prime.agent.conversation_loop import PromptQueue
from omega_prime.agent.core_wiring import CoreBundle, attach_core
from omega_prime.native.fallback import FallbackLiveSteerChannel, FallbackPauseGate


def _pause_gate_classes() -> list[type]:
    classes = [native.PauseGate, FallbackPauseGate]
    try:
        from omega_prime.native.native_impl import NativePauseGate
    except Exception:  # native module absent: fallback configuration
        NativePauseGate = None  # type: ignore[assignment]
    if NativePauseGate is not None and NativePauseGate not in classes:
        classes.append(NativePauseGate)
    return classes


def _steer_channel_classes() -> list[type]:
    classes = [native.LiveSteerChannel, FallbackLiveSteerChannel]
    try:
        from omega_prime.native.native_impl import NativeLiveSteerChannel
    except Exception:  # native module absent: fallback configuration
        NativeLiveSteerChannel = None  # type: ignore[assignment]
    if NativeLiveSteerChannel is not None and NativeLiveSteerChannel not in classes:
        classes.append(NativeLiveSteerChannel)
    return classes


# --------------------------------------------------------------- fact 1 --


@pytest.mark.parametrize("gate_cls", _pause_gate_classes())
def test_core_pause_gate_is_poll_driven_and_never_blocks(gate_cls: type) -> None:
    for name in ("pause", "resume", "hold", "release_hold", "paused", "transitions"):
        assert callable(getattr(gate_cls, name, None)), (gate_cls, name)
    # The blocking primitive the production loop requires does not exist
    # here, and neither does the harness gate's listener subscription.
    assert not hasattr(gate_cls, "wait_until_resumed")
    assert not hasattr(gate_cls, "on_change")


# --------------------------------------------------------------- fact 2 --


def test_production_loop_gate_protocol_is_the_harness_gate() -> None:
    gate = harness.PauseGate()
    assert callable(getattr(gate, "wait_until_resumed", None))
    assert callable(getattr(gate, "on_change", None))
    # Interrupt escape: a wait released by the interrupt returns False
    # and leaves the gate engaged (cancelling one turn never unfreezes
    # the process). This is the exact contract conversation_loop and
    # the tool wrappers rely on.
    import threading

    gate.pause()
    interrupt = threading.Event()
    interrupt.set()
    assert gate.wait_until_resumed(interrupt) is False
    assert gate.paused is True
    gate.resume()
    assert gate.wait_until_resumed(interrupt) is True


# --------------------------------------------------------------- fact 3 --


@pytest.mark.parametrize("channel_cls", _steer_channel_classes())
def test_live_steer_channel_is_claim_settle_without_credentials(
    channel_cls: type,
) -> None:
    for name in ("enqueue", "begin_claim", "accept", "reject", "take_deferred"):
        assert callable(getattr(channel_cls, name, None)), (channel_cls, name)
    assert not hasattr(channel_cls, "submit")
    assert not hasattr(channel_cls, "steer")


def test_production_steer_is_credential_bound() -> None:
    token = "wave7-pin-token-0123456789"
    queue = PromptQueue(steer_token=token)
    with pytest.raises(PermissionError):
        queue.submit("redirect", kind="steer", origin="operator", steer_token="wrong")
    item = queue.submit("redirect", kind="steer", origin="operator", steer_token=token)
    assert item.text == "redirect"


# --------------------------------------------------------------- fact 4 --


def test_turn_cycle_parks_on_engaged_gate() -> None:
    cycle = native.TurnCycle()
    assert cycle.action(gate_engaged=False) == "call_model"
    assert cycle.action(gate_engaged=True) == "parked"


# --------------------------------------------------------------- fact 5 --


def test_core_bundle_carries_no_pause_or_steer_member() -> None:
    fields = {field.name for field in dataclasses.fields(CoreBundle)}
    assert fields == {
        "inbox",
        "decisions",
        "trace_log",
        "auto_retry",
        "turn_boundaries",
        "refine_trigger",
        "capabilities",
    }

    class _Agent:
        pass

    agent = _Agent()
    bundle = attach_core(agent)
    assert agent.core_bundle is bundle
    # attach_core never installs a pause gate: the slot stays the host's
    # to fill with the harness gate (or leave unset).
    assert getattr(agent, "pause_gate", None) is None
