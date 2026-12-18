# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Spectrum Web Co
"""Locate the pinned MIT Prime checkout and import its runtime in place.

This loads ``prime-agent/prime-agent-runtime`` (see VENDOR.md) by putting that
source tree on ``sys.path``. It does not copy the Prime runtime into Omega.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tomllib
from pathlib import Path
from types import ModuleType

_RUNTIME: ModuleType | None = None

# Env vars that can redirect git away from the checkout being verified
# (or inject config); never inherited by verification invocations.
_GIT_ENV_REDIRECT = frozenset(
    {
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_NAMESPACE",
        "GIT_INDEX_FILE",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_COMMON_DIR",
        "GIT_CONFIG",
        "GIT_CONFIG_COUNT",
    }
)


def checkout_root() -> Path:
    """Return the pinned ``prime-agent/`` checkout beside the ``omega_prime`` package."""
    return Path(__file__).resolve().parents[2] / "prime-agent"


def runtime_src() -> Path:
    """Return ``prime-agent/prime-agent-runtime/src``, the import root for ``rlm``."""
    return checkout_root() / "prime-agent-runtime" / "src"


def _git(root: Path, *args: str) -> subprocess.CompletedProcess:
    """Run git against ``root`` without honoring the checkout's own config.

    A planted ``.git/config`` must not be able to execute code (hooks,
    fsmonitor, pager, filters) or redirect the repository while we are
    merely verifying it, so system/global config is disabled, redirect
    env vars are dropped, dangerous local settings are overridden on
    the command line (which outranks local config, includes included),
    and optional locks are not taken.
    """
    env = {
        key: value
        for key, value in os.environ.items()
        if key not in _GIT_ENV_REDIRECT
        and not key.startswith(("GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_"))
    }
    env.update(
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_CONFIG_SYSTEM="/dev/null",
        GIT_TERMINAL_PROMPT="0",
    )
    return subprocess.run(
        [
            "git",
            "--no-optional-locks",
            "-C",
            str(root),
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.pager=cat",
            "-c",
            "core.attributesFile=/dev/null",
            "-c",
            "protocol.allow=never",
            *args,
        ],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
        env=env,
    )


def _unverified(detail: str) -> ImportError:
    return ImportError(
        f"prime runtime unavailable: prime-agent checkout is unverified ({detail})"
    )


def _refuse_symlink_components(root: Path) -> None:
    """Refuse any symlink from ``root`` through the imported ``rlm`` package."""
    src = root / "prime-agent-runtime" / "src"
    candidates = [root, root / "prime-agent-runtime", src, src / "rlm"]
    global_src = runtime_src()
    candidates += [global_src, global_src / "rlm"]
    seen: set[Path] = set()
    for candidate in candidates:
        if candidate in seen:
            continue
        seen.add(candidate)
        if candidate.is_symlink():
            raise _unverified(
                f"{candidate} is a symlink; refusing to import through it"
            )


def _allowed_gitdir_roots(root: Path) -> tuple[Path, Path]:
    resolved_root = root.resolve()
    # A standalone clone keeps its gitdir inside the checkout; a
    # submodule keeps it under the parent repo's ``.git/modules/``.
    # Anything else is an attacker-controlled repository whose index
    # could report a clean status for a dirty tree.
    return resolved_root, resolved_root.parent / ".git"


def _resolve_gitdir(root: Path, git_entry: Path) -> Path:
    """Resolve ``.git`` and refuse a gitdir outside the checkout/parent repo."""
    allowed = _allowed_gitdir_roots(root)
    if git_entry.is_dir():
        resolved = git_entry.resolve()
    elif git_entry.is_file():
        try:
            first = git_entry.read_text(encoding="utf-8", errors="strict").splitlines()[0]
        except (OSError, ValueError, IndexError) as exc:
            raise _unverified("unreadable .git file") from exc
        if not first.startswith("gitdir:"):
            raise _unverified(".git file does not name a gitdir")
        target = Path(first[len("gitdir:") :].strip())
        if not target.is_absolute():
            target = root / target
        resolved = target.resolve()
    else:
        raise _unverified("missing .git metadata")
    if not any(resolved == base or resolved.is_relative_to(base) for base in allowed):
        raise _unverified(f"gitdir {resolved} is outside the checkout")
    common = resolved / "commondir"
    if common.is_file() and not common.is_symlink():
        try:
            common_target = Path(
                common.read_text(encoding="utf-8", errors="strict").strip()
            )
        except (OSError, ValueError) as exc:
            raise _unverified("unreadable commondir") from exc
        if not common_target.is_absolute():
            common_target = resolved / common_target
        common_resolved = common_target.resolve()
        if not any(
            common_resolved == base or common_resolved.is_relative_to(base)
            for base in allowed
        ):
            raise _unverified(f"commondir {common_resolved} is outside the checkout")
    return resolved


def _verify_checkout(root: Path) -> None:
    """Refuse to import ``rlm`` from an unverified checkout tree.

    A tree with ``runtime_src`` but no ``Cargo.toml`` marker (a partial
    or planted checkout) is never imported into the host process. When
    git metadata is present, HEAD must equal the pinned commit in
    ``omega_prime/contracts/prime-agent.pin.json``, the origin remote
    must match the pin, the pinned tree object must exist in the local
    object store, and the working tree must be clean — a HEAD-string
    match alone proves nothing about the files about to be imported.
    Symlinked markers/gitdir are refused so verification cannot be
    redirected outside the checkout.
    """
    cargo = root / "Cargo.toml"
    git_entry = root / ".git"
    if cargo.is_symlink() or not cargo.is_file():
        raise ImportError(
            "prime runtime unavailable: prime-agent checkout is unverified "
            "(missing Cargo.toml marker; refusing to import runtime_src "
            "from a partially populated tree)"
        )
    if git_entry.is_symlink() or not git_entry.exists():
        raise ImportError(
            "prime runtime unavailable: prime-agent checkout is unverified "
            "(missing .git metadata; refusing to import runtime_src "
            "from a tree whose pinned commit cannot be verified)"
        )
    _refuse_symlink_components(root)
    _resolve_gitdir(root, git_entry)
    pin_path = Path(__file__).resolve().parents[1] / "contracts" / "prime-agent.pin.json"
    try:
        pin = json.loads(pin_path.read_text(encoding="utf-8"))
        pinned = pin["commit"]
    except (OSError, ValueError, KeyError) as exc:
        raise ImportError(
            "prime runtime unavailable: cannot read pinned prime-agent commit"
        ) from exc
    try:
        result = _git(root, "rev-parse", "HEAD")
        remote = _git(root, "config", "--get", "remote.origin.url")
        tree = _git(root, "rev-parse", "--verify", f"{pinned}^{{tree}}")
        status = _git(root, "status", "--porcelain", "--untracked-files=all")
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ImportError(
            "prime runtime unavailable: cannot verify prime-agent HEAD"
        ) from exc
    head = result.stdout.strip()
    if result.returncode != 0 or head != pinned:
        raise ImportError(
            f"prime runtime unavailable: prime-agent checkout HEAD {head!r} "
            f"does not match pinned commit {pinned!r}"
        )
    expected_remote = pin.get("remote")
    if expected_remote and remote.stdout.strip() != expected_remote:
        raise ImportError(
            "prime runtime unavailable: prime-agent checkout origin "
            "does not match the pinned remote"
        )
    if tree.returncode != 0:
        raise ImportError(
            "prime runtime unavailable: pinned prime-agent commit tree "
            "is absent from the local object store"
        )
    if status.returncode != 0 or status.stdout.strip():
        raise ImportError(
            "prime runtime unavailable: prime-agent working tree is "
            "dirty; refusing to import runtime_src that does not match "
            "the pinned commit"
        )


def ensure_runtime_imported() -> ModuleType:
    """Insert the Prime runtime source on ``sys.path`` once and import real ``rlm``.

    Post-port (Wave 4): an absent ``prime-agent`` checkout is the expected
    state, so this raises a clear ``ImportError`` naming the unavailable
    runtime instead of a bare ``ModuleNotFoundError`` for ``rlm``. Callers
    in the kernel-coupled families surface that as an explicit
    unavailable result; no other host path may call this.
    """
    global _RUNTIME
    if _RUNTIME is not None:
        return _RUNTIME
    if not runtime_src().is_dir():
        raise ImportError(
            "prime runtime unavailable: prime-agent checkout is absent "
            "(expected post-port state; the kernel-coupled prime/rlm "
            "families retire in Wave 7)"
        )
    _verify_checkout(checkout_root())
    src = str(runtime_src())
    if src not in sys.path:
        sys.path.insert(0, src)
    import rlm
    import rlm.bash
    import rlm.factory
    import rlm.harness
    import rlm.repl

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
