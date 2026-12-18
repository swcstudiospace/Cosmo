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

import copy
import json
import re
import signal
import threading
import time
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path
from typing import Protocol

_MAX_PATTERN_LENGTH = 1000
_MAX_MATCH_LENGTH = 10000
_NESTED_QUANTIFIER_RE = re.compile(
    r"\([^()]*[*+?][^()]*\)\s*[*+?]|\([^()]*\{[^}]*\}[^()]*\)\s*[*+?]"
)
_QUANTIFIED_GROUP_RE = re.compile(r"\(([^()]*)\)\s*(?:[*+?]|\{\d+(?:,\d*)?\})")


def _has_multiple_unbounded_dot_quantifiers(pattern: str) -> bool:
    """True for 2+ ``.*``/``.{}`` separated by literals (catastrophic backtracking)."""
    count, i, in_class = 0, 0, False
    while i < len(pattern):
        c = pattern[i]
        if c == "\\":
            i += 2
            continue
        if in_class:
            if c == "]":
                in_class = False
            i += 1
            continue
        if c == "[":
            in_class = True
        elif c == "." and i + 1 < len(pattern) and pattern[i + 1] in "*+?":
            count += 1
            i += 1
        elif c == "." and pattern[i + 1 : i + 2] == "{" and i + 2 < len(pattern) and pattern[i + 2].isdigit():
            count += 1
        i += 1
    return count >= 2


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


def _charset_of_class(body: str):
    negated = body.startswith("^")
    if negated:
        return None  # universal: overlaps any quantified atom
    chars: set[str] = set()
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            nxt = body[i + 1]
            if nxt == "d":
                chars.update("0123456789")
            elif nxt == "w":
                chars.update("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
            elif nxt == "s":
                chars.update(" \t\n\r\f\v")
            elif nxt in "DWS":
                return None
            else:
                chars.add(nxt)
            i += 2
            continue
        if c == "-" and chars and i + 1 < len(body):
            lo = body[i - 1]
            hi = body[i + 1]
            if hi != "\\" and ord(hi) - ord(lo) < 0x110000:
                chars.update(chr(x) for x in range(ord(lo), ord(hi) + 1))
            i += 2
            continue
        chars.add(c)
        i += 1
    return chars


def _pattern_enables_casei(pattern: str) -> bool:
    """True if any inline flag group enables ``i`` (e.g. ``(?i)``/``(?i:...)``)."""
    for match in re.finditer(r"\(\?([A-Za-z]*)(?:-[A-Za-z]*)?[:)]", pattern):
        if "i" in match.group(1):
            return True
    return False


def _fold_charset(charset):
    if charset is None:
        return None
    folded = set(charset)
    for ch in charset:
        for variant in (ch.lower(), ch.upper(), ch.casefold()):
            if len(variant) == 1:
                folded.add(variant)
    return folded


def _has_overlapping_quantified_atoms(pattern: str) -> bool:
    """True for 2+ quantified atoms with overlapping charsets (e.g. ``^[a]*a[a]*b$``)."""
    casei = _pattern_enables_casei(pattern)
    seen: list = []
    i, n = 0, len(pattern)
    while i < n:
        c = pattern[i]
        if c in "^$":
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            nxt = pattern[i + 1]
            if nxt == "d":
                charset = set("0123456789")
            elif nxt == "w":
                charset = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
            elif nxt == "s":
                charset = set(" \t\n\r\f\v")
            elif nxt in "DWS":
                charset = None
            else:
                charset = {nxt}
            i += 2
        elif c == "[":
            j = pattern.find("]", i + 1)
            if j < 0:
                return False
            charset = _charset_of_class(pattern[i + 1 : j])
            i = j + 1
        elif c == ".":
            charset = None
            i += 1
        elif c == ")":
            i += 1
            continue
        elif c == "|":
            seen.clear()
            i += 1
            continue
        elif c == "(":
            # A quantified group is one opaque atom that overlaps all;
            # a non-quantified group is transparent, so atoms inside it
            # (e.g. ([a]*)([a]*)) still count as sequential quantified
            # atoms and overlapping neighbours are detected.
            depth, j, in_class = 1, i + 1, False
            while j < n and depth:
                if pattern[j] == "\\":
                    j += 2
                    continue
                if in_class:
                    if pattern[j] == "]":
                        in_class = False
                elif pattern[j] == "[":
                    in_class = True
                elif pattern[j] == "(":
                    depth += 1
                elif pattern[j] == ")":
                    depth -= 1
                j += 1
            after = pattern[j] if j < n else ""
            quantified_group = after in "*+?" or (
                after == "{" and j + 1 < n and pattern[j + 1].isdigit()
            )
            if not quantified_group:
                # Lookahead/lookbehind contents are matched at search
                # time, so vet them like transparent-group contents
                # instead of skipping to the closing paren.
                if pattern[i + 1 : i + 4] in ("?=", "?!"):
                    i += 3
                    continue
                if pattern[i + 1 : i + 5] in ("?<=", "?<!"):
                    i += 4
                    continue
                if pattern[i + 1 : i + 3] == "?:":
                    i += 3
                    continue
                if pattern[i + 1 : i + 3] == "?P" and pattern[i + 3 : i + 4] == "<":
                    end = pattern.find(">", i + 4)
                    i = end + 1 if end >= 0 else i + 1
                    continue
                i += 1
                continue
            charset = None
            i = j
        else:
            charset = {c}
            i += 1
        # Quantifier?
        quant = False
        if i < n and pattern[i] in "*+?":
            quant = True
            i += 1
        elif i < n and pattern[i] == "{":
            m = re.match(r"\{(\d+)(?:,(\d*))?\}", pattern[i:])
            if m:
                hi = m.group(2)
                quant = hi is None or hi == "" or int(hi) > int(m.group(1))
                i += m.end()
        if pattern[i : i + 1] == "?":
            i += 1
        if casei:
            charset = _fold_charset(charset)
        # An atom overlaps a prior quantified atom ambiguously whether
        # this atom is quantified too (`[a]*[a]*`) or mandatory
        # (`[a]?a`, `a*a`): the same input can be partitioned either way.
        for prev in seen:
            if prev is None or charset is None or prev & charset:
                return True
        if quant:
            seen.append(charset)
    return False


def _has_adjacent_quantified_atoms(pattern: str) -> bool:
    """True for group-free catastrophic shapes like ``.*.*`` / ``a*a*``."""
    token_re = re.compile(r"(\\.|\\.|\[[^\]]*\]|[^\s\\.\[\]()*+?{}|^$])(\*|\+|\?|\{\d+(?:,\d*)?\})\??")
    prev_atom = None
    prev_end = -1
    for m in token_re.finditer(pattern):
        atom = m.group(1)
        if prev_atom is not None and m.start() == prev_end and (atom == prev_atom or atom == "." or prev_atom == "."):
            return True
        prev_atom, prev_end = atom, m.end()
    return False


_MATCH_TIMEOUT_SECONDS = 1.0
_stray_lock = threading.Lock()
_stray_active = False
_timed_out_keys: set = set()
_stray_patterns: set = set()
_MAX_STRAY_PATTERNS = 8


def _quantified_bodies(pattern: str):
    """Yield bodies of groups followed by a quantifier, nesting-aware."""
    i, n = 0, len(pattern)
    in_class = False
    while i < n:
        c = pattern[i]
        if c == "\\":
            i += 2
            continue
        if in_class:
            if c == "]":
                in_class = False
            i += 1
            continue
        if c == "[":
            in_class = True
        elif c == "(":
            depth, j, inner_class = 1, i + 1, False
            while j < n and depth:
                d = pattern[j]
                if d == "\\":
                    j += 2
                    continue
                if inner_class:
                    if d == "]":
                        inner_class = False
                elif d == "[":
                    inner_class = True
                elif d == "(":
                    depth += 1
                elif d == ")":
                    depth -= 1
                j += 1
            if depth == 0 and j - 1 > i:
                after = pattern[j] if j < n else ""
                nxt = pattern[j + 1] if j + 1 < n else ""
                if after and (after in "*+?" or (after == "{" and nxt.isdigit())):
                    yield pattern[i + 1 : j - 1]
        i += 1


def _body_dangerous(body: str) -> bool:
    """True if a quantified body holds alternation/inner quantifier at any depth."""
    in_class = False
    prev = "("
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\":
            prev = body[i + 1] if i + 1 < len(body) else c
            i += 2
            continue
        if in_class:
            if c == "]":
                in_class = False
            prev = c
            i += 1
            continue
        if c == "[":
            in_class = True
        elif c == "|" or c in "*+":
            return True
        elif c == "?":
            if prev != "(":
                return True
        elif c == "{" and i + 1 < len(body) and body[i + 1].isdigit():
            return True
        prev = c
        i += 1
    return False


class _MatchTimeout(TimeoutError):
    pass


def _search_bounded(compiled: re.Pattern, target: str) -> bool:
    """Search with a wall-clock bound (signal on main thread, else thread)."""
    if (
        threading.current_thread() is threading.main_thread()
        and hasattr(signal, "setitimer")
        and hasattr(signal, "getitimer")
    ):
        def _handler(signum, frame):  # noqa: ANN001
            raise _MatchTimeout

        previous = signal.signal(signal.SIGALRM, _handler)
        try:
            prev_delay, prev_interval = signal.getitimer(signal.ITIMER_REAL)
        except Exception:
            prev_delay, prev_interval = 0.0, 0.0
        started = time.monotonic()
        signal.setitimer(signal.ITIMER_REAL, _MATCH_TIMEOUT_SECONDS)
        try:
            return compiled.search(target) is not None
        except _MatchTimeout:
            raise
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, previous)
            if prev_delay > 0 or prev_interval > 0:
                remaining = prev_delay - (time.monotonic() - started)
                if remaining <= 0:
                    remaining = 1e-6
                signal.setitimer(signal.ITIMER_REAL, remaining, prev_interval)
    result: dict = {}
    global _stray_active
    with _stray_lock:
        if compiled.pattern in _stray_patterns:
            raise _MatchTimeout
        if len(_stray_patterns) >= _MAX_STRAY_PATTERNS:
            raise _MatchTimeout
        _stray_patterns.add(compiled.pattern)
        _stray_active = True

    def _run() -> None:
        global _stray_active
        try:
            result["matched"] = compiled.search(target) is not None
        except BaseException as exc:  # noqa: BLE001 - re-raised on caller thread
            result["error"] = exc
        finally:
            with _stray_lock:
                _stray_patterns.discard(compiled.pattern)
                _timed_out_keys.discard(compiled.pattern)
                _stray_active = bool(_stray_patterns)

    worker = threading.Thread(target=_run, daemon=True)
    worker.start()
    worker.join(_MATCH_TIMEOUT_SECONDS)
    if worker.is_alive():
        # The (a+)+-style search cannot be killed; it stays registered
        # only while it runs (cleared by _run on completion), so other
        # patterns are not blocked and this pattern is not blacklisted
        # for the process lifetime.
        raise _MatchTimeout
    if "error" in result:
        raise result["error"]
    return bool(result.get("matched"))


@lru_cache(maxsize=128)
def _compile_pattern(pattern: str) -> re.Pattern:
    if len(pattern) > _MAX_PATTERN_LENGTH:
        raise ValueError("session rule pattern exceeds maximum length")
    if _NESTED_QUANTIFIER_RE.search(pattern):
        raise ValueError("session rule pattern contains a nested quantifier (ReDoS risk)")
    if _has_overlapping_quantified_atoms(pattern):
        raise ValueError("session rule pattern contains overlapping quantified atoms (ReDoS risk)")
    if _has_adjacent_quantified_atoms(pattern):
        raise ValueError("session rule pattern contains adjacent quantified atoms (ReDoS risk)")
    if _has_multiple_unbounded_dot_quantifiers(pattern):
        raise ValueError("session rule pattern contains multiple unbounded dot quantifiers (ReDoS risk)")
    if _has_dangerous_alternation(pattern):
        raise ValueError(
            "session rule pattern contains a quantified alternation (ReDoS risk)"
        )
    # Any quantified group whose body holds alternation or an inner
    # quantifier can re-partition input catastrophically, including
    # shapes the first-char/branch checks miss (nullable branches,
    # overlapping classes). Reject them at authoring time; the bounded
    # search in matches() is the backstop for everything else.
    for body in _quantified_bodies(pattern):
        if _body_dangerous(body):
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
            copied = copy.deepcopy(rule)
            _compile_pattern(copied.pattern)
            if any(existing.name == copied.name for existing in self._rules):
                raise ValueError(f"a session rule named {copied.name!r} already exists")
            self._rules.append(copied)

    def add(self, rule: SessionRule) -> None:
        copied = copy.deepcopy(rule)
        if any(existing.name == copied.name for existing in self._rules):
            raise ValueError(f"a session rule named {copied.name!r} already exists")
        # Compile eagerly so a bad pattern fails at authoring time.
        _compile_pattern(copied.pattern)
        self._rules.append(copied)

    def remove(self, name: str) -> bool:
        before = len(self._rules)
        self._rules = [rule for rule in self._rules if rule.name != name]
        return len(self._rules) != before

    def list(self) -> list[SessionRule]:
        return [copy.deepcopy(rule) for rule in self._rules]

    def evaluate(self, descriptor: dict) -> RuleEffects:
        effects = RuleEffects()
        for rule in self._rules:
            if not rule.enabled:
                continue
            restricted_only = False
            try:
                matched = rule.matches(descriptor)
            except (TimeoutError, ValueError, re.error):
                # Fail closed on restrictions only: an inconclusive
                # match must not pin context, override the model, or
                # expand the allow list.
                matched = True
                restricted_only = True
            if not matched:
                continue
            effects.matched.append(rule.name)
            if restricted_only:
                effects.deny_tools.update(rule.deny_tools)
                continue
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
