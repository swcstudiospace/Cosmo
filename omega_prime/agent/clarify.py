"""Clarify: structured multiple-choice / open-ended questions to the user.

MIT port from Hermes Agent (``tools/clarify_tool.py``), (c) 2025 Nous
Research, ported under the MIT licence. Schema, validation and a thin
dispatcher; the UI lives in a platform-provided callback (in OP: the HITL
card surface), injected by the caller.

Ported rules: at most 4 choices per question (the UI always appends an
"Other (type your answer)" row), at most 5 questions per call, choices are
capped at 8000 chars (rejected at the source rather than dropped by a
surface), the first choice is the recommended one and is labelled as such
at presentation time only -- the label is stripped from answers so it
never leaks into the recorded response.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from typing import Any

MAX_CHOICES = 4
MAX_QUESTIONS = 5
MAX_CHOICE_CHARS = 8000
RECOMMENDED_LABEL = "(Recommended)"
UNAVAILABLE = "Clarify tool is not available in this execution context."
_SHAPE = (
    "Pass questions=[{question, choices?, multi_select?}]; "
    "a single question is a one-entry array."
)


def mark_recommended(choices: list[str]) -> list[str]:
    """Suffix the first choice with the recommended label; idempotent.

    A lone choice is left untouched (nothing to prefer it over).
    """
    first = str(choices[0]).strip() if choices else ""
    if len(choices) < 2 or first != strip_recommended(first):
        return choices
    return [f"{first} {RECOMMENDED_LABEL}", *choices[1:]]


def strip_recommended(text: Any) -> str:
    """Remove the recommendation label from an answer or choice."""
    stripped = str(text).strip()
    if stripped.casefold().endswith(RECOMMENDED_LABEL.casefold()):
        return stripped[: -len(RECOMMENDED_LABEL)].strip()
    return stripped


def _clean_answer(raw: Any, multi: bool) -> Any:
    """Strip presentation from a locked answer.

    A multi-select answer is a list, a JSON array string, or one typed
    ("Other") answer.
    """
    if raw is None:
        raw = ""
    if not multi:
        return strip_recommended(raw)
    if isinstance(raw, str):
        try:
            parsed = json.loads(raw)
        except json.JSONDecodeError:
            parsed = None
        raw = parsed if isinstance(parsed, list) else [raw]
    return [strip_recommended(item) for item in raw if str(item).strip()]


def normalize_questions(questions: Any) -> tuple[list[dict] | None, str | None]:
    """Validate ``questions`` -> ``(normalized, error)``.

    Normalized entries carry ``qid`` (stable wire id ``q<index>``),
    ``question``, decorated ``choices``, bare ``choices_offered`` and
    ``multi_select``.
    """
    if not isinstance(questions, list) or not questions:
        return None, f"questions must be a non-empty array. {_SHAPE}"
    if len(questions) > MAX_QUESTIONS:
        return None, f"questions supports at most {MAX_QUESTIONS} items."
    normalized: list[dict] = []
    for index, item in enumerate(questions):
        if not isinstance(item, dict):
            return None, f"questions[{index}] must be an object. {_SHAPE}"
        question = item.get("question")
        if not isinstance(question, str) or not question.strip():
            return None, f"questions[{index}].question must be a non-empty string."
        raw_choices = item.get("choices") or []
        if not isinstance(raw_choices, list):
            return None, f"questions[{index}].choices must be an array."
        if len(raw_choices) > MAX_CHOICES:
            return None, (
                f"questions[{index}] supports at most {MAX_CHOICES} choices "
                "(the surface adds an 'Other' row)."
            )
        choices: list[str] = []
        for choice in raw_choices:
            text = str(choice)
            if len(text) > MAX_CHOICE_CHARS:
                return None, (
                    f"questions[{index}] has a choice over {MAX_CHOICE_CHARS} "
                    "characters; shorten it instead of letting a surface drop it."
                )
            choices.append(text)
        normalized.append(
            {
                "qid": f"q{index}",
                "question": question.strip(),
                "choices": mark_recommended(choices),
                "choices_offered": choices,
                "multi_select": bool(item.get("multi_select", False)),
            }
        )
    return normalized, None


def clarify(
    questions: Any,
    ask: Callable[[list[dict]], dict] | None,
) -> dict:
    """Ask validated questions through the injected UI callback.

    ``ask`` receives the normalized questions and returns raw answers
    keyed by ``qid``; the result carries cleaned answers (presentation
    stripped) keyed the same way. With no callback the tool is
    unavailable in this execution context -- an error result, not a raise.
    """
    normalized, error = normalize_questions(questions)
    if error is not None or normalized is None:
        return {"ok": False, "error": error or "invalid questions"}
    if ask is None:
        return {"ok": False, "error": UNAVAILABLE}
    raw_answers = ask(normalized) or {}
    answers = {
        entry["qid"]: _clean_answer(
            raw_answers.get(entry["qid"], ""), entry["multi_select"]
        )
        for entry in normalized
    }
    return {"ok": True, "questions": normalized, "answers": answers}


__all__ = [
    "MAX_CHOICES",
    "MAX_CHOICE_CHARS",
    "MAX_QUESTIONS",
    "RECOMMENDED_LABEL",
    "UNAVAILABLE",
    "clarify",
    "mark_recommended",
    "normalize_questions",
    "strip_recommended",
]
