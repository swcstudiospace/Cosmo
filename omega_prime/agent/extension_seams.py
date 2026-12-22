"""Extension seam patterns (Wave 6: row O-10).

**Pattern → Python** in the port matrix: oh-my-pi's extensibility
layer (`packages/coding-agent/src/extensibility/`) is a *seam
discipline*, and Omega Prime already has the live seams (the loop's
`ExtensionHooks`, prime hooks, skills). What transfers is the
discipline an extension system is judged by:

- **Named hook points, closed set** — an extension hooks a point the
  host *publishes*; there is no monkey-patching a seam into being.
  The catalogue below is the shape: each point names when it fires
  and what it may change.
- **Capability declaration** — an extension declares the capabilities
  it needs in its manifest, and the host grants the intersection
  with its own policy; an undeclared capability is not granted
  late, at call time, by accident.
- **Refusal is data** — a hook that refuses returns its refusal; it
  does not raise through the host's turn. (The loop's own
  `run_before_model` already treats a hook's stop this way.)
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class HookPoint:
    name: str
    fires: str  # when in the turn lifecycle
    may_mutate: tuple[str, ...] = ()


HOOK_POINTS: tuple[HookPoint, ...] = (
    HookPoint("before_model", "before each model call", ("messages", "tools")),
    HookPoint("after_tool_round", "after a tool round lands", ("messages",)),
    HookPoint("on_turn_end", "at turn finalization", ()),
)


def hook_point(name: str) -> HookPoint | None:
    for point in HOOK_POINTS:
        if point.name == name:
            return point
    return None


@dataclass(frozen=True)
class ExtensionManifest:
    """What an extension asks for, as data (O-10)."""

    name: str
    hooks: tuple[str, ...] = ()
    capabilities: frozenset[str] = frozenset()

    def unknown_hooks(self) -> list[str]:
        return [h for h in self.hooks if hook_point(h) is None]


def grant_capabilities(
    manifest: ExtensionManifest, host_policy: frozenset[str]
) -> frozenset[str]:
    """The granted set: declared ∩ policy. Undeclared capabilities
    are never in the result, whatever the policy allows."""
    return manifest.capabilities & host_policy


__all__ = [
    "HOOK_POINTS",
    "ExtensionManifest",
    "HookPoint",
    "grant_capabilities",
    "hook_point",
]
