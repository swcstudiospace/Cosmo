"""Provider registry: global + scoped name -> provider maps (Hermes port).

MIT port from Hermes Agent (``agent/provider_registry.py`` and the picker
surface in ``agent/provider_base.py``), (c) 2025 Nous Research, ported under
the MIT licence. Adaptations for Omega Prime: the registered type is OP's own
:class:`~omega_prime.providers.base.Provider` dataclass (the registry is
generic over it), and Hermes' profile machinery (``normalize_scope`` /
``hermes_home_key``) is replaced by an opaque scope string -- ``None`` is the
global map, any string names a scoped overlay that wins lookups for that
scope. The picker shape (``setup_schema``) mirrors Hermes' ``hermes tools``
row: name, badge, tag and env-var prompts.

The registry is bookkeeping only: it never builds requests, never reads the
network, and never resolves keys. OP's broker still owns key resolution per
request URL (see ``ProviderModel``).
"""

from __future__ import annotations

import copy
import logging
import os
import threading
from collections.abc import Callable, Mapping
from typing import Any

from omega_prime.providers.base import Provider

logger = logging.getLogger(__name__)


def lower_key(name: str) -> str:
    """Case-insensitive registry key (mirrors dispatcher normalization)."""
    return name.strip().lower()


def exact_key(name: str) -> str:
    """Exact registry key: names are keyed as registered."""
    return name


def _normalize_scope(scope: str | None) -> str | None:
    if scope is None:
        return None
    text = str(scope).strip()
    return text or None


class ProviderRegistry:
    """Global + per-scope provider map with plugin snapshot/restore support.

    ``builtin_names`` are reserved for in-tree implementations; a collision
    calls ``on_builtin_collision(key)`` and, if that returns, skips the
    registration. Re-registering an existing name overwrites (hot reload)
    and is logged. ``snapshot_registration`` / ``restore_registration`` are
    the pair a plugin system uses to unwind a registration it made.
    """

    def __init__(
        self,
        *,
        label: str = "Model",
        normalize: Callable[[str], str] = lower_key,
        builtin_names: frozenset = frozenset(),
        on_builtin_collision: Callable[[str], None] | None = None,
        lock: Any = None,
    ) -> None:
        self.label = label
        self.normalize = normalize
        self.builtin_names = builtin_names
        self._on_builtin_collision = on_builtin_collision
        self._providers: dict[str, Provider] = {}
        self._scoped_providers: dict[str, dict[str, Provider]] = {}
        self._generation = 0
        self._scoped_generations: dict[str, int] = {}
        # Generation-aware restore bookkeeping (Wave 9 follow-up to
        # PR #150): providers are value-equal dataclasses, so two
        # distinct registrations of e.g. a default GeminiProvider()
        # compare equal and a value-equality staleness check cannot
        # tell them apart. Every store into a slot bumps that slot's
        # generation, and register()/snapshot_registration() issue a
        # token recording the generation a caller-visible object was
        # current at. restore_registration() honours a token only
        # while the slot is still at that generation, and consumes it.
        # Tokens are keyed by id() and hold a strong reference to the
        # object, so an id cannot be recycled while its token lives.
        self._slot_generations: dict[tuple[str | None, str], int] = {}
        self._restore_tokens: dict[int, tuple[tuple[str | None, str], int, Any]] = {}
        # A registry whose own code re-enters it while holding the lock
        # passes an RLock.
        self._lock = lock if lock is not None else threading.Lock()
        self._log_label = label if label.isupper() else label[0].lower() + label[1:]

    def _target(self, scope: str | None, *, create: bool) -> dict[str, Provider]:
        scope = _normalize_scope(scope)
        if scope is None:
            return self._providers
        if create:
            return self._scoped_providers.setdefault(scope, {})
        return self._scoped_providers.get(scope, {})

    def _bump(self, scope: str | None) -> None:
        scope = _normalize_scope(scope)
        if scope is None:
            self._generation += 1
        else:
            self._scoped_generations[scope] = self._scoped_generations.get(scope, 0) + 1

    def register(
        self,
        provider: Provider,
        *,
        scope: str | None = None,
        _allow_builtin: bool = False,
    ) -> None:
        """Register a provider; same-name re-registration overwrites."""
        if not isinstance(provider, Provider):
            raise TypeError(
                f"register() expects a Provider instance, got {type(provider).__name__}"
            )
        raw_name = provider.name
        if not isinstance(raw_name, str) or not raw_name.strip():
            raise ValueError(f"{self.label} provider .name must be a non-empty string")
        key = self.normalize(raw_name)
        existing = None
        with self._lock:
            # Builtin check under the lock, with the deep-copy, so a
            # concurrent registration cannot race the guard.
            if key in self.builtin_names and not _allow_builtin:
                collision = True
            else:
                collision = False
                target = self._target(scope, create=True)
                existing = target.get(key)
                target[key] = copy.deepcopy(provider)
                self._bump(scope)
                slot = (_normalize_scope(scope), key)
                seq = self._slot_generations.get(slot, 0) + 1
                self._slot_generations[slot] = seq
                self._restore_tokens[id(provider)] = (slot, seq, provider)
        if collision:
            if self._on_builtin_collision is not None:
                self._on_builtin_collision(key)
            return
        if existing is not None:
            logger.debug(
                "%s provider '%s' re-registered (was %r)",
                self.label,
                key,
                type(existing).__name__,
            )
        else:
            logger.debug(
                "Registered %s provider '%s' (%s)",
                self._log_label,
                key,
                type(provider).__name__,
            )

    def merged(self, scope: str | None = None) -> dict[str, Provider]:
        """Global map overlaid with the scope's scoped map (a copy)."""
        scope = _normalize_scope(scope)
        with self._lock:
            merged = dict(self._providers)
            if scope is not None:
                merged.update(self._scoped_providers.get(scope, {}))
        return copy.deepcopy(merged)

    def list_providers(self, *, scope: str | None = None) -> list[Provider]:
        """Return all registered providers, sorted by name."""
        return sorted(self.merged(scope).values(), key=lambda p: p.name)

    def get_provider(self, name: str, *, scope: str | None = None) -> Provider | None:
        """Return the provider registered under *name* (scoped first), or None."""
        if not isinstance(name, str):
            return None
        key = self.normalize(name)
        scope = _normalize_scope(scope)
        with self._lock:
            if scope is not None:
                scoped = self._scoped_providers.get(scope, {}).get(key)
                if scoped is not None:
                    return copy.deepcopy(scoped)
            found = self._providers.get(key)
            return copy.deepcopy(found) if found is not None else None

    def registry_generation(self, *, scope: str | None = None) -> tuple:
        """Cache fingerprint ``(global_generation, scoped_generation)``."""
        scope = _normalize_scope(scope)
        with self._lock:
            scoped_generation = (
                self._scoped_generations.get(scope, 0) if scope is not None else 0
            )
            return self._generation, scoped_generation

    def snapshot_registration(
        self, name: str, *, scope: str | None = None
    ) -> Provider | None:
        """Exact-slot lookup (no global fallback) used to detect ownership."""
        with self._lock:
            key = self.normalize(name)
            found = self._target(scope, create=False).get(key)
            if found is None:
                return None
            snapshot = copy.deepcopy(found)
            slot = (_normalize_scope(scope), key)
            self._restore_tokens[id(snapshot)] = (
                slot,
                self._slot_generations.get(slot, 0),
                snapshot,
            )
            return snapshot

    def restore_registration(
        self,
        name: str,
        current: Provider,
        previous: Provider | None,
        *,
        scope: str | None = None,
    ) -> bool:
        """Restore *previous* only when *current* is still installed.

        "Still installed" is generation-aware, not just value-equal:
        the caller must hold an unconsumed token (from register() or
        snapshot_registration()) whose generation matches the slot's
        current generation. A value-equal but distinct registration
        installed since then — or a restore already performed — makes
        this restore stale and it is refused.
        """
        key = self.normalize(name)
        scope = _normalize_scope(scope)
        with self._lock:
            target = self._target(scope, create=True)
            installed = target.get(key)
            if installed is None or installed != current:
                return False
            slot = (_normalize_scope(scope), key)
            token = self._restore_tokens.get(id(current))
            if (
                token is None
                or token[0] != slot
                or token[1] != self._slot_generations.get(slot, 0)
                or token[2] is not current
            ):
                return False
            del self._restore_tokens[id(current)]
            if previous is None:
                target.pop(key, None)
            else:
                target[key] = copy.deepcopy(previous)
            self._slot_generations[slot] = self._slot_generations.get(slot, 0) + 1
            self._bump(scope)
            if scope is not None and not target:
                self._scoped_providers.pop(scope, None)
        return True

    def reset_for_tests(self) -> None:
        """Clear every registration. **Test-only.**"""
        with self._lock:
            self._providers.clear()
            self._scoped_providers.clear()
            self._scoped_generations.clear()
            self._slot_generations.clear()
            self._restore_tokens.clear()
            self._generation += 1


def setup_schema(provider: Provider) -> dict[str, Any]:
    """Picker row for one provider (Hermes ``get_setup_schema`` shape)."""
    return {
        "name": provider.name,
        "badge": "",
        "tag": "",
        "env_vars": [
            {"key": key, "prompt": "", "url": ""} for key in provider.env_vars
        ],
    }


def provider_available(
    provider: Provider, environ: Mapping[str, str] | None = None
) -> bool:
    """True when the provider can service calls, without any network use.

    A provider that needs no key is available; otherwise at least one of
    its declared env vars must be set. Mirrors the contract of Hermes'
    ``CatalogProviderBase.is_available`` (must not raise, must not call
    the network).
    """
    if getattr(provider, "dark", False):
        return False
    if not provider.requires_key:
        return True
    env = os.environ if environ is None else environ
    return any(env.get(key) for key in provider.env_vars)


def is_available_safe(provider: Provider, log: logging.Logger, fmt: str) -> bool:
    """``provider_available`` that treats an unexpected error as unavailable."""
    try:
        return provider_available(provider)
    except Exception as exc:
        log.debug(fmt, provider.name, exc)
        return False


def build_default_registry() -> ProviderRegistry:
    """A registry pre-loaded with OP's in-tree providers.

    The built-in names are protected: a later registration under one of
    those names is skipped (with a debug log) instead of shadowing the
    in-tree adapter. Gemini-connect (Hermes C8) is deliberately absent --
    it is dark under constraint C6; see
    :mod:`omega_prime.providers.gemini_connect`.
    """
    from omega_prime.providers.anthropic import AnthropicProvider
    from omega_prime.providers.bedrock import BedrockProvider
    from omega_prime.providers.codex_responses import CodexResponsesProvider
    from omega_prime.providers.gemini import GeminiProvider
    from omega_prime.providers.grok import GrokProvider
    from omega_prime.providers.ollama import OllamaProvider
    from omega_prime.providers.openai import OpenAIProvider
    from omega_prime.providers.vertex import VertexProvider

    builtins = [
        AnthropicProvider(),
        BedrockProvider(),
        CodexResponsesProvider(),
        GeminiProvider(),
        GrokProvider(),
        OllamaProvider(),
        OpenAIProvider(),
        VertexProvider(),
    ]
    # Arm the guard before any registration (no shadow window);
    # the in-tree load itself bypasses it explicitly.
    registry = ProviderRegistry(
        builtin_names=frozenset(lower_key(p.name) for p in builtins),
        on_builtin_collision=lambda key: logger.debug(
            "Registration under built-in provider name '%s' skipped", key
        ),
    )
    for provider in builtins:
        registry.register(provider, _allow_builtin=True)
    return registry


__all__ = [
    "ProviderRegistry",
    "build_default_registry",
    "exact_key",
    "is_available_safe",
    "lower_key",
    "provider_available",
    "setup_schema",
]
