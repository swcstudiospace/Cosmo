# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Locate the pinned MIT Prime checkout and import its runtime in place.

This loads ``prime-agent/prime-agent-runtime`` (see VENDOR.md) by putting that
source tree on ``sys.path``. It does not copy the Prime runtime into Omega.
"""

from __future__ import annotations

import importlib
import sys
import tomllib
from pathlib import Path
from types import ModuleType

_RUNTIME: ModuleType | None = None


def checkout_root() -> Path:
    """Return the pinned ``prime-agent/`` checkout beside the ``omega_prime`` package."""
    return Path(__file__).resolve().parents[2] / "prime-agent"


def runtime_src() -> Path:
    """Return ``prime-agent/prime-agent-runtime/src``, the import root for ``rlm``."""
    return checkout_root() / "prime-agent-runtime" / "src"


_RUNTIME_SUBMODULES = ("bash", "factory", "harness", "repl")


def _runtime_package_complete(src: Path) -> bool:
    """True only when the real ``rlm`` package is verifiably present.

    The check names the package file and every submodule this module
    imports. A bare directory — an empty or partial checkout — is not
    enough: without this, the directory would still be inserted at
    ``sys.path[0]`` and ``import rlm`` could fall through to a
    shadowing ``rlm`` module elsewhere on the path instead of failing
    closed.
    """
    package = src / "rlm"
    if not (package / "__init__.py").is_file():
        return False
    return all(
        (package / f"{name}.py").is_file()
        or (package / name / "__init__.py").is_file()
        for name in _RUNTIME_SUBMODULES
    )


def ensure_runtime_imported() -> ModuleType:
    """Insert the Prime runtime source on ``sys.path`` once and import real ``rlm``.

    Post-port (Wave 4): an absent ``prime-agent`` checkout is the expected
    state, so this raises a clear ``ImportError`` naming the unavailable
    runtime instead of a bare ``ModuleNotFoundError`` for ``rlm``. The
    checkout is verified complete (see ``_runtime_package_complete``)
    before its source directory touches ``sys.path``: an empty or
    partial checkout fails closed the same way, and never leaves a
    path entry behind that a foreign ``rlm`` module could resolve
    through. Callers in the kernel-coupled families surface that as an
    explicit unavailable result; no other host path may call this.
    """
    global _RUNTIME
    if _RUNTIME is not None:
        return _RUNTIME
    if not _runtime_package_complete(runtime_src()):
        raise ImportError(
            "prime runtime unavailable: prime-agent checkout is absent "
            "or incomplete (expected post-port state; the kernel-coupled "
            "prime/rlm families retire in Wave 7)"
        )
    src = str(runtime_src())
    inserted = src not in sys.path
    if inserted:
        sys.path.insert(0, src)
    try:
        import rlm

        # The submodule imports are driven by the same
        # _RUNTIME_SUBMODULES tuple the completeness check verifies,
        # so the list cannot drift from the imports actually performed.
        for name in _RUNTIME_SUBMODULES:
            importlib.import_module(f"rlm.{name}")
    except BaseException:
        # A complete-looking checkout whose imports still fail must not
        # leave the path entry behind: _RUNTIME stays unset, so a later
        # import of rlm would otherwise resolve through the stale
        # entry instead of failing closed (F-15).
        if inserted:
            sys.path.remove(src)
        raise

    _RUNTIME = rlm
    return rlm


def workspace_members() -> list[str]:
    """Shipped crate names from ``prime-agent/Cargo.toml`` ``members``, in file order.

    A member whose own manifest sets ``publish = false`` is upstream dev tooling
    (``pa-perf``: the corpus generator and bench harness, which never ships), not
    a library the native bridge links, so it is left out.

    Post-port (Wave 4): an absent checkout is the expected state and
    yields an empty list rather than raising, so status callers degrade
    cleanly (``native_status`` reports ``loaded: False``).
    """
    root = checkout_root()
    if not (root / "Cargo.toml").is_file():
        return []
    cargo = tomllib.loads((root / "Cargo.toml").read_text(encoding="utf-8"))
    members: list[str] = []
    for member in cargo["workspace"]["members"]:
        manifest = tomllib.loads(
            (root / member / "Cargo.toml").read_text(encoding="utf-8")
        )
        if manifest.get("package", {}).get("publish", True) is False:
            continue
        members.append(Path(member).name)
    return members
