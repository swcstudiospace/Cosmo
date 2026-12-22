"""The native-core surface: Rust engine mechanics behind PyO3, with a
supported pure-Python fallback.

This package owns loading, typing and fallback for the compiled module
``omega_prime._native`` (precedent L2 from the Wave 2 architecture
record: the wrapper package owns loading; the Rust side stays ignorant
of the host). The probe runs **once at import**: the compiled module
is used only when it imports cleanly *and* its contract version matches
:data:`CONTRACT_VERSION`. Absent or mismatched, the pure-Python
implementations in :mod:`omega_prime.native.fallback` serve the
identical protocol — a supported configuration, not a degradation
(pyo3-contract.md §6). Which configuration is live is recorded in
:func:`capability_fragment` (``native_core: rust | python``), the
evidence task 76's capability fingerprint consumes.

Nothing else in ``omega_prime`` imports ``omega_prime._native``
directly; this package is the only door.
"""

from __future__ import annotations

import logging
from typing import Any

from .errors import ContractVersionError, NativeCoreError
from .schema import CONTRACT_VERSION, EVENT_DETAILS, export_schema

__all__ = [
    "CONTRACT_VERSION",
    "EVENT_DETAILS",
    "IMPLEMENTATION",
    "ContractVersionError",
    "DispatchRound",
    "EventLog",
    "LiveSteerChannel",
    "LoopEngine",
    "NativeCoreError",
    "PauseGate",
    "ScriptedModel",
    "TurnCycle",
    "apply_edit",
    "capabilities",
    "capability_fragment",
    "core_version",
    "diff_changes",
    "export_schema",
    "join_additional_context",
    "same_tool_schemas",
    "structured_patch",
    "unified_diff",
    "validate_tool_arguments",
    "wire_content_hash",
]

_log = logging.getLogger(__name__)


def _probe() -> Any:
    """Import the compiled module once; return it or ``None``.

    A version mismatch is a deliberate fail-closed (C-3): the fallback
    serves the run and the mismatch is logged loudly, never silently
    half-bound.
    """
    try:
        from omega_prime import _native
    except Exception as exc:  # module absent or broken: fallback serves
        _log.info("omega_prime._native unavailable (%s); using Python fallback", exc)
        return None
    try:
        caps = _native.capabilities()
    except Exception as exc:
        _log.warning("omega_prime._native probe failed (%s); using Python fallback", exc)
        return None
    if caps.get("contract_version") != CONTRACT_VERSION:
        _log.warning(
            "omega_prime._native contract version %r != Python %r; "
            "using Python fallback (fail-closed)",
            caps.get("contract_version"),
            CONTRACT_VERSION,
        )
        return None
    return _native


_NATIVE = _probe()

#: Which implementation serves this process: ``"rust"`` or ``"python"``.
IMPLEMENTATION = "rust" if _NATIVE is not None else "python"

if _NATIVE is not None:
    from .native_impl import NativeDispatchRound as DispatchRound
    from .native_impl import NativeEventLog as EventLog
    from .native_impl import NativeLiveSteerChannel as LiveSteerChannel
    from .native_impl import NativeLoopEngine as LoopEngine
    from .native_impl import NativePauseGate as PauseGate
    from .native_impl import NativeScriptedModel as ScriptedModel
    from .native_impl import NativeTurnCycle as TurnCycle
    from .native_impl import (
        apply_edit,
        diff_changes,
        join_additional_context,
        same_tool_schemas,
        structured_patch,
        unified_diff,
        validate_tool_arguments,
        wire_content_hash,
    )
else:
    from .fallback import FallbackDispatchRound as DispatchRound
    from .fallback import FallbackEventLog as EventLog
    from .fallback import FallbackLiveSteerChannel as LiveSteerChannel
    from .fallback import FallbackLoopEngine as LoopEngine
    from .fallback import FallbackPauseGate as PauseGate
    from .fallback import FallbackScriptedModel as ScriptedModel
    from .fallback import FallbackTurnCycle as TurnCycle
    from .fallback import (
        apply_edit,
        diff_changes,
        join_additional_context,
        same_tool_schemas,
        structured_patch,
        unified_diff,
        validate_tool_arguments,
        wire_content_hash,
    )


def core_version() -> str | None:
    """Version of the compiled Rust core, or ``None`` on the fallback."""
    if _NATIVE is None:
        return None
    return _NATIVE.core_version()


def capabilities() -> dict[str, Any]:
    """The effective capability document for this process.

    On the native path this is the core's own document; on the
    fallback the same subsystems are reported, served by Python. The
    ``native_core`` key records which side served them.
    """
    if _NATIVE is not None:
        caps = dict(_NATIVE.capabilities())
    else:
        caps = {
            "contract_version": CONTRACT_VERSION,
            "subsystems": {
                "loop_engine": True,
                "dispatch": True,
                "events": True,
                "compact": False,
                "primitives": True,
            },
            "scripted_model": True,
        }
    caps["native_core"] = IMPLEMENTATION
    return caps


def capability_fragment() -> dict[str, Any]:
    """The ``native_core`` evidence fragment for the capability
    fingerprint: which engine configuration is live in this process."""
    return {
        "native_core": IMPLEMENTATION,
        "contract_version": CONTRACT_VERSION,
        "core_version": core_version(),
    }
