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

This check only reports the observed state; it never fails setup. The
report names exactly what was observed — which marker is missing, what
entries a partial checkout actually holds, or a non-directory path in
the way — so a partial or corrupt legacy checkout stays inspectable in
the setup output instead of passing silently.
"""

from __future__ import annotations

from pathlib import Path

INIT_COMMAND = "git submodule update --init --recursive"
EMPTY_PRIME = (
    "prime-agent submodule is empty (expected post-port state; the "
    "submodule is retired by the three-agent port). A legacy checkout "
    f"can be restored with: {INIT_COMMAND}"
)


def submodule_status(root: Path, name: str, marker: str) -> tuple[str, str]:
    """Classify one submodule checkout's on-disk state.

    Returns ``(category, message)`` with category one of ``populated``,
    ``partial``, ``corrupt`` or ``absent``. This is the single
    classifier for submodule state: the setup check
    (``check_submodules``) and the grokbot doctor both report from it,
    so the two surfaces can never disagree about the same on-disk
    state. Classification never raises: a checkout directory that
    cannot be listed is reported as ``corrupt`` with the OS error
    named, instead of crashing the report that is supposed to name
    the observed state.
    """
    checkout = root / name
    if (checkout / marker).is_file():
        return "populated", (
            f"{name} submodule populated (legacy checkout; removal scheduled in Wave 7)"
        )
    if checkout.is_file():
        return "corrupt", (
            f"{name} submodule path is a file, not a checkout directory "
            "(corrupt legacy state; removal scheduled in Wave 7)"
        )
    if checkout.is_dir():
        try:
            entries = sorted(entry.name for entry in checkout.iterdir())
        except OSError as exc:
            return "corrupt", (
                f"{name} submodule directory cannot be listed ({exc}); "
                "corrupt legacy state; removal scheduled in Wave 7"
            )
        if entries:
            listed = ", ".join(entries[:5])
            if len(entries) > 5:
                listed += f", +{len(entries) - 5} more"
            return "partial", (
                f"{name} submodule partially populated "
                f"(marker {marker} missing; {len(entries)} entries present: "
                f"{listed}; legacy checkout; removal scheduled in Wave 7)"
            )
    return "absent", f"{name} submodule absent (expected post-port state)"


def submodule_state(root: Path, name: str, marker: str) -> str:
    """The message half of :func:`submodule_status`."""
    return submodule_status(root, name, marker)[1]


def check_submodules(root: Path) -> tuple[bool, str]:
    """Report submodule state; absence is expected and never fails.

    ``prime-agent`` (marker ``Cargo.toml``) and ``redteam`` (marker
    ``package.json``) are both retired submodules: populated, partial
    and absent checkouts all pass, with the observed state — including
    what a partial checkout actually contains — named in the detail.
    """
    prime = submodule_state(root, "prime-agent", "Cargo.toml")
    redteam = submodule_state(root, "redteam", "package.json")
    return True, f"{prime}; {redteam}"
