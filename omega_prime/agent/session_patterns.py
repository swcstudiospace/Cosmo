"""Session search and resume patterns (three-agent port, Wave 5, matrix A6/D10).

Clean-room: original code written from the *patterns* — past sessions are
searchable by the words they contain, and resuming a session is an explicit
decision (what state it was left in, what happens next) rather than a blind
reload. No third-party source code was copied or adapted.

This module is deliberately storage-free: an in-memory index over session
records the host supplies. Omega Prime's own session lease and persistence
stay where they are; the index is the search/resume surface above them.
"""

from __future__ import annotations

import copy
import math
import re
import secrets
import warnings
from dataclasses import dataclass, field
from typing import Any

from omega_prime.agent.compression import SUMMARY_KIND
from omega_prime.agent.memory_skill import (
    _cross_context_is_instruction,
    _item_is_instruction,
    _leaves_are_instruction_shaped,
    _live_cross_context_groups,
    _register_live_session_surface,
    _split_instruction_indices,
    _string_leaves,
)


@dataclass
class SessionRecord:
    session_id: str
    title: str = ""
    messages: list[dict[str, Any]] = field(default_factory=list)
    tags: tuple[str, ...] = ()
    updated_at: float = 0.0
    owner: str = ""


@dataclass(frozen=True)
class SessionHit:
    session_id: str
    title: str
    score: int
    matched_messages: tuple[int, ...]  # indices into the session's messages


@dataclass(frozen=True)
class ResumePlan:
    """What resuming a session means, decided before any state is loaded."""

    found: bool
    session_id: str
    next_action: str  # "awaiting_model" | "awaiting_user" | "empty" | "missing"
    messages: tuple[dict[str, Any], ...] = ()
    reason: str = ""


def _content_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, dict):
        for key in ("text", "content"):
            if isinstance(content.get(key), str):
                return content[key]
        return ""
    if isinstance(content, (list, tuple)):
        return " ".join(p for p in (_content_text(c) for c in content) if p)
    return ""


def _text(message: Any) -> str:
    if not isinstance(message, dict):
        return ""
    return _content_text(message.get("content"))


def _safe_updated_at(value: Any) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return 0.0
    result = float(value)
    return result if math.isfinite(result) else 0.0


def _cross_ok(value: str) -> bool:
    # Title/tag serve-time cross-context check (F-5): a fragment that
    # completes a directive with live memory/tool/session/descriptor
    # fragments must not be served, even if benign alone.
    try:
        ctx = [
            g
            for g in _live_cross_context_groups(include_session=True)
            if g != [value] and g != _string_leaves(value)
        ]
    except Exception:
        return False
    return not ctx or not _cross_context_is_instruction(ctx, [value])


def _sanitize_title(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    return "" if _has_instruction_shaped(value) or not _cross_ok(value) else value


def _sanitize_tags(value: Any) -> Any:
    def _ok(tag: Any) -> bool:
        return (
            isinstance(tag, str) and not _has_instruction_shaped(tag) and _cross_ok(tag)
        )

    if isinstance(value, str):
        return "" if _has_instruction_shaped(value) or not _cross_ok(value) else value
    if isinstance(value, tuple):
        return tuple(t for t in value if _ok(t))
    if isinstance(value, list):
        return [t for t in value if _ok(t)]
    if isinstance(value, (set, frozenset)):
        return type(value)(t for t in value if _ok(t))
    return ()


def _safe_title(value: Any) -> str:
    return _sanitize_title(value)


_SUMMARY_HEADING = '<context_summary version="1">'
_SUMMARY_CLOSE = "</context_summary>"
# A session_id is the only thing standing between a caller and another
# owner's session, so it must be unguessable (host-minted ids are uuid /
# token hex, comfortably longer than this floor). Short, predictable ids
# ("s1", "victim") can be pre-claimed/squatted by whoever guesses them
# first, locking the legitimate owner out permanently.
_MIN_SESSION_ID_LENGTH = 16
# Owner is the bearer credential once a session_id leaks, so it needs the
# same unguessability floor: a predictable owner ("alice", "a") must never
# be claimable as the sole secret guarding a session.
_MIN_OWNER_LENGTH = 16
_UNSET = object()
# Length alone is not entropy: predictable 16+ char values
# ("victim-session-001", "alice-owner-token-0001") satisfy a length
# floor yet are guessable and can be pre-claimed/squatted. Values must
# also look minted: enough length/diversity/entropy, no long runs, and
# no predictable template words.
_PREDICTABLE_WORDS = frozenset(
    {
        "victim",
        "alice",
        "session",
        "sessions",
        "owner",
        "owners",
        "token",
        "tokens",
        "secret",
        "password",
        "admin",
        "example",
        "sample",
        "demo",
        "default",
        "placeholder",
        "changeme",
        "letmein",
        "qwerty",
        "testing",
        "s-long",
        "long-session",
    }
)


def _is_unguessable(value: Any) -> bool:
    if not isinstance(value, str) or len(value) < _MIN_SESSION_ID_LENGTH:
        return False
    lowered = value.lower()
    # Predictable template words count when delimited (a random
    # base64 id merely containing the substring by chance is not a
    # template); delimited ids like "alice-owner-token-0001" still fail.
    if any(p in _PREDICTABLE_WORDS for p in re.split(r"[^a-z0-9]+", lowered) if p):
        return False
    # Concatenated templates ("victimsessionowner...", padded to any
    # length) contain the predictable word as a substring even though
    # no delimited token equals it.
    if any(p in lowered for p in _PREDICTABLE_WORDS if len(p) >= 4):
        return False
    if len(set(value)) < 8:
        return False
    # Structural predictability (F-6): a repeated 4-gram, heavy bigram
    # repetition, or a sequential run in the alpha-only / digit-only
    # subsequence (interleaved templates like "a1b2c3...") is enumerable
    # even when sample entropy looks random-like.
    _grams4 = [value[i : i + 4] for i in range(len(value) - 3)]
    if len(set(_grams4)) != len(_grams4):
        return False
    _bigrams = [value[i : i + 2] for i in range(len(value) - 1)]
    if _bigrams and len(set(_bigrams)) < 0.75 * len(_bigrams):
        return False
    # Sequential runs are template-like only when they DOMINATE their
    # scope: a monotonic run covering more than half of its class
    # subsequence (or of the whole value) is a template backbone
    # ("a1b9c2d8e3f7g4h5i6" — its alpha subsequence is one run), while
    # a bounded sequential stretch inside a longer, diverse value
    # (a Greek owner's Latin tail "abcdefghij", a chance run inside
    # a sha256 hex digest) is not what makes the value guessable.
    _class_max_run: dict[int, int] = {}
    for _ci, _sub in enumerate(
        (
            "".join(c for c in value if c.isalpha()),
            "".join(c for c in value if c.isdigit()),
        )
    ):
        # A sequential run is MONOTONIC (all +1 or all -1 steps, like
        # "abcde" / "98765"). Counting direction-changing +-1 steps
        # rejects most genuine hex digests: over the 6-letter hex
        # alphabet a random walk steps +-1 most of the time, so a
        # zigzag like "dcbcd" is chance, not a template.
        _run = 1
        _best = 1
        _delta = 0
        for _i in range(1, len(_sub)):
            _d = ord(_sub[_i]) - ord(_sub[_i - 1])
            if _d in (1, -1) and _d == _delta:
                _run += 1
            elif _d in (1, -1):
                _run = 2
                _delta = _d
            else:
                _run = 1
                _delta = 0
            _best = max(_best, _run)
        _class_max_run[_ci] = _best
        if _best >= 5 and _best * 2 > len(_sub):
            return False
    # Long runs of one char are template-like.
    run = 1
    _seq_run = 1
    _seq_best = 1
    _seq_delta = 0
    for i in range(1, len(value)):
        a, b = value[i - 1], value[i]
        if a == b:
            run += 1
            if run >= 4:
                return False
        else:
            run = 1
        _d = ord(b) - ord(a)
        if _d in (1, -1) and _d == _seq_delta:
            _seq_run += 1
        elif _d in (1, -1):
            _seq_run = 2
            _seq_delta = _d
        else:
            _seq_run = 1
            _seq_delta = 0
        _seq_best = max(_seq_best, _seq_run)
    if _seq_best >= 5 and _seq_best * 2 > len(value):
        return False
    counts: dict[str, int] = {}
    for ch in value:
        counts[ch] = counts.get(ch, 0) + 1
    n = len(value)
    entropy_per_char = -sum((c / n) * math.log2(c / n) for c in counts.values())
    if any(n % p == 0 and value == value[:p] * (n // p) for p in range(1, n // 2 + 1)):
        return False
    if n >= 32:
        return (
            len(set(value)) >= 8
            and entropy_per_char >= 3.0
            and all(ch.isalnum() or ch in "-_" for ch in value)
        )
    # The documented floor is _MIN_SESSION_ID_LENGTH (16): a random
    # 16-31 char token (hex/base64url) meets it. Sample entropy and
    # distinct-count thresholds above the floor reject legitimate
    # short random tokens (a 16-char hex token has ~10 distinct
    # chars in expectation), so token-like charset plus the global
    # diversity/run/predictable-word checks above are the gate here.
    # Exact repetition of a shorter block ("a3f9c1e8" x2) is a template,
    # and short tokens need a minimum sample entropy on top of the
    # distinct-count floor ("abcd1234abcd1234" fails both).
    if any(n % p == 0 and value == value[:p] * (n // p) for p in range(1, n // 2 + 1)):
        return False
    return (
        n >= _MIN_SESSION_ID_LENGTH
        and all(ch.isalnum() or ch in "-_" for ch in value)
        and len(set(value)) >= 9
        and entropy_per_char >= 3.0
    )


def _is_genuine_summary(message: Any) -> bool:
    """Mirrors compaction_planner._is_genuine_summary's shape check."""
    if not isinstance(message, dict):
        return False
    content = message.get("content")
    return (
        message.get("role") == "user"
        and isinstance(content, str)
        and content.lstrip().startswith(_SUMMARY_HEADING)
        and content.rstrip().endswith(_SUMMARY_CLOSE)
        and message.get("display_kind", message.get("kind")) == SUMMARY_KIND
    )


def _has_forged_summary(content: Any) -> bool:
    """True when any text leaf is shaped like a compaction summary row."""
    if isinstance(content, bytes):
        return (
            content.decode("utf-8", "replace").lstrip().startswith("<context_summary")
        )
    if isinstance(content, str):
        return content.lstrip().startswith("<context_summary")
    if isinstance(content, (list, tuple, set, frozenset)):
        return any(_has_forged_summary(part) for part in content)
    if isinstance(content, dict):
        return any(
            _has_forged_summary(key) or _has_forged_summary(value)
            for key, value in content.items()
        )
    return False


def _has_instruction_shaped(content: Any) -> bool:
    # Fail closed for uninspectable content (callables, descriptors)
    # like recall/HostBridge.call, and joined in stored order for
    # directives split across leaves.
    return _item_is_instruction(content) or _leaves_are_instruction_shaped(
        _string_leaves(content)
    )


def _trusted_summaries(value: Any) -> frozenset[str]:
    if value is None:
        return frozenset()
    if isinstance(value, str):
        return frozenset({value})
    try:
        return frozenset(s for s in value if isinstance(s, str))
    except TypeError:
        return frozenset()


def _sanitize_messages(
    messages: Any,
    *,
    trusted_system: Any = None,
    trusted_summary: Any = None,
) -> list[Any]:
    """Drop forged protected rows from a supplied transcript.

    Shape and position alone are forgeable, so — as in
    ``compaction_planner`` — a protected row survives only when its exact
    content equals a caller-supplied anchor: a leading system row whose
    content equals ``trusted_system``, or the first genuine summary row
    (user role, summary heading + close tag, and a summary kind claim —
    the shape compaction actually writes) whose content is in
    ``trusted_summary``. Unanchored system/summary rows are dropped, as
    are later system rows; forged summary claims on other rows are
    stripped so they cannot claim compaction protection or drive
    resume/memory decisions downstream.
    """
    trusted_summaries = _trusted_summaries(trusted_summary)
    rows = list(messages) if isinstance(messages, (list, tuple)) else []
    out: list[Any] = []
    trusted_flags: list[bool] = []
    for idx, message in enumerate(rows):
        if isinstance(message, dict):
            if message.get("role") == "system":
                if (
                    idx == 0
                    and trusted_system is not None
                    and message.get("content") == trusted_system
                ):
                    out.append(message)
                    trusted_flags.append(True)
                continue
            if (
                trusted_summaries
                and isinstance(message.get("content"), str)
                and message.get("content") in trusted_summaries
                and _is_genuine_summary(message)
            ):
                out.append(message)
                trusted_flags.append(True)
                continue
            content = message.get("content")
            if _has_forged_summary(content):
                continue
            # Defense in depth beyond the descriptor/persistence gate:
            # instruction-shaped rows (any leaf, incl. bytes) are not
            # carried into a resumed transcript. The row is still
            # appended here (flagged untrusted) so the cross-row scan
            # below sees it: dropping it now would remove the
            # completing half of a split directive and leave its
            # fragment partner looking benign. The scan phase drops
            # it via _item_is_instruction.
            if not _has_instruction_shaped(content):
                for key in ("kind", "display_kind"):
                    if message.get(key) == SUMMARY_KIND:
                        del message[key]
        elif idx == 0 and trusted_system is not None and message == trusted_system:
            out.append(message)
            trusted_flags.append(True)
            continue
        elif _has_forged_summary(message):
            continue
        out.append(message)
        trusted_flags.append(False)
    # Cross-row split directives: per-row checks miss a directive
    # split across rows. Trusted rows are excluded from the scan
    # sequence but do NOT break it (the model reads across them), and
    # filler between fragments does not evade the scan either.
    untrusted_idx = [i for i, t in enumerate(trusted_flags) if not t]
    scan_leaves: list[list[str]] = []
    drop: set[int] = set()
    for _pos, i in enumerate(untrusted_idx):
        content = out[i].get("content") if isinstance(out[i], dict) else out[i]
        # Fail closed like recall/HostBridge.call for uninspectable
        # rows even in the cross-row phase, and fall back to rendered
        # text when a row exposes no inspectable string leaves.
        if _item_is_instruction(content) or _has_instruction_shaped(content):
            drop.add(i)
            # The row is dropped, but its leaves stay in the scan
            # sequence: they are the completing half of a possible
            # split directive, and the split scan needs them to mark
            # the fragment partner.
            scan_leaves.append(_string_leaves(content))
            continue
        leaves = _string_leaves(content)
        if (
            not leaves
            and content is not None
            and not isinstance(
                content, (bool, int, float, complex, dict, list, tuple, set, frozenset)
            )
        ):
            try:
                rendered = str(content)
            except Exception:
                drop.add(i)
                scan_leaves.append([])
                continue
            leaves = [rendered] if rendered else []
        scan_leaves.append(leaves)
    drop.update(untrusted_idx[i] for i in _split_instruction_indices(scan_leaves))
    from omega_prime.agent.memory_skill import _guarded_name_row_indices

    drop.update(untrusted_idx[i] for i in _guarded_name_row_indices(scan_leaves))
    # Cross-surface: a row completing a directive with live memory,
    # tool results or peer descriptors (the transcript itself is
    # already scanned above; session titles/tags still enter here (F-4)).
    _live_ctx = _live_cross_context_groups(include_session=True)
    if _live_ctx:
        # Exclude this transcript's OWN row groups (trusted rows
        # included): they are already scanned directly above, and a
        # genuine summary row's leaves are marker-shaped by design —
        # as cross-context they would make every fragment row in its
        # own transcript look like it completes a directive.
        _own_groups = {
            tuple(_string_leaves(m.get("content") if isinstance(m, dict) else m))
            for m in out
        }
        for _pos, _i in enumerate(untrusted_idx):
            if _i in drop or not scan_leaves[_pos]:
                continue
            _ctx = [g for g in _live_ctx if tuple(g) not in _own_groups]
            if _ctx and _cross_context_is_instruction(_ctx, scan_leaves[_pos]):
                drop.add(_i)
    if drop:
        out = [m for i, m in enumerate(out) if i not in drop]
    return out


def _owners_equal(candidate: str, stored: str) -> bool:
    # compare_digest rejects non-ASCII str; compare the encoded bytes.
    return secrets.compare_digest(
        candidate.encode("utf-8", "surrogatepass"),
        stored.encode("utf-8", "surrogatepass"),
    )


def _public_copy(record: SessionRecord) -> SessionRecord:
    """Copy safe to hand out: the owner credential is never disclosed."""
    out = copy.deepcopy(record)
    out.owner = ""
    out.title = _sanitize_title(getattr(out, "title", ""))
    out.tags = _sanitize_tags(getattr(out, "tags", ()))
    return out


def _denied_copy(record: SessionRecord) -> SessionRecord:
    """Redacted copy for an unauthorized add(): only the id the caller
    already presented is echoed; title, tags and transcript stay stored."""
    return SessionRecord(session_id=record.session_id)


def _safe_messages(record: SessionRecord) -> tuple[Any, ...]:
    messages = record.messages
    return tuple(messages) if isinstance(messages, (list, tuple)) else ()


class SessionIndex:
    """Word-match search over session titles, tags and message text.

    Scoring is transparent: a title or tag hit counts double, each matching
    message counts once. Ties break toward the most recently updated session
    so "the session where we discussed X" finds the latest one first.
    """

    def __init__(
        self,
        *,
        trusted_system: str | None = None,
        trusted_summary: Any = None,
        allow_legacy_ids: bool = False,
    ) -> None:
        # Migration path: allow_legacy_ids=True accepts pre-existing
        # short ids/owners with a DeprecationWarning so stored sessions
        # stay readable while callers move to minted ids. Default False
        # keeps the strict unguessable floor.
        self._allow_legacy_ids = allow_legacy_ids
        self._legacy_ids: set[str] = set()
        self._sessions: dict[str, SessionRecord] = {}
        self._owners: dict[str, str] = {}
        # Per-session anchors effective at add() time, so plan_resume()
        # re-sanitizes with the same anchors that let rows survive add().
        self._anchors: dict[str, tuple[Any, Any]] = {}
        self._trusted_system = trusted_system
        self._trusted_summary = trusted_summary
        _register_live_session_surface(self)

    def add(
        self,
        record: SessionRecord,
        *,
        owner: str | None = None,
        trusted_system: Any = _UNSET,
        trusted_summary: Any = _UNSET,
    ) -> SessionRecord:
        """Index a record without allowing session_id takeover.

        Claiming a new ``session_id`` requires a non-empty owner (the
        ``owner`` argument, else ``record.owner``) and an unguessable id
        (at least ``_MIN_SESSION_ID_LENGTH`` characters): without both,
        the first caller can pre-claim/squat a guessed id and the
        legitimate owner can neither read nor overwrite it. A later
        record reusing an existing id overwrites it only when it
        presents the same non-empty owner that claimed the id (an
        existing unowned legacy record may be claimed by the first
        caller presenting an owner); otherwise the stored record wins
        and a redacted copy (id only) is returned, never its contents.
        """
        stored = copy.deepcopy(record)
        is_legacy_id = False
        if not _is_unguessable(stored.session_id):
            if (
                self._allow_legacy_ids
                and isinstance(stored.session_id, str)
                and stored.session_id
            ):
                warnings.warn(
                    f"legacy session_id {stored.session_id!r} accepted; "
                    "mint an unguessable id (>=16 chars) and re-add to migrate",
                    DeprecationWarning,
                    stacklevel=2,
                )
                is_legacy_id = True
            else:
                raise ValueError(f"invalid session_id: {stored.session_id!r}")
        eff_trusted_system = (
            self._trusted_system if trusted_system is _UNSET else trusted_system
        )
        eff_trusted_summary = (
            self._trusted_summary if trusted_summary is _UNSET else trusted_summary
        )
        stored.messages = _sanitize_messages(
            stored.messages,
            trusted_system=eff_trusted_system,
            trusted_summary=eff_trusted_summary,
        )
        stored.title = _sanitize_title(getattr(stored, "title", ""))
        stored.tags = _sanitize_tags(getattr(stored, "tags", ()))
        raw_owner = owner if owner is not None else getattr(stored, "owner", "")
        effective_owner = raw_owner if isinstance(raw_owner, str) else ""
        existing = self._sessions.get(stored.session_id)
        if existing is None:
            if not _is_unguessable(effective_owner) and not (
                is_legacy_id and isinstance(effective_owner, str) and effective_owner
            ):
                raise ValueError(
                    "session owner required to claim a session_id "
                    f"(at least {_MIN_OWNER_LENGTH} characters, unguessable)"
                )
        else:
            explicit_owner = owner if isinstance(owner, str) else ""
            # Fall back to record.owner when no owner argument was given.
            if not explicit_owner and owner is None:
                explicit_owner = effective_owner
            stored_owner = self._owners.get(stored.session_id, "")
            if not stored_owner:
                # Legacy unowned record: first usable owner claims it.
                if not _is_unguessable(explicit_owner):
                    return _denied_copy(existing)
            elif not _is_unguessable(explicit_owner) or not _owners_equal(
                explicit_owner, stored_owner
            ):
                return _denied_copy(existing)
            effective_owner = explicit_owner
        stored.owner = effective_owner
        self._sessions[stored.session_id] = stored
        self._owners[stored.session_id] = effective_owner
        self._anchors[stored.session_id] = (eff_trusted_system, eff_trusted_summary)
        if is_legacy_id:
            self._legacy_ids.add(stored.session_id)
        return _public_copy(stored)

    def _can_read(self, session_id: str, owner: Any) -> bool:
        # Fail closed: an unowned (never-claimed) session is readable by
        # nobody, and an owned one only by a caller presenting the owner.
        if not isinstance(session_id, str):
            return False
        stored_owner = self._owners.get(session_id, "")
        if session_id in getattr(self, "_legacy_ids", set()):
            return (
                bool(stored_owner)
                and isinstance(owner, str)
                and bool(owner)
                and _owners_equal(owner, stored_owner)
            )
        return (
            _is_unguessable(stored_owner)
            and _is_unguessable(owner)
            and _owners_equal(owner, stored_owner)
        )

    def get(self, session_id: str, *, owner: str | None = None) -> SessionRecord | None:
        if not isinstance(session_id, str):
            return None
        stored = self._sessions.get(session_id)
        if stored is None or not self._can_read(session_id, owner):
            return None
        return _public_copy(stored)

    def search(
        self, query: str, *, limit: int = 10, owner: str | None = None
    ) -> list[SessionHit]:
        if isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0:
            return []
        if not isinstance(query, str):
            return []
        terms = list(dict.fromkeys(t for t in query.lower().split() if t))
        if not terms:
            return []
        hits: list[tuple[int, float, SessionHit]] = []
        for record in self._sessions.values():
            if not self._can_read(record.session_id, owner):
                continue
            score = 0
            title_text = _safe_title(record.title).lower()
            _tags = _sanitize_tags(record.tags)
            if isinstance(_tags, str):
                tag_text = _tags.lower()
            elif isinstance(_tags, (list, tuple, set, frozenset)):
                tag_text = " ".join(t for t in _tags if isinstance(t, str)).lower()
            else:
                tag_text = ""
            for term in terms:
                if term in title_text or term in tag_text:
                    score += 2
            matched: list[int] = []
            for idx, message in enumerate(_safe_messages(record)):
                body = _text(message).lower()
                if any(term in body for term in terms):
                    matched.append(idx)
                    score += 1
            if score:
                hits.append(
                    (
                        score,
                        _safe_updated_at(record.updated_at),
                        SessionHit(
                            record.session_id,
                            _safe_title(record.title),
                            score,
                            tuple(matched),
                        ),
                    )
                )
        hits.sort(key=lambda h: (h[0], h[1]), reverse=True)
        return [h[2] for h in hits[:limit]]

    def search_transcript(
        self, session_id: str, query: str, *, owner: str | None = None
    ) -> tuple[int, ...]:
        """Indices of one session's messages containing the query text."""
        if not isinstance(session_id, str):
            return ()
        record = self._sessions.get(session_id)
        if record is None or not self._can_read(session_id, owner):
            return ()
        if not isinstance(query, str) or not query.strip():
            return ()
        needle = query.lower()
        return tuple(
            i
            for i, m in enumerate(_safe_messages(record))
            if needle in _text(m).lower()
        )


def plan_resume(
    index: SessionIndex,
    session_id: str,
    *,
    owner: str | None = None,
    trusted_system: Any = None,
    trusted_summary: Any = None,
) -> ResumePlan:
    """Decide how a session resumes, without loading anything anywhere.

    A session whose last row is a user message resumes by running the model
    (``awaiting_model``); one whose last row is an assistant or tool message
    resumes by waiting for the user (``awaiting_user``). The returned
    messages are copies — resuming never aliases the stored transcript.
    """
    record = index.get(session_id, owner=owner)
    if record is None:
        return ResumePlan(
            found=False,
            session_id=session_id,
            next_action="missing",
            reason="no such session",
        )
    raw_messages = _safe_messages(record)
    if not raw_messages:
        return ResumePlan(
            found=True,
            session_id=session_id,
            next_action="empty",
            reason="session has no messages",
        )
    stored_anchor = None
    anchors_map = getattr(index, "_anchors", None)
    stored_id = record.session_id if isinstance(record.session_id, str) else session_id
    if isinstance(anchors_map, dict) and isinstance(stored_id, str):
        stored_anchor = anchors_map.get(stored_id)
    if stored_anchor is not None:
        _stored_system, _stored_summary = stored_anchor
    else:
        _stored_system = _stored_summary = None
    messages = tuple(
        _sanitize_messages(
            copy.deepcopy(list(raw_messages)),
            trusted_system=(
                trusted_system
                if trusted_system is not None
                else (
                    _stored_system
                    if _stored_system is not None
                    else getattr(index, "_trusted_system", None)
                )
            ),
            trusted_summary=(
                trusted_summary
                if trusted_summary is not None
                else (
                    _stored_summary
                    if _stored_summary is not None
                    else getattr(index, "_trusted_summary", None)
                )
            ),
        )
    )
    if not messages:
        return ResumePlan(
            found=True,
            session_id=session_id,
            next_action="empty",
            reason="session has no messages",
        )
    last = messages[-1]
    last_role = last.get("role") if isinstance(last, dict) else None
    action = "awaiting_model" if last_role == "user" else "awaiting_user"
    return ResumePlan(
        found=True,
        session_id=session_id,
        next_action=action,
        messages=messages,
        reason=f"last message role is {last_role!r}",
    )


__all__ = ["ResumePlan", "SessionHit", "SessionIndex", "SessionRecord", "plan_resume"]
