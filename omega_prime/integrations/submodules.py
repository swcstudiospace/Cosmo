# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Submodule checkout state.

Restores the shipped v19 contract: an empty, absent or partially
populated ``prime-agent`` checkout fails setup with ``EMPTY_PRIME`` —
the kernel-coupled code still expects a complete tree, and silently
passing a corrupted/partial legacy checkout hides that. ``redteam``
stays optional and is reported by state only.
"""

from __future__ import annotations

from pathlib import Path

INIT_COMMAND = "git submodule update --init --recursive"
EMPTY_PRIME = (
    "prime-agent submodule is empty; run "
    "`git submodule update --init --recursive` to initialise it"
)


def _state(root: Path, name: str, marker: str) -> tuple[str, bool]:
    """Return (detail, populated) for one submodule checkout."""
    checkout = root / name
    if (checkout / marker).is_file():
        return (
            f"{name} submodule populated (legacy checkout; removal scheduled in Wave 7)",
            True,
        )
    try:
        partially_populated = checkout.is_dir() and any(checkout.iterdir())
    except OSError:
        # Unreadable directory (e.g. PermissionError from iterdir):
        # report the partial state instead of crashing setup/doctor.
        partially_populated = True
    if partially_populated:
        return (
            f"{name} submodule partially populated "
            "(legacy checkout; removal scheduled in Wave 7)",
            False,
        )
    return f"{name} submodule absent (expected post-port state)", False


def check_submodules(root: Path) -> tuple[bool, str]:
    """Report submodule state (v19 contract).

    ``prime-agent`` (marker ``Cargo.toml``) must be populated: an
    absent, empty or partially populated checkout fails setup with
    ``EMPTY_PRIME``. ``redteam`` (marker ``package.json``) is optional:
    populated, partial and absent checkouts all pass, with the state
    named in the detail.
    """
    prime, prime_populated = _state(root, "prime-agent", "Cargo.toml")
    redteam, _redteam_populated = _state(root, "redteam", "package.json")
    if not prime_populated:
        return False, EMPTY_PRIME
    return True, f"{prime}; {redteam}"
