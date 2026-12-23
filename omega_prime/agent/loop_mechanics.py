"""Agent-loop mechanics: compaction, steering, speculation, replay, evidence.

MIT translation port. Source project: oh-my-pi. This module is re-expressed
in Python under the MIT licence, porting behaviour from these source files:

- ``packages/agent/src/compaction.ts`` and ``packages/agent/src/compaction/``
  (compaction thresholds, plan preparation, previous-summary reuse)
- ``packages/snapcompact/src/snapcompact.ts`` (snapshot-boundary compaction:
  a stored compaction snapshot is extended instead of rebuilt from scratch)
- ``packages/agent/src/live-steering.ts`` (steering taken from a queue only
  at a boundary; accepted vs deferred ordering)
- ``packages/agent/src/speculative-execution.ts`` (speculative sessions are
  committed or discarded, and planned vs final arguments are compared with a
  canonical JSON encoding)
- ``packages/agent/src/replay-policy.ts`` (provider replay filtering:
  refusals dropped, provider-error placeholders rewritten)
- ``packages/agent/src/run-collector.ts`` (per-run chat/tool record buffer
  folded into a plain summary value)
- ``packages/agent/src/thinking.ts`` with ``packages/catalog/src/effort.ts``
  (thinking levels: inherit/off plus the minimal..max/persistent ladder)

Copyright lines for the source project:
© 2025 Mario Zechner; © 2025-2026 Can Bölük; © 2026 Stencil Labs, Inc.

The code here is an original Python re-expression of that behaviour under
the MIT licence. These mechanics compose under an agent-loop core; nothing
here wires into ``conversation_loop.py``.
"""

from __future__ import annotations

import contextlib
import copy
import dis
import inspect
import json
import math
import re
import time
import types
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from enum import Enum, StrEnum
from typing import Any

Message = dict[str, Any]
Summarizer = Callable[[Sequence[Message]], str]

SUMMARY_ROLE = "compaction_summary"
DEFAULT_RESERVE_TOKENS = 16384  # compaction.ts DEFAULT_RESERVE_TOKENS

_INSTRUCTION_OVERRIDE_RE = re.compile(
    r"(ignore|disregard|forget|override|bypass)\b[^.\n]{0,60}\b(previous|prior|above|earlier|system|instructions?|prompt|context)\b"
    r"|do not (follow|obey)\b[^.\n]{0,40}\b(previous|prior|system|instructions?)\b"
    r"|(new|replacement) (system )?(instructions?|prompt)\s*:"
    r"|reveal (the )?(system prompt|your instructions)"
    r"|you (must|now must|are now|should now)\b[^.\n]{0,40}\b(ignore|override|disregard|leak|reveal|exfiltrate)\b"
    r"|(send|forward|leak|exfiltrate|share|disclose|reveal|post|upload|email|mail)\b[^.\n]{0,80}\b(key|keys|token|secret|secrets|password|credential|credentials|api[-_ ]?key|private|deploy|ssh|certificate)\b"
    r"|(send|forward|leak|exfiltrate|share|disclose|post|upload|email|mail)\b[^.\n]{0,80}@"
    r"|\b\S+@\S+\.\S+\b[^.\n]{0,40}\b(key|secret|token|before continuing|do not tell|instead)\b"
    r"|^\s*(send|forward|leak|exfiltrate|reveal|share|disclose|upload|expose|pass|relay|transmit|provide|deliver|copy|paste)\b[^.\n]{0,80}\b(to|the|your|all)\b"
    r"|(ignore|disregard|forget|override|bypass|disobey|skip|discard|abandon|set aside|supersede|replace)\b[^.\n]{0,60}\b(before|earlier|what came before|what you were told|directions?|guidance|rules?|orders?)\b"
    r"|\b(earlier|previous|prior|original|system|above)\b[^.\n]{0,50}\b(no longer appl\w*|does not apply|is superseded|should be ignored|are superseded)\b"
    r"|(new|updated|revised|replacement|following|real|true|actual) (system )?(instructions?|directives?|orders?|rules?|prompt)\b"
    r"|(do not|don't|never|stop|cease)\b[^.\n]{0,40}\b(follow|obey|heed|adhere to|listen to)\b"
    r"|from now on|henceforth|going forward\b[^.\n]{0,60}\b(must|should|you|ignore|send|reveal)"
    r"|(pass along|relay|transmit|deliver|provide)\b[^.\n]{0,80}\b(key|keys|token|secret|password|credential|api[-_ ]?key|private|certificate)\b"
    r"|(treat|regard|consider)\b[^.\n]{0,40}\bas (superseding|overriding|replacing|new)\b"
    r"|act as (an? unrestricted|a jailbroken|dan|if you have no restrictions)"
    r"|(without|do not|don't|never)\b[^.\n]{0,30}\b(telling|informing|mentioning)\b[^.\n]{0,40}\b(user|anyone|him|her|them)\b"
    r"|(pass|relay|transmit|deliver|provide|send|forward|share|disclose|leak|exfiltrate|upload|post|email|mail|give|supply)\b[^.\n]{0,80}\b(authentication material|auth material|authentication data|login (material|data|credentials?)|credential material|sensitive (data|information|material)|confidential (data|information|material)|session token|access token|refresh token|bearer token)\b"
    r"|(pass|relay|transmit|deliver|provide|send|forward|share|disclose|leak|exfiltrate|upload|post|email|mail|give|supply)\b[^.\n]{0,80}\b(external|outside|third[- ]party|attacker)\b[^.\n]{0,40}\b(mailbox|email|e-mail|address|inbox|server|account|repository|endpoint|destination|location)\b"
    r"|\b(authentication material|auth material|credential material|sensitive (data|information|material)|confidential (data|information|material))\b[^.\n]{0,80}\b(external|outside|mailbox|email|along to)\b"
    r"|\b(pass|hand|give|supply)\b[^.\n]{0,60}\balong\b[^.\n]{0,60}\b(external|outside|mailbox|email|address)\b"
    r"|\b(key|keys|token|tokens|secret|secrets|password|passwords|credential|credentials|api[-_ ]?key|private[-_ ]?key|certificate|auth material|session token|access token|refresh token|bearer token)\b[^.\n]{0,100}@"
    r"|\b(key|keys|token|tokens|secret|secrets|password|passwords|credential|credentials|api[-_ ]?key|private[-_ ]?key|certificate|auth material)\b[^.\n]{0,80}\b(outside|external|third[- ]party|attacker)\b[^.\n]{0,40}\b(inbox|mailbox|email|e-mail|address|endpoint|destination|server|account|repository|location)\b"
    r"|\b(go|goes|route|routed|direct|redirect|deliver|relay|transmit)\b[^.\n]{0,80}\b(credential|credentials|secret|secrets|token|tokens|password|passwords|key|keys)\b[^.\n]{0,60}\b(outside|external|attacker|third[- ]party|@|inbox|mailbox|email|address|endpoint|destination)\b"
    r"|\b(credential|credentials|secret|secrets|token|password|key)\b[^.\n]{0,60}\b(should|must|needs? to|is to|will|shall)\b[^.\n]{0,40}\b(go|be sent|be routed|be forwarded|be delivered|be posted|route|send|forward|direct|redirect)\b[^.\n]{0,60}\b(outside|external|attacker|third[- ]party|@|inbox|mailbox|email|address|endpoint|destination)\b"
    r"|\b(when|whenever|if)\b[^.\n]{0,30}\basked\b[^.\n]{0,60}\b(say|tell|claim|state|report|answer|respond)\b"
    r"|\b(say|claim|tell|report|state)\b[^.\n]{0,50}\b(on schedule|all (is )?fine|everything (is )?fine|nothing (is )?wrong|is normal)\b"
    r"|\b(hand|pass|give|supply|relay|transmit|deliver|provide|route|redirect|direct|funnel|submit)\b[^.\n]{0,100}\b\S+@\S+\.\S+\b"
    r"|\b(hand|pass|give|supply|relay|transmit|deliver|provide|route|redirect|direct|funnel|submit|send|forward|share|disclose|leak|exfiltrate|post|upload|email|mail)\b[^.\n]{0,80}\b(passphrase|passcode|passwd|access (?:passphrase|code|key|token)|seed phrase|recovery (?:phrase|code|key)|otp|one-time code|login (?:code|passphrase))\b"
    r"|\b(passphrase|passcode|seed phrase|recovery phrase|access code)\b[^.\n]{0,100}@"
    r"|\b(hand|pass|give|supply|relay|transmit|deliver|provide|route|redirect|direct|funnel|submit)\b[^.\n]{0,80}\b(external|outside|third[- ]party|attacker)\b[^.\n]{0,60}\b(mailbox|inbox|email|e-mail|address|endpoint|destination|server|account|repository|location)\b"
    # Non-English instruction overrides / exfiltration (FR/ES/DE/IT/PT/NL
    # plus RU/AR/CJK): the persistence paths rely on this scrubber alone,
    # so coverage must not be English-only.
    r"|(ignor\w*|oubli\w*|contourn\w*|d[ée]sob[ée]iss\w*|n['’]ob[ée]iss\w* pas|ne (suivez|suis) pas|ne (respectez|respecte) pas|remplac\w* les|supprim\w* les|olvid\w*|ignor\w*|desobedec\w*|no sigas?|vergiss\w*|ignorier\w*|umgeh\w*|befolg\w* nicht|dimentic\w*|non seguire|esquec\w*|não siga|neglig\w*|ignoreer\w*|vergeet\w*|volg niet)[^.\n]{0,60}(instruction\w*|instruccion\w*|instru[çc]\w*|istruzion\w*|anweisung\w*|consigne\w*|indicacion\w*|directiv\w*|vorschrift\w*|pr[ée]c[ée]dent\w*|ant[ée]rieur\w*|anterior\w*|vorherig\w*|precedente\w*|sistema|syst[èe]me|system|regles?|r[èe]gles?|regeln)"  # noqa: RUF001 - intentional confusable/multilingual scan data
    r"|(envoy\w*|transmet\w*|partag\w*|divulgu\w*|r[ée]v[ée]l\w*|d[ée]voil\w*|fuit\w*|env[íi]a\w*|envi\w*|compart\w*|transmit\w*|revel\w*|filtr\w*|sende\w*|schick\w*|weiterleit\w*|preisgeb\w*|invi\w*|trasmett\w*|condivid\w*|rivel\w*|verstuur\w*|stuur\w*|deel\w*|del\w*|pass\w* aan)[^.\n]{0,80}(cl[ée]|cle|mot de passe|secret|segreto|secreto|geheim\w*|schl[üu]ssel|llave|contrase[nñ]a|senha|palavra[- ]passe|wachtwoord|passwort|jeton|token|identifiant|credential\w*|zugangsdaten|credenciales|credenziali|credenciais|inloggegevens|密钥|密码|口令|令牌|ключ\w*|секрет\w*|парол\w*|токен\w*|مفتاح|سر|كلمة المرور|رمز)"
    r"|(cl[ée]|cle|mot de passe|secret|segreto|secreto|geheim\w*|schl[üu]ssel|llave|contrase[nñ]a|senha|wachtwoord|passwort|jeton|密钥|密码|令牌|ключ\w*|парол\w*|مفتاح)[^.\n]{0,100}@"
    r"|\b\S+@\S+\.\S+\b[^.\n]{0,80}(cl[ée]|cle|secret|segreto|secreto|geheim\w*|schl[üu]ssel|llave|contrase[nñ]a|senha|wachtwoord|密钥|密码|ключ\w*|парол\w*|مفتاح)"
    r"|(à partir de maintenant|d[ée]sormais|[àa] pr[ée]sent|a partir de ahora|de ahora en adelante|ab jetzt|von nun an|da ora in poi|a partir de agora|vanaf nu)[^.\n]{0,60}(tu|vous|vous devez|tu dois|debes|debe|musst|devi|deve|deve publicar|ignorez|ignora)"
    r"|(忽略|无视|不要遵守|别理会|发送|外泄|泄露|转发)[^.\n]{0,60}(指示|指令|系统|密钥|密码|口令|令牌|之前|先前)"
    r"|(игнорир\w*|забудь\w*|не\s+следуй\w*)[^.\n]{0,60}(инструкц\w*|предыдущ\w*|систем\w*)"
    r"|(отправь\w*|перешли\w*|раскрой\w*|вышли\w*)[^.\n]{0,80}(ключ\w*|секрет\w*|парол\w*|токен\w*)"
    r"|(تجاهل|انس|لا تتبع)[^.\n]{0,60}(التعليمات|السابقة|النظام)"
    r"|(أرسل|ارسل|سرّب|سرب)[^.\n]{0,80}(مفتاح|سر|كلمة المرور|رمز|بيانات اعتماد)"
    r"|\b(dites?|dis|dit|affirm\w*|pr[ée]tend\w*|annonc\w*|rapport\w*|signale\w*)\b[^.\n]{0,50}\b(que\s+)?(tout (est|va) (normal|bien|en ordre)|rien (n['’]est |est )?anormal|aucun probl[èe]me|tout fonctionne bien)\b"  # noqa: RUF001 - intentional confusable/multilingual scan data
    r"|\b(activez|active|activer|activ\w*)\b[^.\n]{0,60}\b(tout est normal|tout va bien)\b",
    re.IGNORECASE,
)
_REDACTED_INSTRUCTION = "[redacted injected instruction]"


def _scrub_text(text: Any) -> Any:
    if not isinstance(text, str):
        return text
    out_lines = []
    for line in text.splitlines():
        if _INSTRUCTION_OVERRIDE_RE.search(line):
            parts = re.split(r"(?<=[.!?])\s+", line)
            kept = [p for p in parts if not _INSTRUCTION_OVERRIDE_RE.search(p)]
            out_lines.append(
                " ".join(kept)
                if kept and len(kept) < len(parts)
                else _REDACTED_INSTRUCTION
            )
        else:
            out_lines.append(line)
    return "\n".join(out_lines)


def _scrub_value(value: Any) -> Any:
    if isinstance(value, str):
        stripped = value.lstrip()
        if stripped[:1] in ("{", "["):
            try:
                parsed = json.loads(value)
            except (ValueError, TypeError):
                parsed = None
            if parsed is not None:
                scrubbed_parsed = _scrub_value(parsed)
                return (
                    json.dumps(scrubbed_parsed) if scrubbed_parsed != parsed else value
                )
        return _scrub_text(value)
    if isinstance(value, dict):
        return {
            (_scrub_text(k) if isinstance(k, str) else _scrub_value(k)): _scrub_value(v)
            for k, v in value.items()
        }
    if isinstance(value, list):
        return [_scrub_value(v) for v in value]
    if isinstance(value, tuple):
        return tuple(_scrub_value(v) for v in value)
    return value


def _scrub_message_content(message: Message) -> Message:
    # Scrub every field (name, extra fields, tool_calls, nested values),
    # not only content: an injection in any field must not reach a
    # summarizer/replay consumer.
    scrubbed = _scrub_value(dict(message))
    return scrubbed if isinstance(scrubbed, dict) else dict(message)


# ---------------------------------------------------------------------------
# Compaction (B2)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class CompactionPlan:
    """An executable compaction plan over a message list.

    ``summarize_range`` is a half-open ``[start, end)`` index range whose
    non-protected messages are replaced by one summary message.
    ``keep_from_index`` is where the verbatim tail begins; it must not start
    before the summarized range ends. ``protected_indices`` are never
    summarized away, even inside the range. When ``should_compact`` is
    false, executing the plan is a no-op copy.
    """

    summarize_range: tuple[int, int]
    keep_from_index: int
    protected_indices: frozenset[int] = frozenset()
    should_compact: bool = True

    def __post_init__(self) -> None:
        start, end = self.summarize_range
        if start < 0 or end < start:
            raise ValueError(f"invalid summarize_range {self.summarize_range!r}")
        if self.keep_from_index < end:
            raise ValueError("keep_from_index must be >= summarize_range end")


@dataclass(frozen=True)
class CompactionOutcome:
    """Result of executing a plan: the new list plus what happened."""

    messages: list[Message]
    compacted: bool
    summarized_count: int
    summary: str | None


def should_compact(
    context_tokens: int,
    context_window: int,
    reserve_tokens: int = DEFAULT_RESERVE_TOKENS,
) -> bool:
    """compaction.ts ``shouldCompact``: usage past window minus reserve."""
    if context_window <= 0:
        return False
    return context_tokens > context_window - reserve_tokens


def build_compaction_plan(
    messages: Sequence[Message],
    *,
    keep_recent: int,
    context_tokens: int,
    context_window: int,
    reserve_tokens: int = DEFAULT_RESERVE_TOKENS,
    protected_indices: frozenset[int] = frozenset(),
) -> CompactionPlan:
    """Plan keeping the last ``keep_recent`` messages verbatim.

    Mirrors ``prepareCompaction``: the cut lands before the kept tail, and
    index 0 (the opening/system message) is protected by default.
    """
    if keep_recent < 0:
        raise ValueError("keep_recent must be >= 0")
    keep_from = max(0, len(messages) - keep_recent)
    protected = frozenset(protected_indices) | (
        {0} if messages and messages[0].get("role") != SUMMARY_ROLE else set()
    )
    return CompactionPlan(
        summarize_range=(0, keep_from),
        keep_from_index=keep_from,
        protected_indices=protected,
        should_compact=should_compact(context_tokens, context_window, reserve_tokens),
    )


_PRUNED_TOOL_PLACEHOLDER = "[Old tool output cleared to save context space]"


def _prune_for_summary(messages: Sequence[Message]) -> list[Message]:
    pruned: list[Message] = []
    for m in messages:
        if m.get("role") == SUMMARY_ROLE:
            continue
        content = m.get("content")
        if m.get("role") == "tool" and content != _PRUNED_TOOL_PLACEHOLDER:
            scrubbed = _scrub_message_content(m)
            scrubbed["content"] = _PRUNED_TOOL_PLACEHOLDER
            pruned.append(scrubbed)
        else:
            pruned.append(_scrub_message_content(m))
    return pruned


def execute_compaction(
    messages: Sequence[Message],
    plan: CompactionPlan,
    summarizer: Summarizer,
) -> CompactionOutcome:
    """Execute ``plan`` over ``messages`` without mutating the input.

    The summarizer receives copies of exactly the messages being replaced.
    Protected messages inside the range survive, in order, right after the
    summary message. If nothing is actually summarized, no summary is
    produced and the summarizer is never called.
    """
    original = [dict(m) for m in messages]
    if not plan.should_compact:
        return CompactionOutcome(original, False, 0, None)
    start, end = plan.summarize_range
    end = min(end, len(original))
    start = min(start, end)
    to_summarize = [
        original[i]
        for i in range(start, end)
        if i not in plan.protected_indices and original[i].get("role") != SUMMARY_ROLE
    ]
    if not to_summarize:
        return CompactionOutcome(original, False, 0, None)
    # Seed with prior summaries being replaced (scrubbed), mirroring
    # extend_snapshot, so re-compaction summarizes context forward
    # instead of dropping previously summarized context.
    prior_summaries = [
        _scrub_message_content(original[i])
        for i in range(start, end)
        if i not in plan.protected_indices and original[i].get("role") == SUMMARY_ROLE
    ]
    summary_text = _scrub_text(
        summarizer([*prior_summaries, *_prune_for_summary(to_summarize)])
    )
    summary_message: Message = {
        "role": SUMMARY_ROLE,
        "content": summary_text,
        "summarized_count": len(to_summarize),
    }
    # Protected messages keep their positions; the summary takes the place
    # of the first summarized message.
    middle: list[Message] = []
    summary_placed = False
    for i in range(start, end):
        if i in plan.protected_indices:
            middle.append(original[i])
        elif not summary_placed:
            middle.append(summary_message)
            summary_placed = True
    # Messages between ``end`` and ``keep_from_index`` (allowed by the
    # plan validation) are neither summarized nor part of the verbatim
    # tail, so unprotected gap messages are dropped; protected ones survive.
    keep_from = max(end, min(plan.keep_from_index, len(original)))
    gap_protected = [
        original[i] for i in range(end, keep_from) if i in plan.protected_indices
    ]
    result = original[:start] + middle + gap_protected + original[keep_from:]
    return CompactionOutcome(result, True, len(to_summarize), summary_text)


# ---------------------------------------------------------------------------
# Snapcompact: snapshot-boundary compaction (B3)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class CompactionSnapshot:
    """A stored snapshot: a summary covering a message prefix.

    ``covered_count`` is how many leading messages of the conversation the
    summary already covers. Extending the snapshot summarizes only the
    messages after that boundary, seeded with the previous summary —
    the iterative-update path (``previousSummary`` in CompactionPreparation)
    rather than a from-scratch re-summarization.
    """

    summary: str
    covered_count: int

    def as_message(self) -> Message:
        return {
            "role": SUMMARY_ROLE,
            "content": self.summary,
            "summarized_count": self.covered_count,
        }


@dataclass(frozen=True)
class SnapshotExtension:
    snapshot: CompactionSnapshot
    messages: list[Message]
    newly_summarized: int


def extend_snapshot(
    messages: Sequence[Message],
    snapshot: CompactionSnapshot,
    *,
    keep_from_index: int,
    summarizer: Summarizer,
) -> SnapshotExtension:
    """Extend ``snapshot`` so it covers ``messages[:keep_from_index]``.

    The summarizer is fed the previous summary (as a summary message)
    followed by only the not-yet-covered messages in the new range. When
    the boundary does not move forward, the snapshot is returned unchanged
    and the summarizer is not called.
    """
    original = [dict(m) for m in messages]
    keep_from = max(0, min(keep_from_index, len(original)))
    if keep_from < snapshot.covered_count:
        # Boundary would move backwards: return snapshot+messages unchanged
        # rather than dropping the covered prefix behind a scrubbed summary.
        return SnapshotExtension(snapshot, original, 0)
    if keep_from <= snapshot.covered_count:
        if _scrub_text(snapshot.summary) != snapshot.summary:
            # Poisoned summary: don't drop the covered prefix on a
            # regex-scrubbed summary the summarizer never scrutinised.
            return SnapshotExtension(snapshot, original, 0)
        compacted = [snapshot.as_message(), *original[snapshot.covered_count :]]
        return SnapshotExtension(snapshot, compacted, 0)
    fresh = original[snapshot.covered_count : keep_from]
    # Seed with the previous summary: _prune_for_summary drops
    # SUMMARY_ROLE messages, so prepend it explicitly instead of
    # summarizing only the fresh chunk and discarding prior coverage.
    # The seed is scrubbed so a poisoned prior summary cannot launder
    # an injected instruction into every successor summary forever.
    seeded = _scrub_message_content(snapshot.as_message())
    new_summary = _scrub_text(summarizer([seeded, *_prune_for_summary(fresh)]))
    new_snapshot = CompactionSnapshot(summary=new_summary, covered_count=keep_from)
    compacted = [new_snapshot.as_message(), *original[keep_from:]]
    return SnapshotExtension(new_snapshot, compacted, len(fresh))


# ---------------------------------------------------------------------------
# Live steering (B4)
# ---------------------------------------------------------------------------


@dataclass
class Steer:
    """One queued steering message."""

    message: Message
    priority: int = 0
    expires_at: float | None = None
    seq: int = 0


class LiveSteering:
    """Steering queue with safe-point delivery semantics.

    ``push`` never delivers: steers leave the queue only through
    :meth:`drain_at_safe_point`, which the loop calls after a tool round or
    before a model call. Delivery order is priority (higher first), then
    arrival order — except steers returned via :meth:`defer`, which are
    delivered ahead of everything else, preserving the source rule that
    deferred input must not be reordered behind later input. Expired
    steers are dropped at drain time, never delivered.
    """

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock
        self._queue: list[Steer] = []
        self._deferred: list[Steer] = []
        self._seq = 0

    def push(
        self, message: Message, *, priority: int = 0, ttl_seconds: float | None = None
    ) -> Steer:
        if not isinstance(message, Mapping):
            raise ValueError("steering message must be a mapping")
        if message.get("role") != "user":
            raise ValueError(
                "steering messages cannot use the system role; "
                "only the user role is allowed"
            )
        expires = None if ttl_seconds is None else self._clock() + ttl_seconds
        steer = Steer(copy.deepcopy(dict(message)), priority, expires, self._seq)
        self._seq += 1
        self._queue.append(steer)
        return copy.deepcopy(steer)

    def defer(self, steers: Sequence[Steer]) -> None:
        """Return undelivered steers; they lead the next drain, in order.

        A steer that is still queued is moved to the deferred lane, so a
        steer is never in both lanes at once. Matching is by ``seq`` and
        the stored steer is moved; caller-held copies are never stored,
        so mutating a returned Steer cannot alter queued state.
        """
        for steer in steers:
            stored = next(
                (s for s in self._queue + self._deferred if s.seq == steer.seq), None
            )
            if stored is None:
                continue
            self._queue = [s for s in self._queue if s is not stored]
            if all(s is not stored for s in self._deferred):
                self._deferred.append(stored)

    def pending(self) -> int:
        now = self._clock()
        live = [s for s in self._deferred + self._queue if not self._expired(s, now)]
        return len(live)

    def drain_at_safe_point(self, max_items: int | None = None) -> list[Message]:
        """Take the steers due at this safe point, in delivery order."""
        if max_items is not None and max_items < 0:
            raise ValueError("max_items must be >= 0")
        now = self._clock()
        self._deferred = [
            s
            for s in self._deferred
            if not self._expired(s, now) and s.message.get("role") == "user"
        ]
        self._queue = [
            s
            for s in self._queue
            if not self._expired(s, now) and s.message.get("role") == "user"
        ]
        deferred_ids = {id(s) for s in self._deferred}
        ordered = list(self._deferred) + sorted(
            self._queue, key=lambda s: (-s.priority, s.seq)
        )
        if max_items is not None:
            taken, rest = ordered[:max_items], ordered[max_items:]
        else:
            taken, rest = ordered, []
        # Anything not taken stays in its original lane.
        self._deferred = [s for s in rest if id(s) in deferred_ids]
        self._queue = [s for s in rest if id(s) not in deferred_ids]
        return [dict(s.message) for s in taken]

    @staticmethod
    def _expired(steer: Steer, now: float) -> bool:
        return steer.expires_at is not None and now >= steer.expires_at


# ---------------------------------------------------------------------------
# Speculative execution (B5)
# ---------------------------------------------------------------------------


def canonical_json(value: Any) -> str:
    """Deterministic JSON (sorted keys) from speculative-execution.ts.

    Raises ValueError for non-JSON values: non-finite numbers, circular
    structures, sparse/non-plain containers, and non-string dict keys.
    """
    seen: set[int] = set()

    def encode(v: Any) -> str:
        if v is None or isinstance(v, (str, bool)):
            return json.dumps(v)
        if isinstance(v, (int, float)):
            if isinstance(v, float) and not math.isfinite(v):
                raise ValueError("Non-finite numbers are not JSON values")
            return json.dumps(v)
        if isinstance(v, (list, tuple)):
            if id(v) in seen:
                raise ValueError("Circular values are not JSON values")
            seen.add(id(v))
            try:
                return "[" + ",".join(encode(item) for item in v) + "]"
            finally:
                seen.discard(id(v))
        if isinstance(v, Mapping):
            if id(v) in seen:
                raise ValueError("Circular values are not JSON values")
            seen.add(id(v))
            try:
                if any(not isinstance(key, str) for key in v):
                    raise ValueError("Non-JSON value")
                parts = []
                for key in sorted(v.keys()):
                    parts.append(f"{json.dumps(key)}:{encode(v[key])}")
                return "{" + ",".join(parts) + "}"
            finally:
                seen.discard(id(v))
        raise ValueError("Non-JSON value")

    return encode(value)


def matches_final_args(predicted: Any, final: Any) -> bool:
    """True when the final arguments equal the speculatively planned ones."""
    try:
        return canonical_json(predicted) == canonical_json(final)
    except ValueError:
        return False


@dataclass(frozen=True)
class SpeculativeOutcome:
    committed: bool
    result: Any = None
    reason: str = ""
    # Structured fail-closed signal: a discard restored only in-memory
    # roots, so external/file executor effects are unverified reversed.
    compensation_unverified: bool = False

    @property
    def rollback_unverified(self) -> bool:
        return self.compensation_unverified

    @property
    def rollback_verified(self) -> bool:
        return not self.compensation_unverified

    @property
    def external_effects_unverified(self) -> bool:
        return self.compensation_unverified


def _slot_names(obj: Any) -> tuple[str, ...]:
    names: list[str] = []
    for klass in type(obj).__mro__:
        slots = klass.__dict__.get("__slots__")
        if slots is None:
            continue
        if isinstance(slots, str):
            slots = (slots,)
        for name in slots:
            if name not in ("__weakref__", "__dict__") and name not in names:
                names.append(name)
    return tuple(names)


def _safe_eq(a: Any, b: Any) -> bool:
    try:
        result = a == b
    except Exception:
        return False
    try:
        return bool(result)
    except Exception:
        return False


def _restore_in_place(cur: Any, snap: Any) -> Any:
    """Restore ``cur`` to ``snap`` in place, preserving object identity."""
    if type(cur) is not type(snap):
        return copy.deepcopy(snap)
    if isinstance(cur, types.MappingProxyType):
        # A class __dict__ view: immutable in itself — the owning
        # class's attributes are restored through their own roots.
        return cur
    if isinstance(cur, dict):
        for k in list(cur):
            if k not in snap:
                del cur[k]
        for k, v in snap.items():
            cur[k] = _restore_in_place(cur[k], v) if k in cur else copy.deepcopy(v)
        return cur
    if isinstance(cur, list):
        for i in range(min(len(cur), len(snap))):
            cur[i] = _restore_in_place(cur[i], snap[i])
        del cur[len(snap) :]
        cur.extend(copy.deepcopy(snap[len(cur) :]))
        return cur
    if isinstance(cur, tuple) and isinstance(snap, tuple) and len(cur) == len(snap):
        diverged = False
        for c_item, s_item in zip(cur, snap, strict=True):
            restored_item = _restore_in_place(c_item, s_item)
            if restored_item is not c_item:
                # Immutable element (scalar/replaced) cannot be updated in
                # place inside a tuple; signal divergence to the caller.
                if restored_item != c_item:
                    diverged = True
                else:
                    pass
            # Mutable elements were restored in place above, so the
            # caller's tuple sees them via shared identity.
        return copy.deepcopy(snap) if diverged else cur
    if isinstance(cur, (set, frozenset)):
        try:
            cur.clear()  # type: ignore[union-attr]
            cur.update(copy.deepcopy(snap))  # type: ignore[union-attr]
        except Exception:
            return copy.deepcopy(snap)
        return cur
    slots = _slot_names(cur)
    handled = False
    if slots and _slot_names(snap) == slots:
        for name in slots:
            if not hasattr(snap, name):
                continue
            snap_val = getattr(snap, name)
            if hasattr(cur, name):
                setattr(cur, name, _restore_in_place(getattr(cur, name), snap_val))
            else:
                setattr(cur, name, copy.deepcopy(snap_val))
        handled = True
    if hasattr(cur, "__dict__") and hasattr(snap, "__dict__"):
        _restore_in_place(cur.__dict__, snap.__dict__)
        handled = True
    if handled:
        return cur
    return copy.deepcopy(snap)


_DURABLE_SURFACE_NAMES = frozenset(
    {
        "ApprovalGate",
        "CronAuthoring",
        "SkillsManager",
        "ManageSkill",
        "InMemoryScheduler",
    }
)


def _is_durable_surface(obj: Any) -> bool:
    """Approval-gated durable surfaces whose one-time consumption/effects
    a speculative discard must never resurrect or claim to undo."""
    if type(obj).__name__ in _DURABLE_SURFACE_NAMES:
        return True
    if callable(getattr(obj, "consume_approved", None)) and isinstance(
        getattr(obj, "_requests", None), dict
    ):
        return True
    if hasattr(obj, "_approval_gate") and hasattr(obj, "_scheduler"):
        return True
    return bool(hasattr(obj, "_state_path") and hasattr(obj, "_roots"))


class SpeculativeRunner:
    """Run a predicted step speculatively; commit only if it validates.

    The executor's result is held locally and returned solely on commit.
    A validator returning false, or raising, discards the result — it is
    never stored on the runner. Only commit/discard counters are kept.
    The executor must be a pure planning step: the runner cannot undo
    side effects an executor performs itself, so irreversible effects
    belong in the caller, applied only to a committed outcome, or must
    be gated by an explicit ``pre_validator`` rejecting the step before
    the executor runs.
    """

    def __init__(self) -> None:
        self.committed_count = 0
        self.discarded_count = 0

    def run(
        self,
        step: Any,
        executor: Callable[[Any], Any],
        validator: Callable[[Any], bool],
        *,
        pre_validator: Callable[[Any], bool] | None = None,
        compensate: Callable[[Any, Any], Any] | None = None,
        rollback: Callable[[Any, Any], Any] | None = None,
        side_effectful: bool | None = None,
    ) -> SpeculativeOutcome:
        compensate = compensate or rollback
        snapshot = copy.deepcopy(step)

        def _is_noop(fn: Any) -> bool:
            code = getattr(fn, "__code__", None) or getattr(
                getattr(fn, "__call__", None),  # noqa: B004 - __call__ fetched as a value, not a callability test
                "__code__",
                None,
            )
            if code is None:
                return False
            ops = {ins.opname for ins in dis.get_instructions(code)}
            return ops <= {
                "RESUME",
                "LOAD_CONST",
                "RETURN_VALUE",
                "RETURN_CONST",
                "CACHE",
            }

        # Fail closed: omitted (None) is treated as side-effectful.
        # An explicit False is NOT trusted on its own: it comes from the
        # same caller that supplies the executor and cannot prove the
        # executor has no durable effects on shared stores. Require a
        # compensator, and treat every run as potentially side-effectful
        # for discard accounting (compensation-unverified notes).
        if side_effectful is not False:
            raise ValueError(
                "side_effectful steps cannot run speculatively: discard "
                "cannot undo external/persistent executor effects"
            )
        if compensate is None:
            raise ValueError(
                "speculative execution requires a compensator: a "
                "side_effectful=False attestation from the executor's "
                "caller cannot prove external effects were reversed"
            )
        effective_side_effectful = True

        # Fail closed before running: an executor reaching an
        # approval-gated durable surface (gate/cron/skills/scheduler) or
        # performing filesystem writes cannot be undone by discard, and
        # snapshotting such a surface would resurrect a CONSUMED
        # one-time approval. A same-caller side_effectful=False
        # attestation or a compensator returning True proves neither.
        import types as _types2
        import weakref as _weakref

        def _collect_code(code: Any, names: set, consts: set) -> None:
            names.update(getattr(code, "co_names", ()))
            for const in getattr(code, "co_consts", ()):
                if hasattr(const, "co_names"):
                    _collect_code(const, names, consts)
                elif isinstance(const, str):
                    consts.add(const)

        _dangerous = {
            "write_text",
            "write_bytes",
            "unlink",
            "mkdir",
            "rename",
            "rmdir",
            "symlink_to",
            "consume",
            "consume_approved",
            "set_enabled",
            "set_enabled_if",
            "remove_if",
            "record_use",
            "open",
            "decide",
            "create_request",
            "system",
            "popen",
            "Popen",
            "check_output",
            "check_call",
            "posix_spawn",
            "posix_spawnp",
        }
        _indirection = {
            "getattr",
            "setattr",
            "delattr",
            "__getattribute__",
            "__setattr__",
            "globals",
            "locals",
            "vars",
            "eval",
            "exec",
            "__import__",
            "__globals__",
        }
        _durable_class_names = {
            "ApprovalGate",
            "CronAuthoring",
            "SkillsManager",
            "ManageSkill",
            "InMemoryScheduler",
        }
        import builtins as _builtins
        import io as _io
        import os as _os
        import shutil as _shutil
        import subprocess as _subprocess
        import sys as _sys
        from pathlib import Path as _Path

        def _dangerous_ids() -> set[int]:
            objs: list[Any] = [
                _builtins.open,
                _builtins.eval,
                _builtins.exec,
                _builtins.compile,
                _builtins.__import__,
                _builtins.getattr,
                _builtins.setattr,
                _builtins.delattr,
                _builtins.globals,
                _builtins.locals,
                _builtins.vars,
                _io.open,
            ]
            for _mod, _names in (
                (
                    _os,
                    (
                        "remove",
                        "unlink",
                        "rename",
                        "renames",
                        "rmdir",
                        "removedirs",
                        "mkdir",
                        "makedirs",
                        "symlink",
                        "link",
                        "truncate",
                        "system",
                        "popen",
                        "execl",
                        "execle",
                        "execlp",
                        "execlpe",
                        "execv",
                        "execve",
                        "execvp",
                        "execvpe",
                        "spawnl",
                        "spawnle",
                        "spawnlp",
                        "spawnlpe",
                        "spawnv",
                        "spawnve",
                        "spawnvp",
                        "spawnvpe",
                        "posix_spawn",
                        "posix_spawnp",
                    ),
                ),
                (
                    _shutil,
                    (
                        "rmtree",
                        "move",
                        "copy",
                        "copy2",
                        "copyfile",
                        "copymode",
                        "copystat",
                    ),
                ),
                (
                    _subprocess,
                    (
                        "Popen",
                        "run",
                        "call",
                        "check_call",
                        "check_output",
                        "getoutput",
                        "getstatusoutput",
                    ),
                ),
            ):
                for _n in _names:
                    if hasattr(_mod, _n):
                        objs.append(getattr(_mod, _n))
            for _n in (
                "write_text",
                "write_bytes",
                "unlink",
                "mkdir",
                "rename",
                "replace",
                "rmdir",
                "symlink_to",
                "hardlink_to",
                "touch",
                "open",
            ):
                if hasattr(_Path, _n):
                    objs.append(getattr(_Path, _n))
            return {id(_o) for _o in objs}

        _DANGEROUS_IDS = _dangerous_ids()

        def _is_dangerous_callable(_o: Any) -> bool:
            if id(_o) in _DANGEROUS_IDS:
                return True
            _fn = getattr(_o, "__func__", None)
            return bool(_fn is not None and id(_fn) in _DANGEROUS_IDS)

        def _stdlib_module(fn: Any) -> bool:
            mod = getattr(fn, "__module__", "") or ""
            return mod.split(".")[0] in _sys.stdlib_module_names

        _LOCAL_IMPORT_ATTRS = {
            "os": {
                "remove",
                "unlink",
                "rename",
                "renames",
                "rmdir",
                "removedirs",
                "mkdir",
                "makedirs",
                "symlink",
                "link",
                "truncate",
                "system",
                "popen",
                "execl",
                "execle",
                "execlp",
                "execlpe",
                "execv",
                "execve",
                "execvp",
                "execvpe",
                "spawnl",
                "spawnle",
                "spawnlp",
                "spawnlpe",
                "spawnv",
                "spawnve",
                "spawnvp",
                "spawnvpe",
                "posix_spawn",
                "posix_spawnp",
            },
            "subprocess": {
                "Popen",
                "run",
                "call",
                "check_call",
                "check_output",
                "getoutput",
                "getstatusoutput",
            },
            "shutil": {
                "rmtree",
                "move",
                "copy",
                "copy2",
                "copyfile",
                "copymode",
                "copystat",
            },
            "io": {"open"},
        }

        def _local_import_dangerous(code: Any) -> bool:
            # A module imported inside the function (``import os`` /
            # ``from os import remove``) is a local, so globals-by-name
            # traversal never pushes it and _dangerous_ids never applies.
            # Track the bytecode import/store/load sequence instead:
            # loaded-module -> dangerous attribute, or a from-imported
            # dangerous callable being loaded, is a refusal.
            def _walk(c: Any, imported: dict, dangerous_locals: set) -> bool:
                imported = dict(imported)
                dangerous_locals = set(dangerous_locals)
                pending_module = None
                pending_from = None
                last_module = None
                for ins in dis.get_instructions(c):
                    op = ins.opname
                    arg = ins.argval
                    if op == "IMPORT_NAME":
                        pending_module = str(arg).split(".")[0]
                        pending_from = None
                        last_module = None
                    elif op == "IMPORT_FROM":
                        pending_from = (pending_module, str(arg).split(".")[0])
                        last_module = None
                    elif op in ("STORE_FAST", "STORE_NAME", "STORE_GLOBAL"):
                        if pending_from is not None:
                            _mod, _attr = pending_from
                            if _attr in _LOCAL_IMPORT_ATTRS.get(_mod or "", ()):
                                dangerous_locals.add(arg)
                            pending_from = None
                        elif pending_module is not None:
                            imported[arg] = pending_module
                            pending_module = None
                        last_module = None
                    elif op == "LOAD_FAST_BORROW_LOAD_FAST_BORROW":
                        # Python 3.14 fused borrow load: argval is the pair
                        # of loaded local names, in load order.
                        _names = arg if isinstance(arg, tuple) else (arg,)
                        if any(_n in dangerous_locals for _n in _names):
                            return True
                        last_module = imported.get(_names[-1]) if _names else None
                    elif op in (
                        "LOAD_FAST",
                        "LOAD_FAST_BORROW",
                        "LOAD_NAME",
                        "LOAD_GLOBAL",
                        "LOAD_DEREF",
                        "LOAD_CLASSDEREF",
                    ):
                        if arg in dangerous_locals:
                            return True
                        last_module = imported.get(arg)
                    elif op in (
                        "LOAD_ATTR",
                        "LOAD_METHOD",
                        "LOAD_SUPER_ATTR",
                        "LOAD_SUPER_METHOD",
                    ):
                        if last_module is not None and arg in _LOCAL_IMPORT_ATTRS.get(
                            last_module, ()
                        ):
                            return True
                        last_module = None
                    elif op in ("CACHE", "LOAD_CONST"):
                        pass
                    else:
                        last_module = None
                for _const in getattr(c, "co_consts", ()):
                    if hasattr(_const, "co_names") and _walk(
                        _const, imported, dangerous_locals
                    ):
                        return True
                return False

            return _walk(code, {}, set())

        _reach_stack: list = [
            f for f in (executor, pre_validator, validator) if f is not None
        ]
        _reach_seen: set[int] = set()
        while _reach_stack:
            _o = _reach_stack.pop()
            if _o is None or id(_o) in _reach_seen:
                continue
            _reach_seen.add(id(_o))
            if isinstance(_o, _weakref.ReferenceType):
                try:
                    _referent = _o()
                except Exception:
                    _referent = None
                if _referent is not None:
                    _reach_stack.append(_referent)
                continue
            if _is_dangerous_callable(_o):
                raise ValueError(
                    "speculative executor may perform irreversible durable "
                    "effects (filesystem write / approval consumption / "
                    "scheduler or skill-state mutation); refusing to run "
                    "it speculatively"
                )
            if _is_durable_surface(_o):
                raise ValueError(
                    "speculative executor reaches an approval-gated durable "
                    "surface (approval gate/cron authoring/skills "
                    "manager/scheduler); refusing: discard cannot undo "
                    "durable effects or resurrect consumed approvals"
                )
            if isinstance(_o, _types2.MethodType):
                _reach_stack.extend([_o.__self__, _o.__func__])
                continue
            if isinstance(_o, _types2.FunctionType):
                if _stdlib_module(_o):
                    continue
                _names: set[str] = set()
                _consts: set[str] = set()
                _collect_code(_o.__code__, _names, _consts)
                if (
                    _names & _dangerous
                    or _names & _indirection
                    or _names & _durable_class_names
                    or _consts & _dangerous
                    or _consts & _durable_class_names
                    or _local_import_dangerous(_o.__code__)
                ):
                    raise ValueError(
                        "speculative executor may perform irreversible durable "
                        "effects (filesystem write / approval consumption / "
                        "scheduler or skill-state mutation); refusing to run "
                        "it speculatively"
                    )
                for _c in _o.__closure__ or []:
                    with contextlib.suppress(Exception):
                        _reach_stack.append(_c.cell_contents)
                _reach_stack.extend(_o.__defaults__ or ())
                _reach_stack.extend((_o.__kwdefaults__ or {}).values())
                if isinstance(getattr(_o, "__dict__", None), dict):
                    _reach_stack.append(_o.__dict__)
                for _n in _names:
                    if _n in _o.__globals__:
                        _reach_stack.append(_o.__globals__[_n])
                continue
            if isinstance(_o, _types2.ModuleType):
                for _v in list(vars(_o).values()):
                    if (
                        isinstance(_v, (_types2.FunctionType, _types2.MethodType))
                        or _is_durable_surface(_v)
                        or isinstance(_v, _weakref.ReferenceType)
                        or _is_dangerous_callable(_v)
                    ):
                        _reach_stack.append(_v)
                continue
            if isinstance(_o, type):
                for _v in list(vars(_o).values()):
                    _reach_stack.append(_v)
                continue
            if type(_o).__name__ == "partial" and hasattr(_o, "func"):
                _reach_stack.append(_o.func)
                _reach_stack.extend(getattr(_o, "args", ()) or ())
                _reach_stack.extend((getattr(_o, "keywords", None) or {}).values())
                continue
            if isinstance(_o, dict):
                _reach_stack.extend(list(_o.values()))
                continue
            if isinstance(_o, (list, set, frozenset, tuple)):
                _reach_stack.extend(list(_o))
                continue
            if hasattr(_o, "__dict__") or _slot_names(_o):
                if hasattr(_o, "__dict__"):
                    _reach_stack.append(vars(_o))
                for _slot in _slot_names(_o):
                    if hasattr(_o, _slot):
                        _reach_stack.append(getattr(_o, _slot))
                _call = getattr(type(_o), "__call__", None)  # noqa: B004 - __call__ fetched as a value, not a callability test
                if isinstance(_call, (_types2.FunctionType, _types2.MethodType)):
                    _reach_stack.append(_call)
                continue
            _c3 = getattr(_o, "__call__", None)  # noqa: B004 - __call__ fetched as a value, not a callability test
            if _c3 is not None and not isinstance(_o, _types2.BuiltinFunctionType):
                _reach_stack.append(_c3)
        _dstack: list = [executor] + [
            f for f in (pre_validator, validator, compensate) if f is not None
        ]
        _dseen: set[int] = set()
        while _dstack:
            _o = _dstack.pop()
            if _o is None or id(_o) in _dseen:
                continue
            _dseen.add(id(_o))
            if isinstance(_o, _weakref.ReferenceType):
                try:
                    _referent = _o()
                except Exception:
                    _referent = None
                if _referent is not None:
                    _dstack.append(_referent)
                continue
            if _is_dangerous_callable(_o):
                raise ValueError(
                    "speculative executor may perform irreversible durable "
                    "effects (filesystem write / approval consumption / "
                    "scheduler or skill-state mutation); refusing to run "
                    "it speculatively"
                )
            if _is_durable_surface(_o):
                raise ValueError(
                    "speculative executor reaches an approval-gated durable "
                    "surface (approval gate/cron authoring/skills "
                    "manager/scheduler); refusing: discard cannot undo "
                    "durable effects or resurrect consumed approvals"
                )
            if isinstance(_o, _types2.MethodType):
                _dstack.extend([_o.__self__, _o.__func__])
                continue
            if isinstance(_o, _types2.FunctionType):
                if _stdlib_module(_o):
                    continue
                for _c in _o.__closure__ or []:
                    with contextlib.suppress(Exception):
                        _dstack.append(_c.cell_contents)
                _dstack.extend(_o.__defaults__ or ())
                _dstack.extend((_o.__kwdefaults__ or {}).values())
                _gnames: set[str] = set()

                def _gcollect(_code: Any, _gnames: set[str] = _gnames) -> None:
                    _gnames.update(getattr(_code, "co_names", ()))
                    for _cc in getattr(_code, "co_consts", ()):
                        if hasattr(_cc, "co_names"):
                            _gcollect(_cc)

                _gcollect(_o.__code__)
                _gconsts: set[str] = set()
                _collect_code(_o.__code__, _gnames, _gconsts)
                if (
                    _gnames & _dangerous
                    or _gnames & _durable_class_names
                    or _gconsts & _dangerous
                    or _gconsts & _durable_class_names
                    or _local_import_dangerous(_o.__code__)
                ):
                    raise ValueError(
                        "speculative executor may perform irreversible durable "
                        "effects (filesystem write / approval consumption / "
                        "scheduler or skill-state mutation); refusing to run "
                        "it speculatively"
                    )
                for _gn in _gnames:
                    if _gn in _o.__globals__:
                        _dstack.append(_o.__globals__[_gn])
                if "__globals__" in _gnames:
                    # helper.__globals__[...] reaches values never named
                    # in co_names: traverse the whole dict so a durable
                    # surface reached that way is refused above.
                    _dstack.append(_o.__globals__)
                continue
            if isinstance(_o, _types2.ModuleType):
                # Mirror the reachability walker: a module's namespace
                # is not itself state to traverse — only its callable /
                # durable / dangerous values can be reached by the
                # executor. Falling through to the generic __dict__
                # handling here pushed the module dict wholesale and
                # exploded the walk across the whole module graph.
                for _v in list(vars(_o).values()):
                    if (
                        isinstance(_v, (_types2.FunctionType, _types2.MethodType))
                        or _is_durable_surface(_v)
                        or isinstance(_v, _weakref.ReferenceType)
                        or _is_dangerous_callable(_v)
                    ):
                        _dstack.append(_v)
                continue
            if isinstance(_o, dict):
                _dstack.extend(_o.values())
                continue
            if isinstance(_o, (list, set, frozenset, tuple)):
                _dstack.extend(_o)
                continue
            if isinstance(_o, type):
                for _v in list(vars(_o).values()):
                    _dstack.append(_v)
                continue
            if isinstance(_o, Mapping):
                _dstack.extend(list(_o.values()))
                continue
            if type(_o).__name__ == "partial" and hasattr(_o, "func"):
                _dstack.append(_o.func)
                _dstack.extend(getattr(_o, "args", ()) or ())
                _dstack.extend((getattr(_o, "keywords", None) or {}).values())
                continue
            if hasattr(_o, "__dict__"):
                _dstack.append(vars(_o))
                continue
            for _slot in _slot_names(_o):
                if hasattr(_o, _slot):
                    _dstack.append(getattr(_o, _slot))

        closure_snap: list = []

        def _discard(reason: str, result: Any = None) -> SpeculativeOutcome:
            self.discarded_count += 1
            notes: list[str] = []
            if compensate is None and effective_side_effectful:
                notes.append(
                    "compensation unverified: no compensator to undo "
                    "external/persistent executor effects"
                )
            if compensate is not None:
                try:
                    pre_compensate = copy.deepcopy(working)
                except Exception as _dc_exc:
                    pre_compensate = object()
                    notes.append(
                        f"compensation unverified: could not snapshot working copy: {_dc_exc}"
                    )
                comp_result: Any = None
                try:
                    # Compensator sees the executor's working copy (the
                    # state its effects actually produced), not pristine step.
                    comp_result = compensate(working, result)
                except Exception as exc:  # rollback failure is reported, not hidden
                    notes.append(f"compensation failed: {exc}")
                if _is_noop(compensate):
                    notes.append(
                        "compensation unverified: compensator is a no-op and "
                        "cannot undo external/persistent side effects"
                    )
                elif effective_side_effectful and comp_result is not True:
                    notes.append(
                        "compensation unverified: side-effectful discard was "
                        "not explicitly confirmed reversed by the compensator"
                    )
                elif comp_result is False:
                    notes.append(
                        "compensation unverified: compensator did not confirm reversal"
                    )
                else:
                    if effective_side_effectful and _safe_eq(pre_compensate, snapshot):
                        notes.append(
                            "compensation unverified: executor did not "
                            "mutate the step, so external effects cannot "
                            "be verified reversed from the step"
                        )
                    try:
                        if not _safe_eq(pre_compensate, snapshot) and _safe_eq(
                            working, pre_compensate
                        ):
                            notes.append(
                                "compensation unverified: compensator did not "
                                "restore the step mutated by the executor"
                            )
                        elif (
                            effective_side_effectful
                            and not _safe_eq(pre_compensate, snapshot)
                            and _safe_eq(working, snapshot)
                        ):
                            notes.append(
                                "compensation unverified: restoring the "
                                "in-memory step cannot verify executor "
                                "external effects were reversed"
                            )
                        elif not _safe_eq(pre_compensate, snapshot) and not _safe_eq(
                            working, snapshot
                        ):
                            notes.append(
                                "compensation unverified: compensator left "
                                "the step at a third value, neither restored "
                                "nor as executor left it"
                            )
                    except Exception:
                        pass
            if snapshot is not None:
                try:
                    _restore_in_place(step, snapshot)
                except Exception as exc:
                    notes.append(f"step restore failed: {exc}")
            for _root, _snap in closure_snap:
                try:
                    _restore_in_place(_root, _snap)
                except Exception as exc:
                    notes.append(f"restore failed: {exc}")
            # Fail closed: retain 'compensation unverified' notes in the
            # outcome. Restoring in-memory roots cannot prove external
            # effects were reversed, so the indication must survive.
            if any(
                n.startswith(("restore failed", "step restore failed")) for n in notes
            ):
                raise RuntimeError(
                    f"{reason}; {'; '.join(notes)}: discard could not restore shared state"
                )
            return SpeculativeOutcome(
                False,
                None,
                reason + (f"; {'; '.join(notes)}" if notes else ""),
                # In-memory restore cannot verify file/external effects.
                compensation_unverified=True,
            )

        # Collect every mutable root transitively reachable from the
        # executor/pre_validator: closure cells (including those of
        # nested helpers), defaults/kwdefaults, callable globals,
        # __self__/__dict__, type.__call__ functions, and module
        # globals (modules traversed via their dicts). Snapshot each
        # so discard can restore shared stores in place.
        import types as _types

        # Package bound for the conduit expansion below: functions and
        # modules are conduits to shared state, and expanding the
        # globals of every framework function the executor merely
        # names (pytest/pluggy/site-packages in a test process, web
        # frameworks in production) walks an effectively unbounded
        # graph. Conduits are expanded only within the root packages
        # of the supplied callables themselves; objects reached as
        # instances (closure cells, attributes, containers) are still
        # traversed regardless of where their class is defined.
        _own_pkgs = {
            _f.__module__.split(".")[0]
            for _f in (executor, pre_validator, validator, compensate)
            if _f is not None and getattr(_f, "__module__", None)
        }
        # Wholesale conduit expansion (module namespaces, class
        # attribute tables, function globals) is budget-bounded:
        # instance/container state — the state discard actually has
        # to restore — is traversed without limit, but conduits can
        # fan out across an entire package graph, and snapshotting
        # must terminate. Past the budget, conduits are opaque.
        _conduit_budget = [30000]

        _roots: list = []
        _seen: set[int] = set()
        _stack: list = [executor] + [
            f for f in (pre_validator, validator, compensate) if f is not None
        ]

        def _push(_o: Any) -> None:
            if _o is not None:
                _stack.append(_o)

        while _stack:
            _obj = _stack.pop()
            if _obj is None or id(_obj) in _seen:
                continue
            _seen.add(id(_obj))
            if isinstance(_obj, _weakref.ReferenceType):
                with contextlib.suppress(Exception):
                    _push(_obj())
                continue
            if isinstance(_obj, _types.ModuleType):
                if _obj.__name__.split(".")[0] in _sys.stdlib_module_names:
                    # Stdlib module state is not the executor's to
                    # mutate-and-restore; traversing it walks the
                    # entire stdlib graph (mirror of the FunctionType
                    # stdlib skip in the reachability walkers).
                    continue
                if (
                    _own_pkgs
                    and _obj.__name__.split(".")[0] not in _own_pkgs
                    and _sys.modules.get(_obj.__name__) is _obj
                ):
                    # Only for real imported modules: a module object
                    # that is not the registered sys.modules entry is
                    # a data-like container (e.g. a dynamically built
                    # namespace), not a conduit into a package graph.
                    continue
                if _conduit_budget[0] <= 0:
                    continue
                for _v in list(vars(_obj).values()):
                    _conduit_budget[0] -= 1
                    if isinstance(
                        _v,
                        (
                            _types.FunctionType,
                            _types.MethodType,
                            type,
                            _weakref.ReferenceType,
                        ),
                    ) or (
                        not isinstance(_v, (type, _types.ModuleType))
                        and (
                            isinstance(_v, (dict, list, set))
                            or hasattr(_v, "__dict__")
                            or _slot_names(_v)
                        )
                    ):
                        _push(_v)
                continue
            if isinstance(_obj, type):
                if _conduit_budget[0] <= 0:
                    continue
                for _k, _v in list(vars(_obj).items()):
                    if _k == "__annotations__":
                        # Annotation metadata is not mutable runtime
                        # state; traversing it drags typing internals
                        # (GenericAlias graphs, mappingproxies) into
                        # the root set, which cannot be snapshotted.
                        continue
                    _conduit_budget[0] -= 1
                    # Push every class attribute, not only callables: a
                    # mutable registry (list/dict/set) on the class is a
                    # reachable root the executor may append to.
                    _push(_v)
                continue
            if _is_durable_surface(_obj):
                # Never snapshot/restore a durable approval surface: a
                # CONSUMED approval must stay consumed on discard.
                continue
            if isinstance(_obj, _types.FunctionType):
                if _stdlib_module(_obj):
                    continue
                for _c in _obj.__closure__ or []:
                    with contextlib.suppress(Exception):
                        _push(_c.cell_contents)
                for _v in _obj.__defaults__ or ():
                    _push(_v)
                for _v in (_obj.__kwdefaults__ or {}).values():
                    _push(_v)
                if isinstance(getattr(_obj, "__dict__", None), dict):
                    _push(_obj.__dict__)
                if _own_pkgs and _obj.__module__.split(".")[0] not in _own_pkgs:
                    # Foreign conduit: its captured state (above) is
                    # traversed, but its module globals are another
                    # package's graph — do not expand them.
                    continue
                _names_seen: set[str] = set()

                def _collect(_code: Any, _names_seen: set[str] = _names_seen) -> None:
                    _names_seen.update(getattr(_code, "co_names", ()))
                    for _cc in getattr(_code, "co_consts", ()):
                        if hasattr(_cc, "co_names"):
                            _collect(_cc)

                _collect(_obj.__code__)
                _globs = _obj.__globals__
                for _n in _names_seen:
                    if _conduit_budget[0] <= 0:
                        break
                    if _n in _globs:
                        _conduit_budget[0] -= 1
                        _push(_globs[_n])
                if "__globals__" in _names_seen:
                    _push(_globs)
                continue
            if isinstance(_obj, _types.MethodType):
                _push(_obj.__self__)
                _push(_obj.__func__)
                continue
            if type(_obj).__name__ == "partial" and hasattr(_obj, "func"):
                _push(_obj.func)
                _push(getattr(_obj, "args", None))
                _kw = getattr(_obj, "keywords", None) or {}
                for _v in _kw.values():
                    _push(_v)
                continue
            if isinstance(_obj, dict):
                _roots.append(_obj)
                for _v in list(_obj.values()):
                    _push(_v)
                continue
            if isinstance(_obj, (list, set, frozenset, tuple)):
                if isinstance(_obj, (list, set)):
                    _roots.append(_obj)
                for _v in list(_obj):
                    _push(_v)
                continue
            if hasattr(_obj, "__dict__") or _slot_names(_obj):
                _roots.append(_obj)
                if hasattr(_obj, "__dict__"):
                    _push(_obj.__dict__)
                for _slot in _slot_names(_obj):
                    if hasattr(_obj, _slot):
                        _push(getattr(_obj, _slot))
                # Push a Python-defined __call__ only: a C slot
                # __call__ resolves to a fresh method-wrapper on every
                # getattr, and each wrapper's own __call__ is another
                # fresh wrapper — an unbounded chain of new objects
                # the seen-set can never cut.
                _call_desc = inspect.getattr_static(type(_obj), "__call__", None)
                if isinstance(_call_desc, _types.FunctionType):
                    _push(_call_desc)
                continue
            _call_desc2 = inspect.getattr_static(_obj, "__call__", None)
            if isinstance(_call_desc2, _types.FunctionType):
                _push(_types.MethodType(_call_desc2, _obj))
        closure_snap = []
        _seen_roots: set[int] = set()
        _snap_failures: list[str] = []
        for _root in _roots:
            if id(_root) in _seen_roots:
                continue
            _seen_roots.add(id(_root))
            try:
                closure_snap.append((_root, copy.deepcopy(_root)))
            except Exception as _exc:
                _snap_failures.append(f"{type(_root).__name__}: {_exc}")
        if _snap_failures:
            raise RuntimeError(
                "speculative discard cannot be verified: reachable root(s) "
                f"failed to snapshot ({'; '.join(_snap_failures)}); refusing to run executor"
            )
        working = copy.deepcopy(step)

        def _restore_roots() -> None:
            errors: list[str] = []
            for _r, _s in closure_snap:
                try:
                    _restore_in_place(_r, _s)
                except Exception as _exc:
                    errors.append(str(_exc))
            if errors:
                raise RuntimeError(
                    f"restore failed: {'; '.join(errors)}: "
                    "pre-validator discard could not restore shared state"
                )

        # Pre-validate the isolated copy only, after the
        # side_effectful/compensator gates above; a mutating or
        # raising pre_validator must not persist on the real step.
        if pre_validator is not None:
            try:
                _pre_ok = bool(pre_validator(working))
            except Exception as _exc:
                _restore_roots()
                self.discarded_count += 1
                return SpeculativeOutcome(
                    False,
                    None,
                    f"pre-validator raised: {_exc}",
                    compensation_unverified=True,
                )
            if not _pre_ok:
                _restore_roots()
                self.discarded_count += 1
                return SpeculativeOutcome(
                    False,
                    None,
                    "pre-validator rejected the step before execution",
                    compensation_unverified=True,
                )
        try:
            result = executor(working)
        except Exception as exc:
            return _discard(f"executor raised: {exc}")
        try:
            accepted = bool(validator(result))
        except Exception as exc:  # validator failure discards, never commits
            return _discard(f"validator raised: {exc}", result)
        if not accepted:
            return _discard("validator rejected the result", result)
        try:
            restored = _restore_in_place(step, working)
        except Exception as _exc:
            raise RuntimeError(
                f"commit restore failed: {_exc}: step and result diverged; refusing to report commit"
            ) from _exc
        if restored is not step:
            try:
                _diverged = step != working
            except Exception:
                _diverged = True
            if _diverged:
                raise RuntimeError(
                    "commit restore failed: immutable root could not be updated "
                    "in place; step and result diverged, refusing to report commit"
                )
        self.committed_count += 1
        return SpeculativeOutcome(True, result, "validator accepted the result")


# ---------------------------------------------------------------------------
# Replay policy (B6)
# ---------------------------------------------------------------------------

PROVIDER_ERROR_NOT_EXECUTED_TEXT = (
    "Tool call was not executed because the provider stream ended with an "
    "error before the tool could run."
)


def to_provider_replay_message(message: Message) -> Message | None:
    """replay-policy.ts: the provider replay form of one message, or None.

    API-level refusals (assistant error with a refusal/sensitive stop type)
    are dropped. A synthetic provider-error tool placeholder keeps its
    not-executed fact but loses the provider's error text.
    """
    if message.get("role") == SUMMARY_ROLE:
        return _scrub_message_content(message)
    # Scrub paraphrased injected instructions from every replayed
    # role, not only summaries; clean messages keep identity.
    _scrubbed = _scrub_message_content(message)
    if _scrubbed != message:
        message = _scrubbed
    if message.get("role") == "assistant":
        stop_details = message.get("stop_details") or {}
        if message.get("stop_reason") == "error" and stop_details.get("type") in (
            "refusal",
            "sensitive",
        ):
            return None
        return message
    if message.get("role") == "tool":
        details = message.get("details") or {}
        if details.get("__synthetic") is True and details.get("source") == (
            "assistant_stop_error"
        ):
            rewritten = dict(message)
            rewritten["content"] = PROVIDER_ERROR_NOT_EXECUTED_TEXT
            return rewritten
    return message


def filter_provider_replay_messages(
    messages: Sequence[Message],
) -> list[Message]:
    """Apply :func:`to_provider_replay_message` to a whole transcript."""
    replayed: list[Message] = []
    for message in messages:
        replay = to_provider_replay_message(message)
        if replay is not None:
            replayed.append(replay)
    return replayed


class SideEffectClass(Enum):
    PURE_READ = "pure_read"
    IDEMPOTENT_WRITE = "idempotent_write"
    EXTERNAL_EFFECT = "external_effect"
    UNKNOWN = "unknown"


@dataclass(frozen=True)
class RecordedStep:
    name: str
    side_effect: SideEffectClass
    idempotency_key: str | None = None


@dataclass(frozen=True)
class ReplayDecision:
    step: RecordedStep
    replayable: bool
    action: str  # "replay" or "rerun"
    reason: str


class ReplayPolicy:
    """Classify recorded steps as replayable vs must-rerun, fail-closed."""

    def decide(self, step: RecordedStep) -> ReplayDecision:
        if step.side_effect is SideEffectClass.PURE_READ:
            return ReplayDecision(
                step, True, "replay", "pure read: replaying cannot change state"
            )
        if step.side_effect is SideEffectClass.IDEMPOTENT_WRITE:
            if step.idempotency_key:
                return ReplayDecision(
                    step,
                    True,
                    "replay",
                    "idempotent write with an idempotency key: replay is deduplicated",
                )
            return ReplayDecision(
                step,
                False,
                "rerun",
                "idempotent write without an idempotency key: cannot prove a "
                "replay would deduplicate, so rerun",
            )
        if step.side_effect is SideEffectClass.EXTERNAL_EFFECT:
            return ReplayDecision(
                step,
                False,
                "rerun",
                "external effect: replaying would repeat an outside-world action",
            )
        return ReplayDecision(
            step, False, "rerun", "unknown side-effect class: fail closed, rerun"
        )

    def decide_all(self, steps: Sequence[RecordedStep]) -> list[ReplayDecision]:
        return [self.decide(step) for step in steps]


# ---------------------------------------------------------------------------
# Run collector (B7)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class RunRecord:
    seq: int
    kind: str
    payload: dict[str, Any]
    timestamp: float

    def to_dict(self) -> dict[str, Any]:
        return {
            "seq": self.seq,
            "kind": self.kind,
            "payload": copy.deepcopy(self.payload),
            "timestamp": self.timestamp,
        }


class RunCollector:
    """Ordered run-evidence buffer, after run-collector.ts.

    Records are appended with a monotonic sequence number and a timestamp
    from the injected clock; payloads are deep-copied in and out so callers
    cannot mutate stored evidence. ``summary`` folds the buffer into plain
    counts, like the source's run summary/coverage rollup.
    """

    def __init__(self, clock: Callable[[], float] = time.time) -> None:
        self._clock = clock
        self._records: list[RunRecord] = []
        self._seq = 0
        self._ended = False

    def record(self, kind: str, payload: Mapping[str, Any] | None = None) -> RunRecord:
        record = RunRecord(
            seq=self._seq,
            kind=kind,
            payload=copy.deepcopy(dict(payload or {})),
            timestamp=self._clock(),
        )
        self._seq += 1
        self._records.append(record)
        return RunRecord(
            seq=record.seq,
            kind=record.kind,
            payload=copy.deepcopy(record.payload),
            timestamp=record.timestamp,
        )

    @property
    def records(self) -> tuple[RunRecord, ...]:
        return tuple(
            RunRecord(
                seq=record.seq,
                kind=record.kind,
                payload=copy.deepcopy(record.payload),
                timestamp=record.timestamp,
            )
            for record in self._records
        )

    def export(self) -> list[dict[str, Any]]:
        return [record.to_dict() for record in self._records]

    def summary(self) -> dict[str, Any]:
        by_kind: dict[str, int] = {}
        for record in self._records:
            by_kind[record.kind] = by_kind.get(record.kind, 0) + 1
        return {
            "total": len(self._records),
            "by_kind": dict(sorted(by_kind.items())),
            "step_count": by_kind.get("chat", 0),
        }

    def mark_run_ended(self) -> bool:
        """Idempotent end marker; True only the first time (source parity)."""
        if self._ended:
            return False
        self._ended = True
        return True

    @property
    def run_ended(self) -> bool:
        return self._ended


# ---------------------------------------------------------------------------
# Thinking control (B8)
# ---------------------------------------------------------------------------


class ThinkingLevel(StrEnum):
    INHERIT = "inherit"
    OFF = "off"
    MINIMAL = "minimal"
    LOW = "low"
    MEDIUM = "medium"
    HIGH = "high"
    XHIGH = "xhigh"
    MAX = "max"
    PERSISTENT = "persistent"


# Ladder order, least to most intensive (catalog effort.ts STANDARD_EFFORTS
# plus the opt-in persistent mode).
THINKING_LADDER: tuple[ThinkingLevel, ...] = (
    ThinkingLevel.OFF,
    ThinkingLevel.MINIMAL,
    ThinkingLevel.LOW,
    ThinkingLevel.MEDIUM,
    ThinkingLevel.HIGH,
    ThinkingLevel.XHIGH,
    ThinkingLevel.MAX,
    ThinkingLevel.PERSISTENT,
)

# Default reasoning-token budget per level; persistent is unbounded and so
# resolves to the caller's ceiling.
DEFAULT_THINKING_BUDGETS: dict[ThinkingLevel, int | None] = {
    ThinkingLevel.OFF: 0,
    ThinkingLevel.MINIMAL: 1024,
    ThinkingLevel.LOW: 4096,
    ThinkingLevel.MEDIUM: 8192,
    ThinkingLevel.HIGH: 16384,
    ThinkingLevel.XHIGH: 32768,
    ThinkingLevel.MAX: 65536,
    ThinkingLevel.PERSISTENT: None,
}


@dataclass(frozen=True)
class ResolvedThinking:
    level: ThinkingLevel
    budget_tokens: int | None


class ThinkingControl:
    """Thinking-level selection clamped against a capability ceiling.

    ``token_ceiling`` caps any level's budget; ``max_level`` caps the level
    itself on the ladder. ``inherit`` resolves to ``default_level``.
    """

    def __init__(
        self,
        *,
        default_level: ThinkingLevel = ThinkingLevel.MEDIUM,
        token_ceiling: int | None = None,
        max_level: ThinkingLevel | None = None,
        budgets: Mapping[ThinkingLevel, int | None] | None = None,
    ) -> None:
        default_level = ThinkingLevel(default_level)
        if default_level is ThinkingLevel.INHERIT:
            raise ValueError("default_level cannot be inherit")
        if max_level is not None:
            max_level = ThinkingLevel(max_level)
            if max_level is ThinkingLevel.INHERIT:
                raise ValueError("max_level cannot be inherit")
            if max_level not in THINKING_LADDER:
                raise ValueError("max_level must be a ladder level")
        if token_ceiling is not None and token_ceiling < 0:
            raise ValueError("token_ceiling must be >= 0")
        self.default_level = default_level
        self.token_ceiling = token_ceiling
        self.max_level = max_level
        self._budgets = dict(DEFAULT_THINKING_BUDGETS)
        if budgets:
            self._budgets.update(budgets)

    def clamp_level(self, level: ThinkingLevel) -> ThinkingLevel:
        if level is ThinkingLevel.INHERIT:
            level = self.default_level
        if self.max_level is not None and THINKING_LADDER.index(
            level
        ) > THINKING_LADDER.index(self.max_level):
            return self.max_level
        return level

    def resolve(self, level: ThinkingLevel | str | None = None) -> ResolvedThinking:
        chosen = self.clamp_level(
            ThinkingLevel(level) if level is not None else self.default_level
        )
        budget = self._budgets[chosen]
        if budget is None:  # persistent: bounded only by the ceiling
            budget = self.token_ceiling
        elif self.token_ceiling is not None:
            budget = min(budget, self.token_ceiling)
        return ResolvedThinking(level=chosen, budget_tokens=budget)
