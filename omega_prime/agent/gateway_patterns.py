"""Plugin + gateway delivery patterns (Wave 6: row H-9).

**Pattern only** in the port matrix: Omega Prime's bot edges already
exist (aiogram for Telegram, discord.py for Discord — framework
decision §5 keeps them), and Hermes' plugin families are a *delivery
discipline*, not a transport Omega Prime lacks. The discipline:

- **Delivery envelope** — a message for a gateway travels as an
  envelope naming its destination, kind and idempotency key; the
  gateway adapter translates envelopes, it does not invent messages.
- **Ack or retry, never both silently** — a delivery is acked, or it
  is retried under the envelope's key (a retry with the same key is
  the same delivery, so a duplicate send is a no-op at the
  receiver), or it is dead-lettered with the reason. There is no
  fourth state where a message quietly vanishes.
- **Plugin shape** — a bot-delivery plugin declares the envelope
  kinds it can carry; the gateway refuses a kind no loaded plugin
  declared, at routing time, not at send time.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass(frozen=True)
class DeliveryEnvelope:
    destination: str
    kind: str
    body: Any
    idempotency_key: str


@dataclass
class DeliveryLedger:
    """Which deliveries are settled, by idempotency key (H-9)."""

    _acked: set[str] = field(default_factory=set)
    _dead: dict[str, str] = field(default_factory=dict)

    def ack(self, envelope: DeliveryEnvelope) -> bool:
        """Record an ack. False means this key was already settled —
        the send was a duplicate and its ack changes nothing."""
        if envelope.idempotency_key in self._acked or (
            envelope.idempotency_key in self._dead
        ):
            return False
        self._acked.add(envelope.idempotency_key)
        return True

    def dead_letter(self, envelope: DeliveryEnvelope, reason: str) -> None:
        self._dead[envelope.idempotency_key] = reason

    def state(self, idempotency_key: str) -> str:
        if idempotency_key in self._acked:
            return "acked"
        if idempotency_key in self._dead:
            return "dead"
        return "in_flight"


def routable_kinds(plugins: list[frozenset[str]]) -> frozenset[str]:
    """The kinds the loaded plugins can carry, as one set — routing
    refuses anything outside it before a send is attempted."""
    kinds: set[str] = set()
    for plugin in plugins:
        kinds |= plugin
    return frozenset(kinds)


__all__ = ["DeliveryEnvelope", "DeliveryLedger", "routable_kinds"]
