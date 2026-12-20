"""BM25 search over the tool catalogue, field-weighted, pure stdlib.

MIT port from Hermes Agent, source files ``tools/tool_search_catalog.py``
(the deferred-tool catalogue: name / description / parameter-name search
text, field weights name 3 > text 1 with hint 2, and corpus IDF computed with
the Lucene variant) and ``tools/deferral.py`` (``search_catalog`` /
``dispatch_tool_search`` over that catalogue), with the ranking formula
itself following the BM25 that Hermes runs over SQLite FTS5 in
``tools/session_search_tool.py`` / ``persistence/.../search.py``.
© 2025 Nous Research, ported under the MIT licence.

Adapted rather than copied where OP differs: Hermes' catalogue ranking is a
coverage/IDF hybrid over Snowball-stemmed tokens and its session search
delegates BM25 to FTS5; neither the stemmer nor FTS5 is a dependency OP
carries, so this port implements textbook BM25 (Lucene IDF) directly in the
standard library over the same three fields, weighted name (3) >
description (2) > parameters (1) as the task's field order requires. No
stemming: tokens are split on camelCase / snake_case boundaries and
lowercased, as in Hermes ``_words``.
"""

from __future__ import annotations

import math
import re
from collections import Counter
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any

NAME_WEIGHT = 3.0
DESCRIPTION_WEIGHT = 2.0
PARAMETER_WEIGHT = 1.0

_K1 = 1.5
_B = 0.75

_CAMEL = re.compile(r"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])")
_TOKEN_RE = re.compile(r"[A-Za-z0-9]+")


def tokenize(text: str) -> list[str]:
    """Split *text* into lowercase word tokens (Hermes ``_words`` shape)."""
    if not text:
        return []
    return [token.lower() for token in _TOKEN_RE.findall(_CAMEL.sub(" ", text))]


@dataclass(frozen=True)
class ToolEntry:
    """One catalogue entry: a tool's name, description and parameter text."""

    name: str
    description: str = ""
    parameters_text: str = ""


def entry_from_tool_def(tool_def: dict[str, Any]) -> ToolEntry | None:
    """Build an entry from an OpenAI-shaped or flat tool definition dict.

    Parameter text is the parameter names plus their descriptions, mirroring
    Hermes ``_entry_search_text`` (top-level parameter names; schema bodies
    are noise).
    """
    raw_fn = tool_def.get("function")
    fn: dict[str, Any] = raw_fn if isinstance(raw_fn, dict) else tool_def
    name = fn.get("name")
    if not isinstance(name, str) or not name:
        return None
    description = fn.get("description") or ""
    params = fn.get("parameters")
    param_parts: list[str] = []
    if isinstance(params, dict):
        props = params.get("properties")
        if isinstance(props, dict):
            for param_name, spec in props.items():
                param_parts.append(str(param_name))
                if isinstance(spec, dict) and isinstance(spec.get("description"), str):
                    param_parts.append(spec["description"])
    flat_params = fn.get("parameters_text")
    if isinstance(flat_params, str):
        param_parts.append(flat_params)
    return ToolEntry(
        name=name, description=str(description), parameters_text=" ".join(param_parts)
    )


_FIELDS = ("name", "description", "parameters_text")
_FIELD_WEIGHTS = (NAME_WEIGHT, DESCRIPTION_WEIGHT, PARAMETER_WEIGHT)


def _field_terms(entry: ToolEntry) -> list[Counter[str]]:
    """Per-field term counts for one entry, in ``_FIELDS`` order."""
    return [Counter(tokenize(getattr(entry, field))) for field in _FIELDS]


class ToolSearch:
    """A BM25 index over a fixed catalogue of tool entries.

    Scoring is BM25F-style: BM25 is computed per field (each field has its
    own length normalisation, so repeated description terms cannot swamp a
    name match) and the field scores are summed under the field weights
    name (3) > description (2) > parameters (1). IDF is the Lucene variant
    over the whole entry.
    """

    def __init__(self, entries: list[ToolEntry]) -> None:
        self._entries = list(entries)
        self._field_freqs: list[list[Counter[str]]] = [
            _field_terms(e) for e in self._entries
        ]
        self._field_lengths: list[list[int]] = [
            [sum(tf.values()) for tf in fields] for fields in self._field_freqs
        ]
        count = len(self._entries)
        self._field_avg_lengths = [
            (
                sum(lengths[i] for lengths in self._field_lengths) / count
                if count
                else 0.0
            )
            for i in range(len(_FIELDS))
        ]
        document_freq: Counter[str] = Counter()
        for fields in self._field_freqs:
            for term in set().union(*(tf.keys() for tf in fields)) if fields else set():
                document_freq[term] += 1
        self._document_freq = document_freq

    @classmethod
    def from_tool_defs(cls, tool_defs: list[dict[str, Any]]) -> ToolSearch:
        """Index OpenAI-shaped / flat tool definition dicts."""
        entries = [e for td in tool_defs if (e := entry_from_tool_def(td)) is not None]
        return cls(entries)

    def _idf(self, term: str) -> float:
        """Lucene IDF variant: always positive, as Hermes' ranking assumes."""
        n = len(self._entries)
        df = self._document_freq.get(term, 0)
        return math.log(1.0 + (n - df + 0.5) / (df + 0.5))

    def search(self, query: str, limit: int = 5) -> list[tuple[str, float]]:
        """Ranked ``(tool_name, score)`` pairs for *query*, best first.

        Only positive scores are returned; ties break on tool name so the
        order is deterministic. ``limit <= 0`` returns nothing.
        """
        if limit <= 0 or not self._entries:
            return []
        query_terms = set(tokenize(query))
        if not query_terms:
            return []
        scored: list[tuple[str, float]] = []
        for idx, entry in enumerate(self._entries):
            score = 0.0
            for field_idx, weight in enumerate(_FIELD_WEIGHTS):
                avg_length = self._field_avg_lengths[field_idx]
                if not avg_length:
                    continue
                tf = self._field_freqs[idx][field_idx]
                length = self._field_lengths[idx][field_idx]
                for term in query_terms:
                    freq = tf.get(term, 0)
                    if not freq:
                        continue
                    denominator = freq + _K1 * (1.0 - _B + _B * length / avg_length)
                    score += (
                        weight * self._idf(term) * (freq * (_K1 + 1.0)) / denominator
                    )
            if score > 0:
                scored.append((entry.name, score))
        scored.sort(key=lambda pair: (-pair[1], pair[0]))
        return scored[:limit]


def search_tools(
    catalogue: Sequence[ToolEntry | dict[str, Any]],
    query: str,
    limit: int = 5,
) -> list[tuple[str, float]]:
    """One-shot search over entries or tool-def dicts; see :meth:`ToolSearch.search`."""
    entries: list[ToolEntry] = []
    for item in catalogue:
        if isinstance(item, ToolEntry):
            entries.append(item)
        elif isinstance(item, dict):
            entry = entry_from_tool_def(item)
            if entry is not None:
                entries.append(entry)
    return ToolSearch(entries).search(query, limit)


__all__ = [
    "DESCRIPTION_WEIGHT",
    "NAME_WEIGHT",
    "PARAMETER_WEIGHT",
    "ToolEntry",
    "ToolSearch",
    "entry_from_tool_def",
    "search_tools",
    "tokenize",
]
