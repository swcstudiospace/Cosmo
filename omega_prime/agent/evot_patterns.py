"""Evot remainder patterns (Wave 6: rows E-5, E-6, E-8, E-9, E-10).

The unported Evot remainder from the port matrix, at **Pattern**
fidelity (targets and order unchanged by the 2026-12-23 direct-port
ruling — these rows' substance is design discipline, and Omega
Prime's own surfaces own the live behaviour):

- **E-5 Suggestion** — a suggestion is a ranked proposal with its
  evidence attached; an unevidenced suggestion is not ranked lower,
  it is not a suggestion. Acceptance is a recorded decision, never a
  silent default.
- **E-6 Privacy** — fields are classified before they are handled
  (public / internal / secret); the handling rule follows the class,
  and an unclassified field is treated as secret until classified —
  fail closed, the estate's posture everywhere.
- **E-8 Media** — an attachment is a descriptor (kind, size, hash)
  before it is bytes; oversized or unlisted kinds are refused at the
  descriptor, so the bytes are never fetched to be rejected.
- **E-9 Session service/search** — sessions are searched over an
  index of their *descriptors* (id, title, tags, last-active), not
  by scanning transcripts; the index is rebuildable from the
  sessions, never the other way round.
- **E-10 Subagents + fork** — a fork inherits a *budget*, not a
  blank cheque: iteration and tool budgets subdivide from the
  parent's, and the child's spend is charged back to the parent's
  ledger line.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Suggestion:
    text: str
    evidence: tuple[str, ...] = ()

    @property
    def is_suggestion(self) -> bool:
        """E-5: no evidence, not a suggestion."""
        return bool(self.evidence)


def rank_suggestions(suggestions: list[Suggestion]) -> list[Suggestion]:
    """Evidenced suggestions only, longest evidence first."""
    evidenced = [s for s in suggestions if s.is_suggestion]
    return sorted(evidenced, key=lambda s: -len(s.evidence))


# -- E-6: privacy classification ----------------------------------------------

FIELD_CLASSES = ("public", "internal", "secret")


def handling_for(field_class: str | None) -> str:
    """The handling rule for a field class. Unclassified (None or an
    unknown class) fails closed to the secret rule."""
    if field_class == "public":
        return "may_leave_the_process"
    if field_class == "internal":
        return "process_only"
    return "never_echo_never_log"


# -- E-8: media descriptors ----------------------------------------------------


@dataclass(frozen=True)
class MediaDescriptor:
    kind: str  # "image" | "audio" | "video" | "document"
    size_bytes: int
    content_hash: str


def media_refusal(
    descriptor: MediaDescriptor,
    *,
    allowed_kinds: frozenset[str] = frozenset({"image", "audio", "video", "document"}),
    max_bytes: int = 25_000_000,
) -> str | None:
    """Why this attachment is refused, or None if it may be fetched."""
    if descriptor.kind not in allowed_kinds:
        return f"media kind {descriptor.kind!r} is not allowed"
    if descriptor.size_bytes > max_bytes:
        return f"media size {descriptor.size_bytes} exceeds {max_bytes}"
    if not descriptor.content_hash:
        return "media descriptor carries no content hash"
    return None


# -- E-9: session search index ---------------------------------------------------


@dataclass(frozen=True)
class SessionDescriptor:
    session_id: str
    title: str
    tags: frozenset[str] = frozenset()
    last_active_at: float = 0.0


class SessionIndex:
    """Search over descriptors, never transcripts (E-9)."""

    def __init__(self, descriptors: list[SessionDescriptor]) -> None:
        self._descriptors = list(descriptors)

    def search(self, *, tag: str | None = None, text: str = "") -> list[SessionDescriptor]:
        needle = text.lower()
        hits = [
            d
            for d in self._descriptors
            if (tag is None or tag in d.tags)
            and (not needle or needle in d.title.lower())
        ]
        return sorted(hits, key=lambda d: -d.last_active_at)


# -- E-10: subagent budgets -------------------------------------------------------


@dataclass(frozen=True)
class ForkBudget:
    """A fork's subdivided budget (E-10)."""

    iterations: int
    tool_calls: int

    def subdivide(self, children: int) -> ForkBudget:
        """Split this budget across `children` forks; the remainder
        stays with the parent (integer division never over-issues)."""
        if children < 1:
            raise ValueError("children must be >= 1")
        return ForkBudget(
            iterations=self.iterations // children,
            tool_calls=self.tool_calls // children,
        )


__all__ = [
    "FIELD_CLASSES",
    "ForkBudget",
    "MediaDescriptor",
    "SessionDescriptor",
    "SessionIndex",
    "Suggestion",
    "handling_for",
    "media_refusal",
    "rank_suggestions",
]
