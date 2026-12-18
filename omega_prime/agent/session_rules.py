"""Session rules: declarative per-session behaviour rules (Hermes port).

MIT port from Hermes Agent (the ``session_rules/`` package), (c) 2025 Nous
Research, ported under the MIT licence. Matrix row A6: Hermes' session
rules compose with OP's own session handling (``session_lease`` stays as
it is). The package's hosted-surface plumbing (rooms, hosted tasks,
attachments) is Hermes-product surface and is not ported; what ports is
the declarative core: rules matched against a session descriptor, applied
in order, producing an explicit effect set the loop can honour --
context pins, a model override, tool allow/deny adjustments. Rules are
data: they serialize to plain dicts and persist through an injected store
(a JSON file store is provided).
"""

from __future__ import annotations

import json
import re
import signal
import threading
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path
from typing import Protocol

_MAX_PATTERN_LENGTH = 1000
_MAX_MATCH_LENGTH = 10000
_NESTED_QUANTIFIER_RE = re.compile(
    r"\([^()]*[*+][^()]*\)\s*[*+]|\([^()]*\{[^}]*\}[^()]*\)\s*[*+]"
)
_QUANTIFIED_GROUP_RE = re.compile(r"\(([^()]*)\)\s*(?:[*+]|\{\d+(?:,\d*)?\})")


def _has_dangerous_alternation(pattern: str) -> bool:
    """True for quantified alternations whose branches can re-partition
    the same input (e.g. ``(a|a)+``), which backtrack catastrophically."""
    for match in _QUANTIFIED_GROUP_RE.finditer(pattern):
        branches = [branch.strip() for branch in match.group(1).split("|")]
        if len(branches) < 2:
            continue
        if len(set(branches)) != len(branches):
            return True
        firsts = [branch[:1] for branch in branches if branch]
        if len(firsts) != len(set(firsts)):
            return True
    return False


_MATCH_TIMEOUT_SECONDS = 1.0


class _MatchTimeout(TimeoutError):
    pass


def _search_bounded(compiled: re.Pattern, target: str) -> bool:
    """Search with a wall-clock bound (signal on main thread, else thread)."""
    if threading.current_thread() is threading.main_thread() and hasattr(signal, "setitimer"):
        def _handler(signum, frame):  # noqa: ANN001
            raise _MatchTimeout

        previous = signal.signal(signal.SIGALRM, _handler)
        signal.setitimer(signal.ITIMER_REAL, _MATCH_TIMEOUT_SECONDS)
        try:
            return compiled.search(target) is not None
        except _MatchTimeout:
            raise
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, previous)
    result: list[bool] = []

    def _run() -> None:
        result.append(compiled.search(target) is not None)

    worker = threading.Thread(target=_run, daemon=True)
    worker.start()
    worker.join(_MATCH_TIMEOUT_SECONDS)
    if worker.is_alive():
        raise _MatchTimeout("session rule match timed out")
    return bool(result and result[0])


@lru_cache(maxsize=128)
def _compile_pattern(pattern: str) -> re.Pattern:
    if len(pattern) > _MAX_PATTERN_LENGTH:
        raise ValueError("session rule pattern exceeds maximum length")
    if _NESTED_QUANTIFIER_RE.search(pattern):
        raise ValueError("session rule pattern contains a nested quantifier (ReDoS risk)")
    if _has_dangerous_alternation(pattern):
        raise ValueError(
            "session rule pattern contains a quantified alternation (ReDoS risk)"
        )
    # Any quantified group whose body holds alternation or an inner
    # quantifier can re-partition input catastrophically, including
    # shapes the first-char/branch checks miss (nullable branches,
    # overlapping classes). Reject them at authoring time; the bounded
    # search in matches() is the backstop for everything else.
    for match in _QUANTIFIED_GROUP_RE.finditer(pattern):
        body = match.group(1)
        if "|" in body or re.search(r"[*+?{]", body):
            raise ValueError(
                "session rule pattern contains a quantified group with "
                "alternation or inner quantifier (ReDoS risk)"
            )
    return re.compile(pattern)


@dataclass
class SessionRule:
    """One rule: when the pattern matches, the effects apply."""

    name: str
    pattern: str
    pin_context: tuple[str, ...] = ()
    model_override: str = ""
    allow_tools: tuple[str, ...] = ()
    deny_tools: tuple[str, ...] = ()
    enabled: bool = True

    def __post_init__(self) -> None:
        _compile_pattern(self.pattern)

    def matches(self, descriptor: dict) -> bool:
        """Match the regex against the descriptor's match string."""
        target = str(descriptor.get("match", ""))[:_MAX_MATCH_LENGTH]
        return _search_bounded(_compile_pattern(self.pattern), target)

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "pattern": self.pattern,
            "pin_context": list(self.pin_context),
            "model_override": self.model_override,
            "allow_tools": list(self.allow_tools),
            "deny_tools": list(self.deny_tools),
            "enabled": self.enabled,
        }

    @classmethod
    def from_dict(cls, data: dict) -> SessionRule:
        return cls(
            name=str(data["name"]),
            pattern=str(data["pattern"]),
            pin_context=tuple(data.get("pin_context", ())),
            model_override=str(data.get("model_override", "")),
            allow_tools=tuple(data.get("allow_tools", ())),
            deny_tools=tuple(data.get("deny_tools", ())),
            enabled=bool(data.get("enabled", True)),
        )


@dataclass
class RuleEffects:
    """The composed outcome of every matching rule, in rule order."""

    pins: list[str] = field(default_factory=list)
    model_override: str = ""
    allow_tools: set[str] = field(default_factory=set)
    deny_tools: set[str] = field(default_factory=set)
    matched: list[str] = field(default_factory=list)

    def tool_allowed(self, name: str) -> bool:
        """Deny wins; a non-empty allow list restricts to its members."""
        if name in self.deny_tools:
            return False
        return not (self.allow_tools and name not in self.allow_tools)


class SessionRules:
    """An ordered rule set with evaluation."""

    def __init__(self, rules: list[SessionRule] | None = None):
        self._rules: list[SessionRule] = []
        for rule in rules or []:
            _compile_pattern(rule.pattern)
            if any(existing.name == rule.name for existing in self._rules):
                raise ValueError(f"a session rule named {rule.name!r} already exists")
            self._rules.append(rule)

    def add(self, rule: SessionRule) -> None:
        if any(existing.name == rule.name for existing in self._rules):
            raise ValueError(f"a session rule named {rule.name!r} already exists")
        # Compile eagerly so a bad pattern fails at authoring time.
        _compile_pattern(rule.pattern)
        self._rules.append(rule)

    def remove(self, name: str) -> bool:
        before = len(self._rules)
        self._rules = [rule for rule in self._rules if rule.name != name]
        return len(self._rules) != before

    def list(self) -> list[SessionRule]:
        return list(self._rules)

    def evaluate(self, descriptor: dict) -> RuleEffects:
        effects = RuleEffects()
        for rule in self._rules:
            if not rule.enabled:
                continue
            try:
                matched = rule.matches(descriptor)
            except TimeoutError:
                matched = True  # fail closed: protective effects still apply
            if not matched:
                continue
            effects.matched.append(rule.name)
            for pin in rule.pin_context:
                if pin not in effects.pins:
                    effects.pins.append(pin)
            if rule.model_override:
                effects.model_override = rule.model_override
            effects.allow_tools.update(rule.allow_tools)
            effects.deny_tools.update(rule.deny_tools)
        return effects


class RuleStore(Protocol):
    def load(self) -> list[SessionRule]: ...

    def save(self, rules: list[SessionRule]) -> None: ...


class JsonRuleStore:
    """RuleStore over one JSON file (a missing file reads as empty)."""

    def __init__(self, path: Path):
        self._path = path

    def load(self) -> list[SessionRule]:
        if not self._path.exists():
            return []
        data = json.loads(self._path.read_text(encoding="utf-8"))
        if not isinstance(data, list):
            raise ValueError(f"{self._path} does not hold a rule list")
        rules = [SessionRule.from_dict(item) for item in data]
        for rule in rules:
            _compile_pattern(rule.pattern)
        return rules

    def save(self, rules: list[SessionRule]) -> None:
        payload = [rule.to_dict() for rule in rules]
        self._path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


__all__ = ["JsonRuleStore", "RuleEffects", "RuleStore", "SessionRule", "SessionRules"]
