"""Compression mechanics: prune stale tool results, then summarise the middle.

MIT port from Hermes Agent, source files ``agent/context_compressor_prune.py``
(the deterministic, no-LLM prune of old tool results),
``agent/context_compressor.py`` (``_PRUNE_MIN_CHARS``, the
``[Old tool output cleared to save context space]`` placeholder, the summary
prefix and the head/tail protection shape) and
``agent/conversation_compression.py`` (the compress pipeline: prune first,
then summarise the middle span between a protected head and a protected tail).
© 2025 Nous Research, ported under the MIT licence.

Adapted rather than copied where OP differs: Hermes archives pruned originals
to its session store and commits rows through its persistence layer; OP has no
such store on this path, so pruning here replaces a body with Hermes'
placeholder text in the returned list only. The summary LLM is an injected
callable (Hermes resolves an auxiliary model); the mechanics — order of
passes, protection, report — are the port. Inputs are never mutated.
"""

from __future__ import annotations

import json
import re
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from omega_prime.agent.context_engine import estimate_messages_tokens

# Hermes ``_PRUNE_MIN_CHARS``: a tool result at or below this is never pruned.
PRUNE_MIN_CHARS = 200
# Hermes ``_PRUNED_TOOL_PLACEHOLDER``.
PRUNED_TOOL_PLACEHOLDER = "[Old tool output cleared to save context space]"
# Hermes ``SUMMARY_PREFIX`` (opening line) / legacy ``[CONTEXT SUMMARY]:``.
SUMMARY_PREFIX = "[CONTEXT SUMMARY]:"

Summarizer = Callable[[list[dict[str, Any]]], str]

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
_REDACTED = "[redacted injected instruction]"


def _scrub_text(text: Any) -> Any:
    if not isinstance(text, str):
        return text
    out_lines = []
    for line in text.splitlines():
        if _INSTRUCTION_OVERRIDE_RE.search(line):
            # Sentence-level: keep clean sentences on the same line.
            parts = re.split(r"(?<=[.!?])\s+", line)
            kept = [p for p in parts if not _INSTRUCTION_OVERRIDE_RE.search(p)]
            out_lines.append(
                " ".join(kept) if kept and len(kept) < len(parts) else _REDACTED
            )
        else:
            out_lines.append(line)
    return "\n".join(out_lines)


def _scrub_value(value: Any) -> Any:
    if isinstance(value, str):
        if value.lstrip()[:1] in ("{", "["):
            try:
                parsed = json.loads(value)
            except (ValueError, TypeError):
                parsed = None
            if parsed is not None:
                scrubbed = _scrub_value(parsed)
                return json.dumps(scrubbed) if scrubbed != parsed else value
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


def _scrub_content(content: Any) -> Any:
    if isinstance(content, str):
        return _scrub_text(content)
    if isinstance(content, list):
        return [_scrub_value(i) for i in content]
    if isinstance(content, dict):
        return _scrub_value(content)
    return content


@dataclass(frozen=True)
class CompressionReport:
    """What one compression pass did."""

    pruned_count: int = 0
    pruned_tool_names: tuple[str, ...] = ()
    summarized_count: int = 0
    tokens_before: int = 0
    tokens_after: int = 0
    head_count: int = 0
    tail_count: int = 0

    @property
    def tokens_saved(self) -> int:
        return max(0, self.tokens_before - self.tokens_after)


@dataclass
class _PruneOutcome:
    messages: list[dict[str, Any]] = field(default_factory=list)
    pruned_count: int = 0
    pruned_tool_names: list[str] = field(default_factory=list)


def _is_prunable_tool_result(message: dict[str, Any], min_prune_chars: int) -> bool:
    content = message.get("content")
    return (
        message.get("role") == "tool"
        and isinstance(content, str)
        and len(content) > min_prune_chars
        and content != PRUNED_TOOL_PLACEHOLDER
    )


def _prune_span(
    span: list[dict[str, Any]], min_prune_chars: int, *, summarize: bool = False
) -> _PruneOutcome:
    outcome = _PruneOutcome()
    for message in span:
        # On the summarization path every tool body is untrusted data:
        # placeholder it at any length so a short injected instruction
        # cannot launder into the summary. Non-tool content is scrubbed
        # of instruction-override lines before the summarizer sees it.
        if isinstance(message, dict) and summarize and message.get("role") == "tool":
            scrubbed = _scrub_value(dict(message))
            if message.get("content") == PRUNED_TOOL_PLACEHOLDER:
                outcome.messages.append(scrubbed)
            else:
                scrubbed["content"] = PRUNED_TOOL_PLACEHOLDER
                outcome.messages.append(scrubbed)
                outcome.pruned_count += 1
                name = message.get("name") or message.get("tool_name")
                outcome.pruned_tool_names.append(str(name) if name else "tool")
        elif isinstance(message, dict) and _is_prunable_tool_result(
            message, min_prune_chars
        ):
            scrubbed = _scrub_value(dict(message))
            scrubbed["content"] = PRUNED_TOOL_PLACEHOLDER
            outcome.messages.append(scrubbed)
            outcome.pruned_count += 1
            name = message.get("name") or message.get("tool_name")
            outcome.pruned_tool_names.append(str(name) if name else "tool")
        elif isinstance(message, dict):
            outcome.messages.append(_scrub_value(dict(message)))
        else:
            outcome.messages.append(message)
    return outcome


def prune_tool_results_only(
    messages: list[dict[str, Any]],
    *,
    protect_last_n: int = 6,
    min_prune_chars: int = PRUNE_MIN_CHARS,
) -> tuple[list[dict[str, Any]], int]:
    """Deterministically prune old tool-result bodies; no summariser call.

    Ports Hermes ``prune_tool_results_only`` pass (2): tool results outside
    the protected recent tail (the last *protect_last_n* messages) whose body
    exceeds *min_prune_chars* are replaced by the placeholder. Returns
    ``(new_messages, n_pruned)``; the input list and its dicts are untouched.
    """
    if protect_last_n > 0:
        head, tail = messages[:-protect_last_n], messages[-protect_last_n:]
    else:
        head, tail = messages, []
    outcome = _prune_span(list(head), min_prune_chars)
    return outcome.messages + [
        dict(m) if isinstance(m, dict) else m for m in tail
    ], outcome.pruned_count


def _head_size(messages: list[dict[str, Any]], protect_first_n: int) -> int:
    """Leading system rows plus *protect_first_n* further head messages.

    Hermes protects the system prompt always, and ``protect_first_n``
    non-system head messages in addition (``ContextEngine.protect_first_n``).
    """
    idx = 0
    while (
        idx < len(messages)
        and isinstance(messages[idx], dict)
        and messages[idx].get("role") == "system"
    ):
        idx += 1
    return min(len(messages), idx + max(0, protect_first_n))


def _summary_role(head: list[dict[str, Any]], tail: list[dict[str, Any]]) -> str:
    """Pick the summary row's role so role alternation holds (Hermes rule).

    ``"user"`` when the last head role is assistant/tool (or there is no
    head); flipped when it would collide with the first tail row's role.
    """
    last_head_role = (
        head[-1].get("role") if head and isinstance(head[-1], dict) else None
    )
    role = "user" if last_head_role in (None, "assistant", "tool") else "assistant"
    first_tail_role = (
        tail[0].get("role") if tail and isinstance(tail[0], dict) else None
    )
    if first_tail_role is not None and role == first_tail_role:
        role = "assistant" if role == "user" else "user"
    return role


def compress_messages(
    messages: list[dict[str, Any]],
    summarizer: Summarizer,
    *,
    protect_first_n: int = 3,
    protect_last_n: int = 6,
    min_prune_chars: int = PRUNE_MIN_CHARS,
) -> tuple[list[dict[str, Any]], CompressionReport]:
    """Prune, then summarise the middle span of *messages*.

    Order is Hermes' algorithm: (1) prune stale tool-result bodies in the
    unprotected middle, (2) hand the pruned middle to *summarizer* and insert
    its text as one summary row. The head (system rows + the first
    *protect_first_n* exchanges) and the recent tail (the last
    *protect_last_n* messages) are carried over verbatim. When there is no
    middle span, the summariser is not called and the messages are returned
    as copies with a zero-change report. Non-mutating to the inputs.
    """
    tokens_before = estimate_messages_tokens(messages)
    head_end = _head_size(messages, protect_first_n)
    tail_start = max(head_end, len(messages) - max(0, protect_last_n))
    head = [dict(m) if isinstance(m, dict) else m for m in messages[:head_end]]
    tail = [dict(m) if isinstance(m, dict) else m for m in messages[tail_start:]]
    middle = list(messages[head_end:tail_start])

    if not middle:
        report = CompressionReport(
            tokens_before=tokens_before,
            tokens_after=tokens_before,
            head_count=len(head),
            tail_count=len(tail),
        )
        return head + tail, report

    pruned = _prune_span(middle, min_prune_chars, summarize=True)
    summary_text = _scrub_text(summarizer(pruned.messages))
    summary_row = {
        "role": _summary_role(head, tail),
        "content": f"{SUMMARY_PREFIX}\n{summary_text}",
    }
    compressed = [*head, summary_row, *tail]
    report = CompressionReport(
        pruned_count=pruned.pruned_count,
        pruned_tool_names=tuple(pruned.pruned_tool_names),
        summarized_count=len(middle),
        tokens_before=tokens_before,
        tokens_after=estimate_messages_tokens(compressed),
        head_count=len(head),
        tail_count=len(tail),
    )
    return compressed, report


__all__ = [
    "PRUNED_TOOL_PLACEHOLDER",
    "PRUNE_MIN_CHARS",
    "SUMMARY_PREFIX",
    "CompressionReport",
    "Summarizer",
    "compress_messages",
    "prune_tool_results_only",
]
