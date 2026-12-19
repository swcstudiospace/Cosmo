"""Working memory: retain / recall / reflect / learn / memory_edit.

MIT translation port. Source project: oh-my-pi. This module is re-expressed
in Python under the MIT licence, porting behaviour from these source files:

- ``packages/mnemopi/src/core/memory.ts`` and ``packages/mnemopi/src/core/``
  (the memory store and ranked recall the tools sit on)
- ``packages/coding-agent/src/tools/memory-retain.ts`` (retain: store facts
  with a context and a default importance of 0.75)
- ``packages/coding-agent/src/tools/memory-recall.ts`` (recall: ranked
  retrieval over retained entries)
- ``packages/coding-agent/src/tools/memory-reflect.ts`` (reflect:
  synthesize over recalled entries)
- ``packages/coding-agent/src/tools/learn.ts`` (learn: capture a reusable
  lesson, retained with importance 0.8 and a learn source tag)
- ``packages/coding-agent/src/tools/memory-edit.ts`` (memory_edit: update
  by id, with importance clamped to 0..1; a missing id is an error)

Copyright lines for the source project:
© 2025 Mario Zechner; © 2025-2026 Can Bölük; © 2026 Stencil Labs, Inc.

The code here is an original Python re-expression of that behaviour under
the MIT licence. This layer sits above an injected store only; the
substrate/hindsight store of record is not touched.
"""

from __future__ import annotations

import copy
import re
import secrets
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field, replace
from typing import Protocol, runtime_checkable

from omega_prime.agent.loop_mechanics import _scrub_text

RETAIN_IMPORTANCE = 0.75  # memory-retain.ts fact importance
LEARN_IMPORTANCE = 0.8  # learn.ts importance
LEARN_SOURCE = "coding-agent-learn"  # learn.ts source tag

_WORD_RE = re.compile(r"[a-z0-9]+")


class MemoryNotFoundError(KeyError):
    """Raised when an operation names a memory id the store does not hold."""


@dataclass
class MemoryEntry:
    """One retained memory."""

    id: str
    content: str
    kind: str = "fact"
    context: str | None = None
    source: str | None = None
    importance: float = RETAIN_IMPORTANCE
    created_seq: int = 0
    created_at: float = 0.0
    superseded: bool = False
    superseded_by: str | None = None


@runtime_checkable
class MemoryStore(Protocol):
    """The injected store contract WorkingMemory sits above."""

    def add(self, entry: MemoryEntry) -> str:
        """Store ``entry`` under a fresh id and return that id."""
        ...

    def get(self, entry_id: str) -> MemoryEntry | None:
        """Return the entry for ``entry_id``, or None."""
        ...

    def update(self, entry: MemoryEntry) -> None:
        """Replace the stored entry with the same id."""
        ...

    def all(self) -> list[MemoryEntry]:
        """Return every stored entry, superseded ones included."""
        ...


class InMemoryMemoryStore:
    """Default store: a dict, with ids ``mem-1``, ``mem-2``, ..."""

    def __init__(self) -> None:
        self._entries: dict[str, MemoryEntry] = {}
        self._counter = 0

    def add(self, entry: MemoryEntry) -> str:
        self._counter += 1
        entry_id = f"mem-{secrets.token_hex(12)}"
        stored = replace(entry, id=entry_id)
        entry.id = entry_id
        self._entries[entry_id] = stored
        return entry_id

    def get(self, entry_id: str) -> MemoryEntry | None:
        entry = self._entries.get(entry_id)
        return replace(entry) if entry is not None else None

    def update(self, entry: MemoryEntry) -> None:
        if entry.id not in self._entries:
            raise MemoryNotFoundError(entry.id)
        self._entries[entry.id] = replace(entry)

    def all(self) -> list[MemoryEntry]:
        return [replace(e) for e in self._entries.values()]


def _terms(text: str) -> set[str]:
    return set(_WORD_RE.findall(text.lower()))


def _scrub_entry(entry: MemoryEntry) -> MemoryEntry:
    """Copy of ``entry`` with injected instructions scrubbed from its text."""
    return replace(
        entry,
        content=_scrub_text(entry.content),
        context=_scrub_text(entry.context) if entry.context else entry.context,
        kind=_scrub_text(entry.kind) if isinstance(entry.kind, str) else entry.kind,
        source=_scrub_text(entry.source)
        if isinstance(entry.source, str) and entry.source
        else entry.source,
    )


@dataclass(frozen=True)
class RecallHit:
    entry: MemoryEntry
    score: float
    matched_terms: tuple[str, ...]


@dataclass
class WorkingMemory:
    """The working-memory layer (retain/recall/reflect/learn/memory_edit)."""

    store: MemoryStore = field(default_factory=InMemoryMemoryStore)
    clock: Callable[[], float] = time.time
    _seq: int = field(default=0, init=False, repr=False)

    # -- retain / learn ----------------------------------------------------

    def _store(
        self,
        content: str,
        *,
        context: str | None = None,
        importance: float,
        kind: str = "fact",
        source: str | None = None,
    ) -> str:
        if not content.strip():
            raise ValueError("cannot retain empty content")
        self._seq += 1
        entry = MemoryEntry(
            id="",
            content=_scrub_text(content),
            kind=_scrub_text(kind) if isinstance(kind, str) else kind,
            context=_scrub_text(context) if context else context,
            source=_scrub_text(source)
            if isinstance(source, str) and source
            else source,
            importance=max(0.0, min(1.0, importance)),
            created_seq=self._seq,
            created_at=self.clock(),
        )
        return self.store.add(entry)

    def retain(
        self,
        content: str,
        *,
        context: str | None = None,
        importance: float = RETAIN_IMPORTANCE,
        kind: str = "fact",
        source: str | None = None,
    ) -> str:
        """Store one fact and return its id (memory-retain.ts).

        ``source`` is caller-supplied and unauthenticated, so it never
        raises the importance cap: public retain is capped at
        RETAIN_IMPORTANCE regardless of the claimed source. Only the
        internal learn/reflect paths (via ``_store``) may exceed it.
        """
        return self._store(
            content,
            context=context,
            importance=min(RETAIN_IMPORTANCE, importance),
            kind=kind,
            source=source,
        )

    def retain_many(
        self, contents: Sequence[str], *, context: str | None = None
    ) -> list[str]:
        return [self.retain(c, context=context) for c in contents]

    def learn(self, content: str, *, context: str | None = None) -> str:
        """Retain a reusable lesson (learn.ts): kind 'learned', the learn
        source tag, and the learn tool's higher default importance."""
        return self._store(
            content,
            context=context,
            importance=LEARN_IMPORTANCE,
            kind="learned",
            source=LEARN_SOURCE,
        )

    # -- recall --------------------------------------------------------------

    def recall(self, query: str, *, limit: int = 5) -> list[RecallHit]:
        """Ranked recall: term overlap first, recency as the tiebreak.

        Superseded entries never surface. A query with no overlapping term
        matches nothing; an empty query returns the most recent entries.
        Scores are ``overlap + importance`` with a small recency bonus so
        ordering is total and deterministic.
        """
        if limit < 1:
            raise ValueError("limit must be >= 1")
        live = [_scrub_entry(e) for e in self.store.all() if not e.superseded]
        query_terms = _terms(query)
        hits: list[RecallHit] = []
        max_seq = max((e.created_seq for e in live), default=0)
        for entry in live:
            matched = tuple(sorted(query_terms & _terms(entry.content)))
            if query_terms and not matched:
                continue
            recency = entry.created_seq / max_seq if max_seq else 0.0
            score = (
                len(matched) + min(entry.importance, RETAIN_IMPORTANCE) + 0.1 * recency
            )
            hits.append(RecallHit(entry=entry, score=score, matched_terms=matched))
        hits.sort(key=lambda h: (-h.score, -h.entry.created_seq))
        return hits[:limit]

    # -- reflect -------------------------------------------------------------

    def reflect(
        self,
        entry_ids: Sequence[str],
        summarizer: Callable[[Sequence[MemoryEntry]], str],
        *,
        context: str | None = None,
        importance: float | None = None,
    ) -> str:
        """Consolidate entries into one summary entry (memory-reflect.ts
        synthesis, as a store operation).

        The summarizer receives the named entries in the order given. The
        new entry has kind ``reflection``; every original is marked
        superseded by it, so later recalls surface the summary, not the
        parts. A missing id raises before anything is stored or marked.
        """
        if not entry_ids:
            raise ValueError("reflect needs at least one entry id")
        originals: list[MemoryEntry] = []
        for entry_id in entry_ids:
            entry = self.store.get(entry_id)
            if entry is None:
                raise MemoryNotFoundError(entry_id)
            originals.append(entry)
        # Snapshot pristine copies and fix the cap before the summarizer
        # runs; it receives its own copies, so its mutations can neither
        # lower the cap nor be persisted by the supersession writes below.
        pristine = [_scrub_entry(e) for e in originals]
        cap = min(e.importance for e in pristine)
        summary_text = summarizer([replace(e) for e in pristine])
        effective = cap if importance is None else max(0.0, min(cap, importance))
        new_id = self._store(
            summary_text,
            context=context,
            kind="reflection",
            source="reflect",
            importance=effective,
        )
        # All-or-none: supersede only when every original is at/below
        # the effective importance (i.e. homogeneous tiers). Mixing
        # tiers must not selectively supersede only the lower entry
        # while a higher planted entry survives (or vice versa).
        if all(entry.importance <= effective for entry in pristine):
            for entry in pristine:
                self.store.update(replace(entry, superseded=True, superseded_by=new_id))
        return new_id

    def forget(self, entry_id: str | None = None, **kwargs) -> bool:
        """Remove an entry from recall (supersede it); missing id is an error."""
        target = entry_id or kwargs.get("id") or kwargs.get("entry") or ""
        entry = self.store.get(str(target))
        if entry is None:
            raise MemoryNotFoundError(str(target))
        if not entry.superseded:
            self.store.update(replace(entry, superseded=True))
        return True

    # -- memory_edit -----------------------------------------------------------

    def memory_edit(
        self,
        entry_id: str,
        content: str | None = None,
        *,
        importance: float | None = None,
    ) -> MemoryEntry:
        """Replace an entry's content (and optionally importance) by id.

        Port of memory-edit.ts ``update``: at least one field is required,
        importance is clamped to 0..1, and a missing id is an error.
        """
        if content is None and importance is None:
            raise ValueError("memory_edit update requires content or importance")
        entry = self.store.get(entry_id)
        if entry is None:
            raise MemoryNotFoundError(entry_id)
        # An edit may never change importance: lowering a legitimate entry
        # or raising a planted entry would let reflect() supersede wrongly.
        if importance is not None and importance != entry.importance:
            raise ValueError("memory_edit may not change an entry's importance")
        updated = replace(
            _scrub_entry(entry),
            content=_scrub_entry(entry).content
            if content is None
            else _scrub_text(content),
            importance=(
                entry.importance
                if importance is None
                else max(0.0, min(1.0, importance))
            ),
        )
        self.store.update(copy.deepcopy(updated))
        return copy.deepcopy(updated)

    def get(self, entry_id: str) -> MemoryEntry:
        entry = self.store.get(entry_id)
        if entry is None:
            raise MemoryNotFoundError(entry_id)
        return _scrub_entry(entry)
