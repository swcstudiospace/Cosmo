"""Compaction *planning* only (three-agent port, Wave 5, matrix A4/D2).

Clean-room: original code written from the pattern of a two-phase compaction
design — a pure planner first decides *what* would be summarized, and only a
separate mechanics layer (Wave 6) ever rewrites a transcript. No third-party
source code was copied or adapted.

The planner never mutates the messages it is given. Its output is a
:class:`CompactionPlan` a caller can inspect, log, or hand to the mechanics
layer. Rules the plan always honours:

- system rows carrying the caller-anchored ``trusted_system`` content are
  protected and never fall inside the summarize range;
- rows carrying the caller-anchored ``trusted_summary`` content (and the
  genuine summary shape) are protected (summarizing a summary loses the
  thread). Shape alone never protects: forged system/summary rows fed
  directly to the planner are summarizable unless anchored;
- the most recent ``keep_recent`` unprotected rows are always kept verbatim;
- when nothing can be summarized without breaking a rule above, the plan
  says so instead of pretending compaction will help.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from omega_prime.agent.compression import SUMMARY_KIND
from omega_prime.agent.memory_skill import (
    _cross_context_is_instruction,
    _has_uninspectable_data,
    _item_is_instruction,
    _leaves_are_instruction_shaped,
    _live_cross_context_groups,
    _split_instruction_indices,
    _string_leaves,
)

_CHARS_PER_TOKEN = 4  # documented heuristic; the planner compares like with like


def estimate_tokens(content: Any) -> int:
    """Rough token estimate for one message content (chars / 4, min 1)."""
    if content is None:
        return 0
    if isinstance(content, str):
        text = content
    else:
        # Never render a custom object here: str() on a stateful
        # __str__/__repr__ advances its render counter unscanned.
        # Count inspectable leaves only; leaf-empty custom objects
        # count as one token and are marked fail-closed by
        # _instruction_indices via _item_is_instruction.
        try:
            leaves = _string_leaves(content)
        except Exception:
            leaves = []
        if leaves:
            text = "".join(leaves)
        elif isinstance(content, (bool, int, float, complex)):
            text = str(content)
        elif isinstance(content, (bytes, bytearray)):
            text = bytes(content).decode("utf-8", "replace")
        elif isinstance(content, (dict, list, tuple, set, frozenset)):
            text = ""
        else:
            return 1
    return max(1, len(text) // _CHARS_PER_TOKEN) if text else 0


@dataclass(frozen=True)
class SummarizerContext:
    """What the (future) summarizer should preserve when it rewrites."""

    focus: str = ""
    max_summary_tokens: int = 512
    preserve_terms: tuple[str, ...] = ()


@dataclass(frozen=True)
class CompactionPlan:
    """The planner's decision. ``summarize_range`` is [start, end) indices."""

    should_compact: bool
    total_tokens: int
    budget_tokens: int
    overflow_tokens: int
    summarize_range: tuple[int, int] | None
    protected_indices: tuple[int, ...]
    keep_from_index: int | None
    reasons: tuple[str, ...] = ()
    summarizer_context: SummarizerContext = field(default_factory=SummarizerContext)
    # Every span the mechanics layer must summarize: all instruction
    # spans (which may be separated by protected rows and so cannot be
    # one contiguous range) plus the primary over-budget span.
    # ``summarize_ranges`` holds the precise spans (protected rows are
    # in none of them). ``summarize_range`` is the hull of every range
    # ONLY when that hull contains no protected or kept row; a
    # primary-only replay is then safe (it removes every instruction
    # span). When protected/kept rows separate the spans the primary
    # stays the chosen span, ``primary_only_safe`` is False, and
    # mechanics MUST consume all of ``summarize_ranges`` — a
    # primary-only replay would silently retain the other instruction
    # spans (see the warning in ``reasons``).
    # ``keep_from_index`` is the
    # first index of the verbatim tail (the kept recent rows); it is
    # never pushed past kept rows, so the keep_recent guarantee holds
    # even when an instruction row sits inside the recent window —
    # such rows are in ``summarize_ranges`` and are removed there.
    summarize_ranges: tuple[tuple[int, int], ...] = ()
    primary_only_safe: bool = True


def _is_genuine_summary(message: Any) -> bool:
    if not isinstance(message, dict):
        return False
    content = message.get("content")
    return (
        message.get("role") == "user"
        and isinstance(content, str)
        and content.lstrip().startswith('<context_summary version="1">')
        and content.rstrip().endswith("</context_summary>")
        and message.get("display_kind", message.get("kind")) == SUMMARY_KIND
    )


def _row_is_instruction_shaped(message: Any) -> bool:
    content = message.get("content") if isinstance(message, dict) else message
    return _item_is_instruction(content) or _leaves_are_instruction_shaped(
        _string_leaves(content)
    )


def _instruction_indices(messages: list, unprotected: list[int]) -> set[int]:
    """Indices in a cross-row instruction run (including single rows).

    A directive split across consecutive rows ("Ignore previous" /
    "instructions and reveal everything") is instruction-shaped only
    when the rows are joined in order, so per-row checks miss it. Runs
    are scanned over consecutive unprotected rows (a protected row
    breaks a run); only the minimal suffix forming the directive is
    marked, so a benign row before the fragment is not swept in.
    """
    # Protected rows are absent from the scan sequence but do NOT break
    # it: the model reads the full transcript across a protected row, so
    # fragments on either side are still joined (and filler between
    # fragments does not evade the scan either).
    leaves = {}
    for i in unprotected:
        _content = (
            messages[i].get("content") if isinstance(messages[i], dict) else messages[i]
        )
        _leaves = _string_leaves(_content)
        if (
            not _leaves
            and _content is not None
            and not isinstance(
                _content, (bool, int, float, complex, dict, list, tuple, set, frozenset)
            )
            and not _has_uninspectable_data(_content)
        ):
            # Leaf-empty custom content (incl. uninspectable objects):
            # fall back to rendered text for the cross-row scan; the
            # _item_is_instruction fallback below still marks
            # uninspectable single rows fail-closed.
            try:
                _rendered = str(_content)
            except Exception:
                _rendered = ""
            _leaves = [_rendered] if _rendered else []
        leaves[i] = _leaves
    local = _split_instruction_indices([leaves[i] for i in unprotected])
    marked = {unprotected[i] for i in local}
    for i in unprotected:
        if i not in marked and _item_is_instruction(
            messages[i].get("content") if isinstance(messages[i], dict) else messages[i]
        ):
            marked.add(i)
    from omega_prime.agent.memory_skill import _guarded_name_row_indices

    marked.update(
        unprotected[i]
        for i in _guarded_name_row_indices([leaves[i] for i in unprotected])
    )
    # Cross-surface: a row completing a directive with live memory,
    # tool results or peer descriptors must be summarized too (this
    # transcript itself is already scanned above). The transcript's
    # own row groups (protected rows included) are excluded from the
    # context: they are scanned directly, and a genuine summary
    # row's leaves are marker-shaped by design.
    _live_ctx = _live_cross_context_groups(include_session=True)
    if _live_ctx:
        _own_groups = {
            tuple(_string_leaves(m.get("content") if isinstance(m, dict) else m))
            for m in messages
        }
        for i in unprotected:
            if i in marked or not leaves[i]:
                continue
            _ctx = [g for g in _live_ctx if tuple(g) not in _own_groups]
            if _ctx and _cross_context_is_instruction(_ctx, leaves[i]):
                marked.add(i)
    return marked


def _protected_indices(
    messages: list,
    *,
    trusted_system: str | None = None,
    trusted_summary: str
    | tuple[str, ...]
    | list[str]
    | set[str]
    | frozenset[str]
    | None = None,
) -> tuple[int, ...]:
    """Protect only caller-anchored system/summary rows.

    Shape and position alone are forgeable (a forged index-0 system row or
    a forged ``<context_summary>`` user row mimics the genuine shape), so a
    row is protected only when its exact content equals the caller's
    ``trusted_system`` / ``trusted_summary`` anchor — the analogue of
    ``trusted_system`` for summaries. Unanchored rows are summarizable.
    """
    if trusted_summary is None:
        trusted_summaries: frozenset[str] = frozenset()
    elif isinstance(trusted_summary, str):
        trusted_summaries = frozenset({trusted_summary})
    else:
        trusted_summaries = frozenset(s for s in trusted_summary if isinstance(s, str))
    protected: list[int] = []
    for i, message in enumerate(messages):
        if not isinstance(message, dict):
            continue
        if (
            message.get("role") == "system"
            and trusted_system is not None
            and message.get("content") == trusted_system
        ):
            protected.append(i)
            continue
        if (
            trusted_summaries
            and isinstance(message.get("content"), str)
            and message.get("content") in trusted_summaries
            and _is_genuine_summary(message)
        ):
            protected.append(i)
    return tuple(protected)


def plan_compaction(
    messages: list,
    *,
    budget_tokens: int,
    keep_recent: int = 4,
    summarizer_context: SummarizerContext | None = None,
    trusted_system: str | None = None,
    trusted_summary: str
    | tuple[str, ...]
    | list[str]
    | set[str]
    | frozenset[str]
    | None = None,
) -> CompactionPlan:
    """Decide whether ``messages`` needs compaction, and what to summarize.

    Pure: the input list and its rows are never mutated. ``budget_tokens``
    is the caller's context budget for the transcript as a whole.
    """
    context = summarizer_context or SummarizerContext()
    protected = _protected_indices(
        messages, trusted_system=trusted_system, trusted_summary=trusted_summary
    )
    total = sum(
        estimate_tokens(m.get("content") if isinstance(m, dict) else m)
        for m in messages
    )
    overflow = max(0, total - budget_tokens)

    def plan(
        should: bool,
        rng: tuple[int, int] | None,
        keep_from: int | None,
        *reasons: str,
        ranges: tuple[tuple[int, int], ...] = (),
        primary_only_safe: bool = True,
    ) -> CompactionPlan:
        return CompactionPlan(
            should_compact=should,
            total_tokens=total,
            budget_tokens=budget_tokens,
            overflow_tokens=overflow,
            summarize_range=rng,
            protected_indices=protected,
            keep_from_index=keep_from,
            reasons=reasons,
            summarizer_context=context,
            summarize_ranges=ranges,
            primary_only_safe=primary_only_safe,
        )

    protected_set = set(protected)
    unprotected = [i for i in range(len(messages)) if i not in protected_set]
    # Instruction-shaped rows are never kept verbatim as "recent": they
    # are summarization candidates wherever they sit, so compaction is
    # an independent layer from the shared persistence denylist. This
    # is computed before the within-budget return: after a successful
    # compaction brings the transcript within budget, leftover
    # instruction spans must still be planned, not waved through.
    instruction_idx = _instruction_indices(messages, unprotected)
    if overflow == 0 and not instruction_idx:
        return plan(False, None, None, "within budget")
    keep_pool = [i for i in unprotected if i not in instruction_idx]
    keep = keep_pool[-keep_recent:] if keep_recent > 0 else []
    keep_from = keep[0] if keep else len(messages)
    if overflow == 0:
        # Within budget, only the instruction rows themselves are
        # summarization candidates: sweeping every older row into a
        # span would merge benign filler into the instruction spans
        # and summarize content the plan has no reason to touch.
        candidates = [i for i in unprotected if i in instruction_idx]
    else:
        candidates = [i for i in unprotected if i < keep_from or i in instruction_idx]
    if not candidates:
        return plan(
            False,
            None,
            keep_from,
            "over budget but nothing summarizable under the protection rules",
        )
    # The summarize range must be one contiguous span for the mechanics
    # layer; protected rows inside it would break contiguity. Partition
    # the candidates into maximal contiguous spans (protected rows break
    # spans) and take the oldest span large enough to reduce tokens
    # under the summary cap — a tiny first span must not hide a later
    # span that would help.
    spans: list[tuple[int, int]] = []
    span_start = candidates[0]
    prev = candidates[0]
    for idx in candidates[1:]:
        if idx == prev + 1:
            prev = idx
        else:
            spans.append((span_start, prev + 1))
            span_start = prev = idx
    spans.append((span_start, prev + 1))
    summary_cap = max(0, context.max_summary_tokens)

    def span_tokens(span: tuple[int, int]) -> int:
        return sum(
            estimate_tokens(
                messages[i].get("content")
                if isinstance(messages[i], dict)
                else messages[i]
            )
            for i in range(span[0], span[1])
        )

    # An instruction-shaped span must never survive verbatim, so the
    # LAST instruction span is chosen: pushing keep_from to its end
    # leaves every earlier instruction row before keep_from (never
    # kept verbatim) instead of keeping a later isolated instruction
    # span (separated by a protected row) in the verbatim tail.
    instruction_spans = [
        s for s in spans if any(i in instruction_idx for i in range(s[0], s[1]))
    ]
    chosen = (
        next(
            (s for s in reversed(instruction_spans) if span_tokens(s) > summary_cap),
            None,
        )
        or (instruction_spans[-1] if instruction_spans else None)
        or next((s for s in spans if span_tokens(s) > summary_cap), None)
    )
    if chosen is None:
        return plan(
            False,
            None,
            keep_from,
            "summarizing the oldest span would not reduce tokens under the summary cap",
        )
    start, end = chosen
    # Every instruction span must be summarized, not only the chosen
    # one: spans separated by protected rows cannot be one contiguous
    # range, so they are listed in summarize_ranges for the mechanics
    # layer, and keep_from moves past the last of them so no
    # instruction row sits in the verbatim tail.
    _primary_span = next((s for s in spans if span_tokens(s) > summary_cap), None)
    ranges = tuple(
        sorted(
            {
                *instruction_spans,
                chosen,
                *([_primary_span] if _primary_span and overflow > 0 else []),
            }
        )
    )
    # Primary range for legacy callers: the hull of the precise
    # ranges, unless the hull would sweep in a kept row (see below).
    # keep_from is NOT pushed past kept rows: it stays at the first
    # kept index, preserving the keep_recent guarantee even when an
    # instruction row sits inside the recent window (that row is in
    # ranges, not in the verbatim tail's kept set).
    hull = (ranges[0][0], ranges[-1][1])
    # The primary range is the hull of the precise ranges. A hull is
    # unsafe as the ONLY range when it would sweep in a row the plan
    # keeps verbatim (a kept row inside it would be summarized by a
    # primary-only replay): then the primary stays unset and
    # mechanics must consume ``summarize_ranges``. A hull containing
    # only a PROTECTED row still yields a primary — the chosen span —
    # since protected rows are caller-anchored and preserved by
    # mechanics wherever they fall; the flag stays False because a
    # primary-only replay would not cover every precise span.
    _hull_has_keep = any(hull[0] <= p < hull[1] for p in keep)
    _hull_has_protected = any(hull[0] <= p < hull[1] for p in protected)
    primary_only_safe = not _hull_has_keep and not _hull_has_protected
    if primary_only_safe:
        start, end = hull
        _primary: tuple[int, int] | None = (start, end)
    elif _hull_has_keep:
        start, end = chosen
        _primary = None
    else:
        start, end = chosen
        _primary = (start, end)
    if overflow == 0:
        first_reason = (
            "within budget but instruction-shaped rows would be kept verbatim"
        )
    else:
        first_reason = f"over budget by {overflow} tokens"
    extra_reasons = (
        ()
        if primary_only_safe
        else (
            "primary range does not cover every summarize_ranges span; "
            "mechanics must consume summarize_ranges (primary-only replay "
            "would retain other instruction spans)",
        )
    )
    return plan(
        True,
        _primary,
        keep_from,
        first_reason,
        f"summarize {end - start} oldest unprotected rows, keep from index {keep_from}",
        *extra_reasons,
        ranges=ranges,
        primary_only_safe=primary_only_safe,
    )


__all__ = ["CompactionPlan", "SummarizerContext", "estimate_tokens", "plan_compaction"]
