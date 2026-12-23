"""Memory manager + provider contracts (Wave 5 row H-6, hermes-agent port).

Hermes splits memory three ways, and the split is the port:

* a **provider contract** — what a memory backend must answer
  (identity, availability, prompt block, prefetch, turn sync,
  lifecycle hooks) before the manager will route to it;
* a **manager** — fan-out over the registered providers with two
  disciplines: only the *owner* provider receives write-side hooks
  (a second provider never silently becomes a second writer), and a
  provider that fails a hook is dropped from the rotation instead of
  failing the turn;
* **caller scopes** — hooks fire for the scopes the caller declares;
  a background/delegation caller does not trigger the interactive
  session's memory writes.

Where the records live is **not** ported: per the architecture (P3,
and E-L5 before it), the store of record stays Substrate/Python.
This module is the contract and routing layer a Substrate-backed
provider plugs into — ``SessionMemory`` below is the in-process
session buffer shape, not a store.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Protocol, runtime_checkable


@dataclass(frozen=True)
class MemoryMessage:
    role: str
    content: str


@runtime_checkable
class MemoryStore(Protocol):
    """The read shape a session buffer offers its providers."""

    def recent(self, limit: int = 20) -> tuple[MemoryMessage, ...]: ...


@dataclass
class SessionMemory:
    """The in-session message buffer (bounded; the durable store of
    record is Substrate's, reached through a provider)."""

    messages: list[MemoryMessage] = field(default_factory=list)
    capacity: int = 512

    def append(self, message: MemoryMessage) -> None:
        self.messages.append(message)
        if len(self.messages) > self.capacity:
            del self.messages[: len(self.messages) - self.capacity]

    def recent(self, limit: int = 20) -> tuple[MemoryMessage, ...]:
        return tuple(self.messages[-limit:])


class MemoryProvider:
    """The provider contract. Subclasses override what they offer;
    every hook defaults to a no-op / empty answer so a partial
    provider is still a valid provider."""

    @property
    def name(self) -> str:
        return type(self).__name__

    def is_available(self) -> bool:
        return True

    def unavailable_reason(self) -> str:
        return ""

    def initialize(self, session_id: str, **kwargs: Any) -> None:
        return None

    def bind_store(self, store: SessionMemory) -> None:
        return None

    def system_prompt_block(self) -> str:
        return ""

    def prefetch(self, query: str, *, session_id: str = "") -> str:
        return ""

    def queue_prefetch(self, query: str, *, session_id: str = "") -> None:
        return None

    def sync_turn(
        self, user_content: str, assistant_content: str, *, session_id: str = ""
    ) -> None:
        return None

    def get_tool_schemas(self) -> list[dict[str, Any]]:
        return []

    def handle_tool_call(self, tool_name: str, args: dict[str, Any], **kwargs: Any) -> str:
        return ""

    def on_turn_start(self, turn_number: int, message: str, **kwargs: Any) -> None:
        return None

    def on_pre_compress(self, messages: list[dict[str, Any]]) -> str:
        return ""

    def on_memory_write(
        self,
        action: str,
        target: str,
        content: str,
        metadata: dict[str, Any] | None = None,
    ) -> None:
        return None

    def on_session_end(self, messages: list[dict[str, Any]]) -> None:
        return None

    def shutdown(self) -> None:
        return None


@dataclass
class CommittedScopeVersions:
    """Scope versions a caller has committed but not yet examined —
    the manager's defence against syncing the same scope twice or
    skipping one entirely (Hermes ``CommittedScopeVersions``)."""

    _pending: dict[str, str] = field(default_factory=dict)

    def note(self, scope: str, version: str) -> None:
        self._pending[scope] = version

    def pending(self) -> dict[str, str]:
        return dict(self._pending)

    def mark_examined(self, examined: dict[str, str]) -> None:
        for scope, version in examined.items():
            if self._pending.get(scope) == version:
                del self._pending[scope]


#: Hooks only the owner provider may receive: two writers to one
#: memory is a fork, not a redundancy.
_OWNER_HOOKS = frozenset({"sync_turn", "on_memory_write", "on_session_end"})


class MemoryManager:
    """Fan-out over registered providers.

    The first provider added is the **owner**. Read-side hooks
    (prefetch, prompt blocks) consult every available provider;
    write-side hooks go to the owner alone. A provider raising inside
    a hook is dropped and named in ``dropped`` — the turn continues.
    """

    def __init__(self) -> None:
        self._providers: list[MemoryProvider] = []
        self.dropped: list[str] = []

    def add_provider(self, provider: MemoryProvider) -> None:
        self._providers.append(provider)

    def providers(self) -> list[MemoryProvider]:
        return list(self._providers)

    def get_provider(self, name: str) -> MemoryProvider | None:
        for provider in self._providers:
            if provider.name == name:
                return provider
        return None

    @property
    def owner(self) -> MemoryProvider | None:
        return self._providers[0] if self._providers else None

    def _each(self, label: str, call: Any, *, owner_only: bool = False) -> list[Any]:
        targets = self._providers[:1] if owner_only else list(self._providers)
        results: list[Any] = []
        for provider in targets:
            if not provider.is_available():
                continue
            try:
                results.append(call(provider))
            except Exception:
                self._drop_provider(provider)
        return results

    def _drop_provider(self, provider: MemoryProvider) -> None:
        if provider in self._providers:
            self._providers.remove(provider)
        self.dropped.append(provider.name)

    def build_system_prompt(self) -> str:
        blocks = self._each("system_prompt_block", lambda p: p.system_prompt_block())
        return "\n\n".join(block for block in blocks if block)

    def prefetch_all(self, query: str, *, session_id: str = "") -> str:
        parts = self._each("prefetch", lambda p: p.prefetch(query, session_id=session_id))
        return "\n\n".join(part for part in parts if part)

    def sync_all(
        self, user_content: str, assistant_content: str, *, session_id: str = ""
    ) -> None:
        self._each(
            "sync_turn",
            lambda p: p.sync_turn(user_content, assistant_content, session_id=session_id),
            owner_only=True,
        )

    def notify_memory_write(
        self, action: str, target: str, content: str, metadata: dict[str, Any] | None = None
    ) -> None:
        self._each(
            "on_memory_write",
            lambda p: p.on_memory_write(action, target, content, metadata),
            owner_only=True,
        )

    def tool_schemas(self) -> list[dict[str, Any]]:
        schemas: list[dict[str, Any]] = []
        for provider_schemas in self._each("get_tool_schemas", lambda p: p.get_tool_schemas()):
            schemas.extend(provider_schemas)
        return schemas

    def shutdown_all(self) -> None:
        self._each("shutdown", lambda p: p.shutdown())
