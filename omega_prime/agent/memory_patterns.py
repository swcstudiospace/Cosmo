"""Memory + persistence patterns (Wave 6: rows O-8 and H-8).

Both rows are **Pattern** in the port matrix: the designs transfer,
the stores do not — Substrate is Omega Prime's store of record
(architecture P3), and the landed memory-skill contracts already own
the live surface. What this module carries is the *shape* of the two
sources' designs, as small deterministic helpers a future store
implementation follows:

- **O-8 (oh-my-pi `mnemopi` + `snapcompact`)** — tiered memory with
  promotion, and content-addressed snapshotting. Memory lives in
  tiers (working → episodic → semantic); an item promotes when it
  has been recalled enough and has survived long enough — never on
  first sight. A snapshot is a manifest of content hashes: restore
  verifies the manifest before it trusts a single byte.
- **H-8 (hermes-agent `persistence/`)** — the conversation store's
  discipline: an append-only record shape, a single-writer authority
  (one process writes a conversation; everyone else reads), and
  gateway records kept separate from conversation records (different
  retention, different readers).
"""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from enum import StrEnum
from typing import Any


class MemoryTier(StrEnum):
    WORKING = "working"
    EPISODIC = "episodic"
    SEMANTIC = "semantic"


_TIER_ORDER = (MemoryTier.WORKING, MemoryTier.EPISODIC, MemoryTier.SEMANTIC)


@dataclass(frozen=True)
class PromotionRule:
    """When an item may move one tier up (O-8): recall count and age
    both gate — either alone promotes noise."""

    min_recalls: int = 3
    min_age_s: float = 3600.0


def promotion_decision(
    tier: MemoryTier,
    *,
    recalls: int,
    age_s: float,
    rule: PromotionRule | None = None,
) -> MemoryTier:
    """The tier an item belongs in after this recall. Promotion is
    one step at a time; the top tier is terminal."""
    if rule is None:
        rule = PromotionRule()
    index = _TIER_ORDER.index(tier)
    if index == len(_TIER_ORDER) - 1:
        return tier
    if recalls >= rule.min_recalls and age_s >= rule.min_age_s:
        return _TIER_ORDER[index + 1]
    return tier


def content_hash(payload: Any) -> str:
    """The snapshot identity of one payload (O-8 snapcompact):
    sha256 over the canonical JSON encoding."""
    canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"), default=str)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


@dataclass(frozen=True)
class SnapshotManifest:
    """A snapshot as its manifest (O-8): named entries, each pinned
    to the content hash it must restore to."""

    entries: dict[str, str]

    @classmethod
    def build(cls, named_payloads: dict[str, Any]) -> SnapshotManifest:
        return cls(
            entries={name: content_hash(payload) for name, payload in named_payloads.items()}
        )

    def verify(self, named_payloads: dict[str, Any]) -> list[str]:
        """Names whose payloads do not match the manifest (missing
        counts as mismatched). Empty means the snapshot is whole."""
        return [
            name
            for name, expected in self.entries.items()
            if named_payloads.get(name) is None
            or content_hash(named_payloads[name]) != expected
        ]


# -- H-8: persistence discipline ---------------------------------------------


def conversation_record(
    conversation_id: str, seq: int, role: str, content: Any, **extra: Any
) -> dict:
    """One append-only conversation record (H-8). Records are never
    edited in place; a correction is a later record."""
    return {
        "conversation_id": conversation_id,
        "seq": seq,
        "role": role,
        "content": content,
        **extra,
    }


@dataclass
class WriterAuthority:
    """Single-writer authority over one conversation store (H-8):
    the holder writes; a second claim while held is refused, never
    queued — two writers interleaving appends corrupts seq order."""

    holder: str | None = None

    def claim(self, writer: str) -> bool:
        if self.holder is None or self.holder == writer:
            self.holder = writer
            return True
        return False

    def release(self, writer: str) -> bool:
        if self.holder == writer:
            self.holder = None
            return True
        return False


__all__ = [
    "MemoryTier",
    "PromotionRule",
    "SnapshotManifest",
    "WriterAuthority",
    "content_hash",
    "conversation_record",
    "promotion_decision",
]
