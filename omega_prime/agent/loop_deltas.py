"""Conversation-loop deltas (Wave 5 row H-1, hermes-agent port).

Omega Prime's conversation loop is already Hermes-derived (the PR
#149 contract types in ``conversation_loop.py``). H-1 is therefore a
**deltas-only** row: this module ports the init-time pieces Hermes
keeps outside its loop proper, in the split shape Hermes itself
adopted — never a re-port of the loop.

The deltas:

* **Chain setup** (``_init_fallback_chain``): the ordered backup list
  is normalized once at init, the walk index starts at 0, and the
  legacy single-model view is simply the chain's first entry.
* **The fallback notice**: when a fallback rung answers, the user
  sees which provider took over — the notice is computed at switch
  time and carried on the route state until the turn surfaces it.
* **Per-rung api_mode** (``recompute_init_fallback_api_mode``): a
  fallback rung gets *its own* api mode, not the unreachable
  primary's — a primary configured for the Responses API must not
  leave a chat-completions fallback silently dropping reasoning
  content. An entry's explicit ``api_mode`` wins; otherwise the mode
  is recomputed for the rung; a detection failure keeps the primary's
  mode and never blocks the fallback itself.
* **Route rebinding**: the credential pool follows the rung, so
  401/429 recovery rotates the rung's accounts, never the unreachable
  primary's.

The state these deltas operate on is a small dataclass, not the loop
object: the loop adopts the fields it needs.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from omega_prime.agent.auxiliary_resilience import normalize_fallback_entries


@dataclass
class LoopRouteState:
    """The route a loop session currently rides, plus its fallback
    bookkeeping. ``pending_fallback_notice`` is set at switch time and
    cleared by whichever surface shows it."""

    provider: str
    model: str
    api_mode: str = "chat_completions"
    fallback_chain: list[dict[str, Any]] = field(default_factory=list)
    fallback_index: int = 0
    fallback_activated: bool = False
    pending_fallback_notice: str | None = None

    @property
    def fallback_model(self) -> dict[str, Any] | None:
        """The legacy single-model view: the chain's first entry."""
        return self.fallback_chain[0] if self.fallback_chain else None


def init_fallback_chain(state: LoopRouteState, fallback_model: Any) -> list[dict[str, Any]]:
    """Set up the ordered backup chain on the route state (Hermes
    ``_init_fallback_chain``). Returns the normalized chain."""
    state.fallback_chain = normalize_fallback_entries(fallback_model)
    state.fallback_index = 0
    return state.fallback_chain


def fallback_notice(
    primary_provider: str, primary_model: str, fb_provider: str, fb_model: str
) -> str:
    """The user-visible switch notice: which provider was chosen,
    which one is actually answering."""
    return (
        f"Provider fallback: {primary_provider}/{primary_model} unavailable; "
        f"using {fb_provider}/{fb_model}"
    )


def recompute_fallback_api_mode(
    entry: dict[str, Any],
    primary_api_mode: str,
    api_mode_for_model: Callable[[str, str, str | None], str] | None,
) -> str:
    """The api mode a fallback rung should ride.

    The entry's explicit ``api_mode`` wins. Otherwise the mode is
    recomputed for the rung's provider/model (and its base URL) via
    ``api_mode_for_model``; any failure in that detection — including
    no detector supplied — keeps the primary's mode, because a wrong
    guess must never block the fallback itself.
    """
    explicit = entry.get("api_mode")
    if explicit:
        return str(explicit)
    if api_mode_for_model is None:
        return primary_api_mode
    try:
        return api_mode_for_model(
            str(entry["provider"]), str(entry["model"]), entry.get("base_url")
        )
    except Exception:
        return primary_api_mode


def apply_fallback_pick(
    state: LoopRouteState,
    entry: dict[str, Any],
    resolved_model: str | None,
    *,
    api_mode_for_model: Callable[[str, str, str | None], str] | None = None,
) -> str:
    """Move the route state onto a picked fallback rung: provider and
    model switch, the fallback is marked activated, the notice is
    staged for the turn to surface, and the rung's own api mode is
    computed. Returns the staged notice."""
    notice = fallback_notice(
        state.provider, state.model, str(entry["provider"]), str(entry["model"])
    )
    state.provider = str(entry["provider"])
    state.model = resolved_model or str(entry["model"])
    state.api_mode = recompute_fallback_api_mode(entry, state.api_mode, api_mode_for_model)
    state.fallback_activated = True
    state.pending_fallback_notice = notice
    return notice


def take_fallback_notice(state: LoopRouteState) -> str | None:
    """Surface-and-clear: the notice is shown exactly once."""
    notice = state.pending_fallback_notice
    state.pending_fallback_notice = None
    return notice
