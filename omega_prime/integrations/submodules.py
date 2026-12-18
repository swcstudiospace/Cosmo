# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Submodule checkout state, post-port.

The ``prime-agent`` and ``redteam`` submodules are being retired by the
three-agent port programme (port matrix rows A16/A17): their consumers
were decoupled in Wave 4 and the gitlinks themselves are deleted in
Wave 7. An absent or empty submodule checkout is therefore the
EXPECTED state, not a setup failure — this supersedes the shipped v19
behaviour, under which an empty ``prime-agent`` checkout failed setup
(conflict C2; the v19 milestone record is revised accordingly).

This check only reports the observed state; it never fails setup.
"""

from __future__ import annotations

from pathlib import Path

# Deprecated legacy constants, retained for import compatibility: an earlier
# revision exported these names and external importers may still reference
# them. They describe the pre-port failure/remediation wording only;
# ``check_submodules`` no longer fails on an absent prime-agent checkout.
INIT_COMMAND = "git submodule update --init --recursive"
EMPTY_PRIME = (
    "prime-agent submodule is empty; run "
    "`git submodule update --init --recursive` to initialise it"
)


def _state(root: Path, name: str, marker: str) -> str:
    checkout = root / name
    if (checkout / marker).is_file():
        return (
            f"{name} submodule populated (legacy checkout; removal scheduled in Wave 7)"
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
            "(legacy checkout; removal scheduled in Wave 7)"
        )
    return f"{name} submodule absent (expected post-port state)"


def check_submodules(root: Path) -> tuple[bool, str]:
    """Report submodule state; absence is expected and never fails.

    ``prime-agent`` (marker ``Cargo.toml``) and ``redteam`` (marker
    ``package.json``) are both retired submodules: populated, partial
    and absent checkouts all pass, with the state named in the detail.
    """
    prime = _state(root, "prime-agent", "Cargo.toml")
    redteam = _state(root, "redteam", "package.json")
    return True, f"{prime}; {redteam}"
