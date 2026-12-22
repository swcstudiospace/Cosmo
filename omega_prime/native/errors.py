"""Typed errors for the native-core binding.

Rust core errors map onto the ordinary Python exception vocabulary the
contract already uses (``ValueError`` for refused submissions,
``PermissionError`` for steer authorization, ``RuntimeError`` for
lifecycle refusals). The two classes here are for failures *of the
binding itself*: a Rust panic caught at the shim boundary, and a
contract-version mismatch at probe time (pyo3-contract.md §5/§6).
"""

from __future__ import annotations


class NativeCoreError(RuntimeError):
    """The native core failed at the binding boundary.

    Raised when the Rust side panics (the shim catches the panic and
    re-raises it as this class — a panic never crosses the boundary as
    a process abort) or when the compiled module misbehaves in a way
    that is not a contract-level refusal.
    """


class ContractVersionError(NativeCoreError):
    """The compiled module's contract version does not match Python's.

    The wrapper treats this as fail-closed: the pure-Python fallback
    serves the run and the mismatch is logged, never silently
    half-bound (pyo3-contract.md C-3).
    """
