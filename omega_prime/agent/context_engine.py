"""Context accounting and the compression decision for plain message dicts.

MIT port from Hermes Agent, source files ``agent/context_engine.py`` (the
``ContextEngine`` ABC: token state, ``threshold_percent = 0.75``,
``protect_first_n = 3``, ``protect_last_n = 6``, ``update_from_response`` /
``should_compress`` / ``get_status`` semantics), ``agent/context_breakdown.py``
(per-category token accounting) and ``agent/model_metadata.py``
(``estimate_tokens_rough`` / ``estimate_messages_tokens_rough``).
© 2025 Nous Research, ported under the MIT licence.

Adapted rather than copied where OP differs: Hermes messages and OP messages
are both plain OpenAI-shaped dicts, so the accounting works directly on them,
but Hermes' plugin-engine lifecycle (session hooks, engine selection, memory
context sanitising) is not ported — this module is the self-contained
accounting + threshold core only. Token counting ports Hermes' dependency-free
rough estimator (no tokenizer dependency): CJK/Hangul/Kana codepoints cost
~1 token each, everything else costs ceil(UTF-8 bytes / 4).
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from typing import Any

CHARS_PER_TOKEN = 4

_CJK_DENSE_RE = re.compile("[⺀-鿿ꥠ-꥿가-힯豈-﫿＀-￯]")


def estimate_tokens_rough(text: str) -> int:
    """Rough token estimate for *text* (Hermes ``estimate_tokens_rough``).

    ASCII fast path: ``ceil(len / 4)``. Otherwise CJK-dense codepoints count
    one token each and the remainder is charged by UTF-8 byte length, which
    keeps non-ASCII scripts from being under-counted by a chars/4 rule.
    """
    if not text:
        return 0
    text = str(text)
    if text.isascii():
        return (len(text) + CHARS_PER_TOKEN - 1) // CHARS_PER_TOKEN
    stripped = _CJK_DENSE_RE.sub("", text)
    dense = len(text) - len(stripped)
    return dense + (len(stripped.encode("utf-8", "replace")) + 3) // CHARS_PER_TOKEN


def content_text(content: Any) -> str:
    """Flatten a message ``content`` value (str, part list, or other) to text."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for part in content:
            if isinstance(part, str):
                parts.append(part)
            elif isinstance(part, dict):
                text = part.get("text")
                parts.append(
                    text
                    if isinstance(text, str)
                    else json.dumps(part, ensure_ascii=False)
                )
            else:
                parts.append(str(part))
        return "\n".join(parts)
    if content is None:
        return ""
    return str(content)


def estimate_message_tokens(message: dict[str, Any]) -> int:
    """Rough tokens for one message: content plus any tool-call payload."""
    total = estimate_tokens_rough(content_text(message.get("content")))
    tool_calls = message.get("tool_calls")
    if tool_calls:
        total += estimate_tokens_rough(
            json.dumps(tool_calls, ensure_ascii=False, default=str)
        )
    name = message.get("name")
    if isinstance(name, str) and name:
        total += estimate_tokens_rough(name)
    return total


def estimate_messages_tokens(messages: list[dict[str, Any]]) -> int:
    """Rough tokens for a whole message list (Hermes ``estimate_messages_tokens_rough``)."""
    return sum(estimate_message_tokens(m) for m in messages if isinstance(m, dict))


@dataclass(frozen=True)
class ContextBreakdown:
    """Per-section token accounting against a caller-supplied context limit."""

    system_tokens: int
    history_tokens: int
    tool_result_tokens: int
    total_tokens: int
    context_limit: int
    threshold_percent: float = 0.75

    @property
    def threshold_tokens(self) -> int:
        """Tokens at which compression should fire (Hermes threshold semantics)."""
        return int(self.context_limit * self.threshold_percent)

    @property
    def headroom_tokens(self) -> int:
        """Tokens left before the context limit (never negative)."""
        return max(0, self.context_limit - self.total_tokens)

    @property
    def headroom_to_threshold(self) -> int:
        """Tokens left before the compression threshold (never negative)."""
        return max(0, self.threshold_tokens - self.total_tokens)

    @property
    def usage_percent(self) -> float:
        if not self.context_limit:
            return 0.0
        return min(100.0, self.total_tokens / self.context_limit * 100)

    def should_compress(self) -> bool:
        """True once the total reaches the threshold, as in Hermes."""
        return self.context_limit > 0 and self.total_tokens >= self.threshold_tokens


def analyze_context(
    messages: list[dict[str, Any]],
    context_limit: int,
    *,
    threshold_percent: float = 0.75,
) -> ContextBreakdown:
    """Split *messages* into system / history / tool-result token sections.

    ``system`` rows count as system, ``tool`` rows as tool results, and every
    other role (user, assistant, ...) as history.
    """
    system_tokens = history_tokens = tool_result_tokens = 0
    for message in messages:
        if not isinstance(message, dict):
            continue
        tokens = estimate_message_tokens(message)
        role = message.get("role")
        if role == "system":
            system_tokens += tokens
        elif role == "tool":
            tool_result_tokens += tokens
        else:
            history_tokens += tokens
    return ContextBreakdown(
        system_tokens=system_tokens,
        history_tokens=history_tokens,
        tool_result_tokens=tool_result_tokens,
        total_tokens=system_tokens + history_tokens + tool_result_tokens,
        context_limit=context_limit,
        threshold_percent=threshold_percent,
    )


class ContextEngine:
    """Token-state tracker with Hermes ``ContextEngine`` threshold semantics.

    Maintains ``last_prompt_tokens`` / ``last_completion_tokens`` /
    ``last_total_tokens`` from provider usage dicts, derives
    ``threshold_tokens = int(context_length * threshold_percent)``, and
    answers ``should_compress`` against that threshold.
    """

    def __init__(
        self,
        context_length: int = 0,
        *,
        threshold_percent: float = 0.75,
        protect_first_n: int = 3,
        protect_last_n: int = 6,
    ) -> None:
        self.context_length = context_length
        self.threshold_percent = threshold_percent
        self.threshold_tokens = int(context_length * threshold_percent)
        self.protect_first_n = protect_first_n
        self.protect_last_n = protect_last_n
        self.last_prompt_tokens = 0
        self.last_completion_tokens = 0
        self.last_total_tokens = 0
        self.compression_count = 0

    @property
    def name(self) -> str:
        return "omega-prime-context-engine"

    def update_model(
        self, context_length: int, *, threshold_percent: float | None = None
    ) -> None:
        """Recompute the threshold for a new context length (Hermes ``update_model``)."""
        if threshold_percent is not None:
            self.threshold_percent = threshold_percent
        self.context_length = context_length
        self.threshold_tokens = int(context_length * self.threshold_percent)

    def update_from_response(self, usage: dict[str, Any]) -> None:
        """Update tracked usage after an LLM call (Hermes contract).

        Accepts both the ``prompt_tokens``/``completion_tokens`` spellings and
        the canonical ``input_tokens``/``output_tokens`` buckets.
        """
        prompt = usage.get("prompt_tokens", usage.get("input_tokens", 0))
        completion = usage.get("completion_tokens", usage.get("output_tokens", 0))
        self.last_prompt_tokens = int(prompt or 0)
        self.last_completion_tokens = int(completion or 0)
        total = usage.get("total_tokens")
        self.last_total_tokens = (
            int(total)
            if total is not None
            else self.last_prompt_tokens + self.last_completion_tokens
        )

    def should_compress(self, prompt_tokens: int | None = None) -> bool:
        """True when the given (or last tracked) prompt size reaches the threshold."""
        tokens = self.last_prompt_tokens if prompt_tokens is None else prompt_tokens
        return self.threshold_tokens > 0 and tokens >= self.threshold_tokens

    def should_compress_info(
        self, prompt_tokens: int | None = None
    ) -> tuple[bool, str | None]:
        """``(should_compress, reason)`` — the Hermes default carries no block reason."""
        return self.should_compress(prompt_tokens), None

    def analyze(self, messages: list[dict[str, Any]]) -> ContextBreakdown:
        """Breakdown of *messages* against this engine's limit and threshold."""
        return analyze_context(
            messages, self.context_length, threshold_percent=self.threshold_percent
        )

    def headroom(self, messages: list[dict[str, Any]] | None = None) -> int:
        """Tokens left before the limit, from *messages* or tracked usage."""
        used = (
            estimate_messages_tokens(messages)
            if messages is not None
            else self.last_prompt_tokens
        )
        return max(0, self.context_length - used)

    def on_session_reset(self) -> None:
        """Reset per-session counters (Hermes ``on_session_reset``)."""
        self.last_prompt_tokens = 0
        self.last_completion_tokens = 0
        self.last_total_tokens = 0
        self.compression_count = 0

    def get_status(self) -> dict[str, Any]:
        """Status dict with the standard Hermes fields."""
        last_prompt = max(self.last_prompt_tokens, 0)
        return {
            "last_prompt_tokens": last_prompt,
            "threshold_tokens": self.threshold_tokens,
            "context_length": self.context_length,
            "usage_percent": min(100.0, last_prompt / self.context_length * 100)
            if self.context_length
            else 0,
            "compression_count": self.compression_count,
        }


__all__ = [
    "CHARS_PER_TOKEN",
    "ContextBreakdown",
    "ContextEngine",
    "analyze_context",
    "content_text",
    "estimate_message_tokens",
    "estimate_messages_tokens",
    "estimate_tokens_rough",
]
