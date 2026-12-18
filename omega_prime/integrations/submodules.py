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


def _prime_verified(checkout: Path) -> bool:
    """Share checkout.py pin/cleanliness verification for setup/doctor."""
    try:
        from omega_prime.prime_kernel.checkout import _verify_checkout

        _verify_checkout(checkout)
    except (ImportError, OSError):
        return False
    return True


def _state(root: Path, name: str, marker: str) -> tuple[str, bool]:
    """Return (detail, populated) for one submodule checkout."""
    checkout = root / name
    marker_path = checkout / marker
    if (
        marker_path.is_file()
        and not marker_path.is_symlink()
        and not checkout.is_symlink()
    ):
        if name == "prime-agent" and not _prime_verified(checkout):
            return (
                f"{name} submodule populated but unverified "
                "(checkout does not match the pinned commit or is not clean; "
                "the runtime will refuse to import it)",
                False,
            )
        return (
            f"{name} submodule populated (verified pinned checkout; "
            "legacy checkout; removal scheduled in Wave 7)"
            if name == "prime-agent"
            else f"{name} submodule populated (legacy checkout; removal scheduled in Wave 7)",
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
