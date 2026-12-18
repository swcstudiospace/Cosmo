# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Submodule checkout state.

Wave-4 (post-port) contract, aligned with ``grokbot/doctor`` and
MILESTONES.md: an absent or empty ``prime-agent`` checkout is the
expected post-port state and passes setup. A populated checkout that
is unverified (does not match the pinned commit) or a partially
populated tree still fails setup with ``EMPTY_PRIME``, because a
present-but-corrupt legacy runtime must not pass silently.
``redteam`` stays optional and is reported by state only.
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
    except (ImportError, OSError, TypeError, AttributeError, ValueError):
        return False
    return True


def _prime_registered(root: Path) -> bool:
    gitmodules = root / ".gitmodules"
    try:
        return gitmodules.is_file() and "prime-agent" in gitmodules.read_text(
            encoding="utf-8", errors="ignore"
        )
    except OSError:
        return False


def _state(root: Path, name: str, marker: str) -> tuple[str, bool, str]:
    """Return (detail, populated, state) for one submodule checkout."""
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
                "unverified",
            )
        return (
            f"{name} submodule populated (verified pinned checkout; "
            "legacy checkout; removal scheduled in Wave 7)"
            if name == "prime-agent"
            else f"{name} submodule populated (legacy checkout; removal scheduled in Wave 7)",
            True,
            "populated",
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
            "partial",
        )
    detail = f"{name} submodule absent (expected post-port state)"
    if name == "prime-agent" and _prime_registered(root):
        detail += "; still registered in .gitmodules (gitlink removed in Wave 7)"
    return detail, False, "absent"


def check_submodules(root: Path) -> tuple[bool, str]:
    """Report submodule state (Wave-4 post-port contract).

    ``prime-agent`` absent/empty passes (expected post-port state, as
    in doctor); a populated verified checkout passes; a populated
    unverified or partially populated checkout fails with
    ``EMPTY_PRIME``. ``redteam`` (marker ``package.json``) is optional:
    populated, partial and absent checkouts all pass, with the state
    named in the detail.
    """
    prime, _prime_populated, prime_state = _state(root, "prime-agent", "Cargo.toml")
    redteam, _redteam_populated, _redteam_state = _state(
        root, "redteam", "package.json"
    )
    if prime_state not in ("populated", "absent"):
        return False, EMPTY_PRIME
    return True, f"{prime}; {redteam}"
