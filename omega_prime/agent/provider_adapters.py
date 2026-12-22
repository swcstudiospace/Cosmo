"""Provider adapter patterns (Wave 5 rows H-4 + O-7 + E-1).

Three sources converge on one shape, and this module ports the
*patterns*, not any provider catalogue:

* **Evot E-1** — the provider trait shape: a stream provider consumes
  a ``StreamConfig`` (whose token budget is clamped to the model's
  window before the call, never after a refusal) and yields stream
  events toward one ``StreamOutcome``.
* **Hermes H-4** — the adapter families (Messages-style, Chat
  Completions, Responses, identity-token adapters) plus the
  credential pool: pool entries carry a **stable identity** that
  survives token refresh, so a failure is attributed to the entry
  that made the call even when OAuth replaced the token mid-flight.
* **oh-my-pi O-7** — dialect/auth patterns: how a provider family
  presents its credential (bearer, ``x-api-key``, ``api-key``),
  normalizes its base URL, and names its api mode. The catalogue of
  providers itself stays with the providers layer; only the dialect
  mechanics land here.

Overlap on the record: the older programme's provider work (the #150
providers debt and draft PR #175) covers live provider clients. This
module is the pattern layer those clients plug into; it makes no live
calls and holds no credentials — a credential here is an opaque
string the caller resolved elsewhere.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

# -- Evot E-1: stream config + outcome --------------------------------------


@dataclass(frozen=True)
class StreamConfig:
    """A stream request's shape. ``clamped`` applies the model's
    window before the call: a requested budget above the window (or
    below one token) is a config error the provider would refuse —
    clamp it here instead."""

    model: str
    max_tokens: int
    temperature: float | None = None
    system: str | None = None

    def clamped(self, context_window: int) -> StreamConfig:
        budget = max(1, min(self.max_tokens, max(1, context_window)))
        return StreamConfig(
            model=self.model,
            max_tokens=budget,
            temperature=self.temperature,
            system=self.system,
        )


@dataclass
class StreamOutcome:
    """The settled end of a stream: every event seen, the assembled
    message when one completed, and the error text when it did not.
    Exactly one of ``message`` / ``error`` is set."""

    events: list[dict[str, Any]] = field(default_factory=list)
    message: dict[str, Any] | None = None
    error: str | None = None

    @property
    def ok(self) -> bool:
        return self.error is None


# -- O-7: dialect / auth patterns ----------------------------------------------

AUTH_BEARER = "bearer"
AUTH_X_API_KEY = "x-api-key"
AUTH_API_KEY = "api-key"
AUTH_NONE = "none"


def normalize_base_url(base_url: str | None) -> str:
    """One canonical form: no trailing slash, no surrounding space.
    An empty value stays empty (the adapter's default applies)."""
    return (base_url or "").strip().rstrip("/")


def auth_headers(auth_style: str, credential: str | None) -> dict[str, str]:
    """The credential presentation for a dialect family. No credential
    (or the ``none`` style, e.g. a local endpoint) yields no headers —
    never an empty-valued auth header."""
    if not credential or auth_style == AUTH_NONE:
        return {}
    if auth_style == AUTH_BEARER:
        return {"Authorization": f"Bearer {credential}"}
    if auth_style == AUTH_X_API_KEY:
        return {"x-api-key": credential}
    if auth_style == AUTH_API_KEY:
        return {"api-key": credential}
    raise ValueError(f"unknown auth style: {auth_style}")


@dataclass(frozen=True)
class AdapterDescriptor:
    """One provider family's dialect pattern (not a live client)."""

    name: str
    api_mode: str  # "messages" | "chat_completions" | "responses"
    auth_style: str
    default_base_url: str = ""

    def headers(self, credential: str | None) -> dict[str, str]:
        return auth_headers(self.auth_style, credential)

    def base_url(self, explicit: str | None = None) -> str:
        return normalize_base_url(explicit) or normalize_base_url(self.default_base_url)


#: The dialect families the estate's adapters follow. Patterns only —
#: endpoints and model catalogues live with the providers layer.
ADAPTER_FAMILIES: tuple[AdapterDescriptor, ...] = (
    AdapterDescriptor("anthropic", "messages", AUTH_X_API_KEY, "https://api.anthropic.com"),
    AdapterDescriptor("openai", "chat_completions", AUTH_BEARER, "https://api.openai.com/v1"),
    AdapterDescriptor("openai-responses", "responses", AUTH_BEARER, "https://api.openai.com/v1"),
    AdapterDescriptor("azure-openai", "chat_completions", AUTH_API_KEY, ""),
    AdapterDescriptor("local", "chat_completions", AUTH_NONE, "http://127.0.0.1"),
)


def adapter_family(name: str) -> AdapterDescriptor | None:
    for family in ADAPTER_FAMILIES:
        if family.name == name:
            return family
    return None


# -- H-4: credential pool ---------------------------------------------------------


@dataclass
class CredentialPoolEntry:
    """One pooled credential. ``entry_id`` is stable identity: OAuth
    refresh may replace ``credential`` at any time, and failure
    attribution follows the id, never the token value."""

    entry_id: str
    credential: str | None
    models: frozenset[str] = frozenset()  # empty = every model
    exhausted: bool = False

    def available_for(self, model: str | None) -> bool:
        if self.exhausted or not self.credential:
            return False
        return not self.models or model is None or model in self.models


class CredentialPool:
    """Ordered credential entries with rotation and exhaustion.

    Rotation is round-robin over the entries available for the model;
    an exhausted entry is skipped until it is explicitly restored
    (a cooldown expiring is the caller's event, not the pool's).
    """

    def __init__(self, provider: str, entries: list[CredentialPoolEntry] | None = None) -> None:
        self.provider = provider
        self._entries: list[CredentialPoolEntry] = list(entries or [])
        self._cursor = 0

    def add(self, entry: CredentialPoolEntry) -> None:
        self._entries.append(entry)

    def entries(self) -> list[CredentialPoolEntry]:
        return list(self._entries)

    def has_credentials(self) -> bool:
        return any(entry.credential for entry in self._entries)

    def has_available(self, model: str | None = None) -> bool:
        return any(entry.available_for(model) for entry in self._entries)

    def next_available(self, model: str | None = None) -> CredentialPoolEntry | None:
        count = len(self._entries)
        for offset in range(count):
            entry = self._entries[(self._cursor + offset) % count]
            if entry.available_for(model):
                self._cursor = (self._cursor + offset + 1) % count
                return entry
        return None

    def mark_exhausted(self, entry_id: str) -> bool:
        for entry in self._entries:
            if entry.entry_id == entry_id:
                entry.exhausted = True
                return True
        return False

    def restore(self, entry_id: str) -> bool:
        for entry in self._entries:
            if entry.entry_id == entry_id:
                entry.exhausted = False
                return True
        return False

    def refresh_credential(self, entry_id: str, credential: str | None) -> bool:
        """Replace an entry's token in place (OAuth refresh). The
        entry's identity — and any failure attribution — is unchanged."""
        for entry in self._entries:
            if entry.entry_id == entry_id:
                entry.credential = credential
                return True
        return False
