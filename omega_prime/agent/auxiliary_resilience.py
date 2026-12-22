"""Auxiliary-client resilience (Wave 5 row H-3, hermes-agent port).

The highest-value Hermes family: the mechanics that keep auxiliary
calls (compression, titles, summaries, health probes) alive when a
provider blips —

* the **fallback chain walk**: ordered backup entries tried when the
  primary cannot resolve credentials, with every refusal recorded as
  ``(provider, reason)`` so a key-less entry never fails silently;
* **health quarantine**: a fallback candidate that fails for a
  transient reason (per-minute 429, dropped connection, garbled body)
  is hidden for 60 s; payment/quota depletion and dead credentials
  keep the long default hold (``None`` here — the caller's policy);
* the **rate-limit ladder**: one same-credential retry after a short
  jittered wait; a provider-declared cooldown longer than 5 s is not
  waited out inside an auxiliary call — rotate or fall back instead;
* **structured-output capability memory**: a provider/model pair that
  rejected a structured-output feature is remembered, so the next
  call does not pay for the same refusal;
* a **stream watchdog**: chunk-arrival bookkeeping that names a
  stalled stream instead of hanging on it.

Determinism note (recorded divergence): Hermes draws its backoff
jitter from a random source. This port takes the jitter sample as an
explicit input — the same stance as the Rust retry core (E-2) — so
both engines and every test agree on the schedule byte-for-byte.

No live provider calls happen here: resolvers and clocks are injected.
"""

from __future__ import annotations

import time
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

# -- fallback entries -------------------------------------------------------


def normalize_fallback_entries(fallback_model: Any) -> list[dict[str, Any]]:
    """Normalize a legacy single-dict ``fallback_model`` or a list of
    ``fallback_providers`` into the ordered entry list. Entries without
    both a provider and a model are not entries."""
    if isinstance(fallback_model, dict):
        fallback_model = [fallback_model]
    if not isinstance(fallback_model, list):
        return []
    return [
        entry
        for entry in fallback_model
        if isinstance(entry, dict) and entry.get("provider") and entry.get("model")
    ]


@dataclass(frozen=True)
class FallbackPick:
    """The chain walk's result (Hermes ``InitFallbackPick``).

    ``client`` is the resolved client of the picked rung; ``bound``
    marks a rung that bound a facade instead of handing back a client;
    with neither set, no rung resolved and ``refused`` names why, one
    ``(provider, reason)`` pair per refused entry.
    """

    client: Any = None
    bound: bool = False
    refused: tuple[tuple[str, str], ...] = ()
    index: int = -1


def walk_fallback_chain(
    fallback_model: Any,
    resolve: Callable[[dict[str, Any]], Any],
    *,
    bound_providers: frozenset[str] = frozenset(),
) -> FallbackPick:
    """Walk the entries in order; the first whose ``resolve`` returns a
    client wins. A resolver exception refuses the entry with the
    exception's message — or its type name when the message is empty
    (a bare ``KeyError()`` stringifies empty and would hide the rung).
    A ``None`` resolution refuses with "no usable credentials".
    Providers named in ``bound_providers`` bind a facade: the pick is
    ``bound`` with no client."""
    refused: list[tuple[str, str]] = []
    for index, entry in enumerate(normalize_fallback_entries(fallback_model)):
        provider = str(entry["provider"])
        try:
            client = resolve(entry)
        except Exception as exc:  # a refused rung, never a crashed walk
            refused.append((provider, str(exc) or type(exc).__name__))
            continue
        if client is None:
            refused.append((provider, "no usable credentials"))
            continue
        if provider.strip().lower() in bound_providers:
            return FallbackPick(bound=True, index=index)
        return FallbackPick(client=client, index=index)
    return FallbackPick(refused=tuple(refused))


# -- health quarantine ---------------------------------------------------------

TRANSIENT_QUARANTINE_SECONDS = 60.0

_QUARANTINE_TTL: dict[str, float | None] = {
    "rate limit": TRANSIENT_QUARANTINE_SECONDS,
    "connection error": TRANSIENT_QUARANTINE_SECONDS,
    "invalid provider response": TRANSIENT_QUARANTINE_SECONDS,
    "provider overloaded": TRANSIENT_QUARANTINE_SECONDS,
    "server error": TRANSIENT_QUARANTINE_SECONDS,
}


def fallback_candidate_quarantine_ttl(reason: str | None) -> float | None:
    """Seconds to hide a fallback candidate for ``reason``; ``None``
    means the long default TTL (payment/quota depletion, a dead
    credential — those last hours, not seconds)."""
    return _QUARANTINE_TTL.get(reason or "")


class CandidateQuarantine:
    """Per-candidate health holds, keyed by an opaque candidate key.

    A hold placed with a ``None`` TTL (long default) never expires on
    this clock; it is cleared explicitly when the candidate is seen
    healthy again.
    """

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock
        self._holds: dict[str, tuple[float, float | None, str]] = {}

    def mark_unhealthy(self, key: str, reason: str | None) -> float | None:
        ttl = fallback_candidate_quarantine_ttl(reason)
        self._holds[key] = (self._clock(), ttl, reason or "")
        return ttl

    def is_quarantined(self, key: str) -> bool:
        hold = self._holds.get(key)
        if hold is None:
            return False
        placed_at, ttl, _reason = hold
        if ttl is None:
            return True
        if self._clock() - placed_at >= ttl:
            del self._holds[key]
            return False
        return True

    def clear(self, key: str) -> bool:
        return self._holds.pop(key, None) is not None

    def reason(self, key: str) -> str | None:
        hold = self._holds.get(key)
        return hold[2] if hold is not None else None


# -- rate-limit ladder -----------------------------------------------------------

RATE_LIMIT_RETRIES = 1
RATE_LIMIT_BACKOFF_BASE = 1.0
RATE_LIMIT_BACKOFF_CAP = 4.0
RATE_LIMIT_RETRY_AFTER_CAP = 5.0


def rate_limit_wait(
    declared_cooldown: float | None, attempt: int, sample: float = 0.5
) -> float | None:
    """Seconds to wait before same-credential retry ``attempt``
    (1-based), or ``None`` when the provider declared a cooldown
    longer than ``RATE_LIMIT_RETRY_AFTER_CAP`` — that wait belongs to
    rotation/fallback, not to this call. Without a declared cooldown
    the schedule is exponential (base 1 s, cap 4 s) with the jitter
    factor ``0.75 + 0.5 * sample`` over the explicit sample."""
    if declared_cooldown is not None:
        return declared_cooldown if declared_cooldown <= RATE_LIMIT_RETRY_AFTER_CAP else None
    base = min(RATE_LIMIT_BACKOFF_CAP, RATE_LIMIT_BACKOFF_BASE * 2.0 ** max(0, attempt - 1))
    return base * (0.75 + 0.5 * min(1.0, max(0.0, sample)))


@dataclass
class RateLimitLadder:
    """The ladder state for one auxiliary call: at most
    ``RATE_LIMIT_RETRIES`` same-credential retries, then the caller
    rotates credentials or walks the fallback chain."""

    retries_used: int = 0

    def next_wait(
        self, declared_cooldown: float | None, sample: float = 0.5
    ) -> float | None:
        if self.retries_used >= RATE_LIMIT_RETRIES:
            return None
        wait = rate_limit_wait(declared_cooldown, self.retries_used + 1, sample)
        if wait is None:
            return None
        self.retries_used += 1
        return wait

    def reset(self) -> None:
        self.retries_used = 0


# -- structured-output capability memory ------------------------------------------


class CapabilityMemory:
    """Remembers provider/model pairs that rejected a capability
    (structured outputs, a tool dialect, a beta header), keyed
    ``(provider, model, capability)``. A rejection is sticky for the
    process: re-asking costs a full refused call every time."""

    def __init__(self) -> None:
        self._rejected: set[tuple[str, str, str]] = set()

    @staticmethod
    def _key(provider: str, model: str, capability: str) -> tuple[str, str, str]:
        return (provider.strip().lower(), model.strip().lower(), capability)

    def remember_rejection(self, provider: str, model: str, capability: str) -> None:
        self._rejected.add(self._key(provider, model, capability))

    def is_rejected(self, provider: str, model: str, capability: str) -> bool:
        return self._key(provider, model, capability) in self._rejected

    def forget(self, provider: str, model: str, capability: str) -> bool:
        key = self._key(provider, model, capability)
        if key in self._rejected:
            self._rejected.discard(key)
            return True
        return False

    def __len__(self) -> int:
        return len(self._rejected)


# -- stream watchdog -----------------------------------------------------------------


@dataclass
class StreamWatchdog:
    """Chunk-arrival bookkeeping for a streamed auxiliary call.

    ``stalled`` names a stream that produced nothing for longer than
    ``timeout_seconds`` — the recovery ladder then aborts and retries
    (or falls back) instead of waiting on a dead socket forever.
    """

    timeout_seconds: float = 30.0
    clock: Callable[[], float] = field(default=time.monotonic)
    _started_at: float | None = None
    _last_chunk_at: float | None = None
    chunks: int = 0
    recoveries: int = 0

    def start(self) -> None:
        self._started_at = self.clock()
        self._last_chunk_at = self._started_at
        self.chunks = 0

    def note_chunk(self) -> None:
        self._last_chunk_at = self.clock()
        self.chunks += 1

    def note_recovery(self) -> None:
        self.recoveries += 1
        self._last_chunk_at = self.clock()

    def stalled(self) -> bool:
        if self._last_chunk_at is None:
            return False
        return self.clock() - self._last_chunk_at > self.timeout_seconds

    def idle_seconds(self) -> float | None:
        if self._last_chunk_at is None:
            return None
        return self.clock() - self._last_chunk_at
