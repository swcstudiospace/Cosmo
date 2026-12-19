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

import contextlib
import copy
import hashlib
import hmac
import json
import os
import re
import signal
import tempfile
import threading
import time
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path
from typing import Protocol

_MAX_PATTERN_LENGTH = 1000
_MAX_MATCH_LENGTH = 10000
_MAX_CHARSET_SIZE = 1024
_MAX_TOTAL_CHARSET_SIZE = 8192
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
        elif (
            c == "."
            and pattern[i + 1 : i + 2] == "{"
            and i + 2 < len(pattern)
            and pattern[i + 2].isdigit()
        ):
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


_ESCAPE_CHARS = {"n": "\n", "r": "\r", "t": "\t", "f": "\f", "v": "\v", "a": "\a"}


def _decode_escape(s: str, i: int, *, in_class: bool):
    """Decode escape at ``s[i] == '\\'`` -> (charset|None, next_i).

    None means universal/unknown (overlaps any atom). Handles \\xHH,
    \\uHHHH, \\UHHHHHHHH, \\N{name}, octal, and control escapes so the
    decoded character (not the escape letter) enters the charset.
    """
    if i + 1 >= len(s):
        return {"\\"}, i + 1
    nxt = s[i + 1]
    if nxt == "d":
        return set("0123456789"), i + 2
    if nxt == "w":
        return set(
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
        ), i + 2
    if nxt == "s":
        return set(" \t\n\r\f\v"), i + 2
    if nxt in "DWS":
        return None, i + 2
    if nxt in _ESCAPE_CHARS:
        return {_ESCAPE_CHARS[nxt]}, i + 2
    if nxt == "b":
        return {"\b"} if in_class else None, i + 2
    if nxt in "ABGZz" and not in_class:
        return None, i + 2
    if nxt == "x":
        hexpart = s[i + 2 : i + 4]
        if len(hexpart) == 2 and all(c in "0123456789abcdefABCDEF" for c in hexpart):
            return {chr(int(hexpart, 16))}, i + 4
        return {"x"}, i + 2
    if nxt == "u":
        hexpart = s[i + 2 : i + 6]
        if len(hexpart) == 4 and all(c in "0123456789abcdefABCDEF" for c in hexpart):
            return {chr(int(hexpart, 16))}, i + 6
        return {"u"}, i + 2
    if nxt == "U":
        hexpart = s[i + 2 : i + 10]
        if len(hexpart) == 8 and all(c in "0123456789abcdefABCDEF" for c in hexpart):
            try:
                return {chr(int(hexpart, 16))}, i + 10
            except ValueError:
                return None, i + 10
        return {"U"}, i + 2
    if nxt == "N" and i + 2 < len(s) and s[i + 2] == "{":
        end = s.find("}", i + 3)
        if end > 0:
            try:
                import unicodedata

                return {unicodedata.lookup(s[i + 3 : end])}, end + 1
            except (KeyError, ValueError):
                return None, end + 1
        return None, i + 2
    if nxt in "01234567":
        # Octal escape inside a class; outside, a short digit escape is
        # a backreference (universal here), a 3-digit/leading-0 one octal.
        j = i + 1
        while j < len(s) and j < i + 4 and s[j] in "01234567":
            j += 1
        digits = s[i + 1 : j]
        if in_class or len(digits) == 3 or digits.startswith("0"):
            value = int(digits, 8) if digits else 0
            if value <= 0x10FFFF:
                return {chr(value)}, j
            return None, j
        return None, j
    return {nxt}, i + 2


def _charset_of_class(body: str):
    negated = body.startswith("^")
    if negated:
        return None  # universal: overlaps any quantified atom
    # Tokenize into single chars / sets so ranges between escaped
    # endpoints (e.g. [\x61-\x63]) expand from decoded characters.
    tokens: list[tuple] = []  # ("char", ch) | ("set", set[str]) | ("-", "-")
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            charset, i = _decode_escape(body, i, in_class=True)
            if charset is None:
                return None
            if len(charset) == 1:
                tokens.append(("char", next(iter(charset))))
            else:
                tokens.append(("set", charset))
            continue
        if c == "-":
            tokens.append(("-", "-"))
            i += 1
            continue
        tokens.append(("char", c))
        i += 1
    chars: set[str] = set()
    k = 0
    while k < len(tokens):
        kind, val = tokens[k]
        if (
            kind == "char"
            and k + 2 < len(tokens)
            and tokens[k + 1][0] == "-"
            and tokens[k + 2][0] == "char"
        ):
            lo, hi = val, tokens[k + 2][1]
            if ord(lo) <= ord(hi):
                if ord(hi) - ord(lo) > _MAX_CHARSET_SIZE:
                    return None  # cap expansion: treat as universal
                if len(chars) + (ord(hi) - ord(lo) + 1) > _MAX_CHARSET_SIZE:
                    return None  # aggregate cap across the whole class
                chars.update(chr(x) for x in range(ord(lo), ord(hi) + 1))
            else:
                chars.update({lo, "-", hi})
            k += 3
            continue
        if kind == "set":
            if len(chars) + len(val) > _MAX_CHARSET_SIZE:
                return None
            chars.update(val)
        else:
            if len(chars) >= _MAX_CHARSET_SIZE:
                return None
            chars.add(val)
        k += 1
    return chars


def _pattern_enables_casei(pattern: str) -> bool:
    """True if any inline flag group enables ``i`` (e.g. ``(?i)``/``(?i:...)``)."""
    for match in re.finditer(r"\(\?([A-Za-z]*)(?:-[A-Za-z]*)?[:)]", pattern):
        if "i" in match.group(1):
            return True
    return False


def _fold_charset(charset):
    if charset is None or len(charset) > _MAX_CHARSET_SIZE:
        return None
    folded = set(charset)
    for ch in charset:
        for variant in (ch.lower(), ch.upper(), ch.casefold()):
            if len(variant) == 1:
                folded.add(variant)
                if len(folded) > _MAX_CHARSET_SIZE:
                    return None
    return folded


def _has_overlapping_quantified_atoms(pattern: str) -> bool:
    """True for 2+ quantified atoms with overlapping charsets (e.g. ``^[a]*a[a]*b$``)."""
    casei = _pattern_enables_casei(pattern)
    seen: list = []
    total_charset_size = 0
    i, n = 0, len(pattern)
    while i < n:
        c = pattern[i]
        if c in "^$":
            i += 1
            continue
        if c == "\\" and i + 1 < n and pattern[i + 1] in "bBAGzZ":
            # Zero-width assertion (\b/\B/\A/\Z/...): consumes nothing,
            # so it can neither overlap nor separate quantified atoms;
            # skip it like ^/$ instead of treating it as universal.
            i += 2
            continue
        if c == "\\" and i + 1 < n:
            charset, i = _decode_escape(pattern, i, in_class=False)
        elif c == "[":
            start = i + 1
            if start < n and pattern[start] == "^":
                start += 1
            if start < n and pattern[start] == "]":
                start += 1
            j = start
            while j < n:
                if pattern[j] == "\\":
                    j += 2
                    continue
                if pattern[j] == "]":
                    break
                j += 1
            if j >= n:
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
        if charset is not None:
            total_charset_size += len(charset)
            if total_charset_size > _MAX_TOTAL_CHARSET_SIZE:
                # Aggregate expansion budget exhausted: fail closed
                # instead of expanding every class in the pattern.
                return True
        # An atom overlaps a prior quantified atom ambiguously whether
        # this atom is quantified too (`[a]*[a]*`) or mandatory
        # (`[a]?a`, `a*a`): the same input can be partitioned either way.
        for prev in seen:
            if prev is None or charset is None or prev & charset:
                return True
        if quant:
            seen.append(charset)
        else:
            # A mandatory atom separates neighbours: quantified atoms on
            # either side cannot repartition across it (F-8).
            seen.clear()
    return False


def _has_adjacent_quantified_atoms(pattern: str) -> bool:
    """True for group-free catastrophic shapes like ``.*.*`` / ``a*a*``."""
    token_re = re.compile(
        r"(\\.|\\.|\[[^\]]*\]|[^\s\\.\[\]()*+?{}|^$])(\*|\+|\?|\{\d+(?:,\d*)?\})\??"
    )
    prev_atom = None
    prev_end = -1
    for m in token_re.finditer(pattern):
        atom = m.group(1)
        if (
            prev_atom is not None
            and m.start() == prev_end
            and (atom == prev_atom or atom == "." or prev_atom == ".")
        ):
            return True
        prev_atom, prev_end = atom, m.end()
    return False


_MATCH_TIMEOUT_SECONDS = 1.0
_stray_lock = threading.Lock()
_stray_active = False
_timed_out_keys: set = set()
_stray_patterns: set = set()
_MAX_STRAY_PATTERNS = 8
_inflight: dict = {}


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


def _child_search(pattern: str, flags: int, target: str, conn) -> None:
    try:
        conn.send(("ok", re.compile(pattern, flags).search(target) is not None))
    except BaseException as exc:
        with contextlib.suppress(Exception):
            conn.send(("err", f"{type(exc).__name__}: {exc}"))
    finally:
        with contextlib.suppress(Exception):
            conn.close()


def _search_bounded(compiled: re.Pattern, target: str) -> bool:
    """Search with a wall-clock bound (signal on main thread, else thread)."""
    if (
        threading.current_thread() is threading.main_thread()
        and hasattr(signal, "setitimer")
        and hasattr(signal, "getitimer")
    ):

        def _handler(signum, frame):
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
    # Trivial patterns (no quantifier anywhere) cannot backtrack
    # catastrophically; searching inline avoids a fork per call.
    if not any(ch in compiled.pattern for ch in "*+?{"):
        return compiled.search(target) is not None
    # Off the main thread a signal cannot interrupt the regex engine and
    # a thread cannot be killed, so run the search in a child process
    # that can be terminated on timeout. Concurrent searches for the
    # same (pattern, target) share one in-flight child and await its
    # result instead of timing out or spawning duplicates.
    import multiprocessing as mp

    global _stray_active
    key = (compiled.pattern, compiled.flags, target)
    with _stray_lock:
        if key in _timed_out_keys:
            raise _MatchTimeout("pattern previously timed out; not respawning worker")
        entry = _inflight.get(key)
        leader = entry is None
        if leader and (
            len(_inflight) >= _MAX_STRAY_PATTERNS
            or (
                compiled.pattern not in _stray_patterns
                and len(_stray_patterns) >= _MAX_STRAY_PATTERNS
            )
        ):
            raise _MatchTimeout("bounded search capacity exceeded")
        if leader:
            methods = mp.get_all_start_methods()
            ctx = mp.get_context("fork") if "fork" in methods else mp.get_context()
            parent_conn, child_conn = ctx.Pipe(duplex=False)
            proc = ctx.Process(
                target=_child_search,
                args=(compiled.pattern, compiled.flags, target, child_conn),
                daemon=True,
            )
            entry = {
                "proc": proc,
                "conn": parent_conn,
                "child_conn": child_conn,
                "event": threading.Event(),
                "result": {},
            }
            _inflight[key] = entry
            _stray_patterns.add(compiled.pattern)
            _stray_active = True
    assert entry is not None
    if leader:
        entry["proc"].start()
        with contextlib.suppress(Exception):
            entry["child_conn"].close()

        def _monitor(entry=entry, key=key) -> None:
            global _stray_active
            proc, conn = entry["proc"], entry["conn"]
            try:
                deadline = time.monotonic() + _MATCH_TIMEOUT_SECONDS + 1.0
                while True:
                    if conn.poll(0.05):
                        try:
                            kind, val = conn.recv()
                            entry["result"] = {"kind": kind, "val": val}
                        except Exception:
                            entry["result"] = {
                                "kind": "err",
                                "val": "search worker exited without a result",
                            }
                        break
                    if not proc.is_alive():
                        if conn.poll(0):
                            try:
                                kind, val = conn.recv()
                                entry["result"] = {"kind": kind, "val": val}
                            except Exception:
                                entry["result"] = {
                                    "kind": "err",
                                    "val": "search worker exited without a result",
                                }
                        elif proc.exitcode not in (0, None):
                            entry["result"] = {"kind": "timeout", "val": None}
                        else:
                            entry["result"] = {
                                "kind": "err",
                                "val": "search worker exited without a result",
                            }
                        break
                    if time.monotonic() >= deadline:
                        try:
                            proc.kill()
                        except Exception:
                            with contextlib.suppress(Exception):
                                proc.terminate()
                        entry["result"] = {"kind": "timeout", "val": None}
                        break
            finally:
                with contextlib.suppress(Exception):
                    proc.join(timeout=1.0)
                try:
                    if proc.is_alive():
                        proc.kill()
                        proc.join(timeout=1.0)
                except Exception:
                    pass
                with _stray_lock:
                    _inflight.pop(key, None)
                    if not any(k[0] == key[0] for k in _inflight):
                        _stray_patterns.discard(key[0])
                    _stray_active = bool(_inflight)
                entry["event"].set()

        threading.Thread(target=_monitor, daemon=True).start()
    if not entry["event"].wait(_MATCH_TIMEOUT_SECONDS):
        proc = entry["proc"]
        with contextlib.suppress(Exception):
            proc.terminate()
        try:
            proc.join(timeout=0.5)
            if proc.is_alive():
                proc.kill()
                proc.join(timeout=0.5)
        except Exception:
            pass
        raise _MatchTimeout
    res = entry["result"]
    if res.get("kind") == "timeout":
        with _stray_lock:
            if len(_timed_out_keys) > 128:
                _timed_out_keys.clear()
            _timed_out_keys.add(key)
        raise _MatchTimeout
    if res.get("kind") == "err":
        with _stray_lock:
            if len(_timed_out_keys) > 128:
                _timed_out_keys.clear()
            _timed_out_keys.add(key)
        raise RuntimeError(res.get("val") or "search worker failed")
    return bool(res.get("val"))


@lru_cache(maxsize=128)
def _compile_pattern(pattern: str) -> re.Pattern:
    if len(pattern) > _MAX_PATTERN_LENGTH:
        raise ValueError("session rule pattern exceeds maximum length")
    if _NESTED_QUANTIFIER_RE.search(pattern):
        raise ValueError(
            "session rule pattern contains a nested quantifier (ReDoS risk)"
        )
    if _has_overlapping_quantified_atoms(pattern):
        raise ValueError(
            "session rule pattern contains overlapping quantified atoms (ReDoS risk)"
        )
    if _has_adjacent_quantified_atoms(pattern):
        raise ValueError(
            "session rule pattern contains adjacent quantified atoms (ReDoS risk)"
        )
    if _has_multiple_unbounded_dot_quantifiers(pattern):
        raise ValueError(
            "session rule pattern contains multiple unbounded dot quantifiers (ReDoS risk)"
        )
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


def session_rule_approval_detail(rule: SessionRule) -> str:
    """Canonical detail an approver must see for this exact rule."""
    return json.dumps(rule.to_dict(), sort_keys=True)


def session_rule_approval_binding(rule: SessionRule) -> str:
    """Digest an approval must be bound to for this exact rule."""
    return hashlib.sha256(
        session_rule_approval_detail(rule).encode("utf-8")
    ).hexdigest()


def session_rules_approval_detail(rules) -> str:
    return json.dumps([rule.to_dict() for rule in rules], sort_keys=True)


def session_rules_approval_binding(rules) -> str:
    return hashlib.sha256(
        session_rules_approval_detail(rules).encode("utf-8")
    ).hexdigest()


rule_approval_detail = session_rule_approval_detail
rule_approval_binding = session_rule_approval_binding


def _validate_approval(
    candidate, subject, detail, binding, *, require_approved=False
) -> None:
    if candidate is None:
        raise PermissionError(f"no approved approval request for {subject!r}")
    if require_approved:
        state = getattr(candidate, "state", None)
        if state is not None and getattr(state, "value", str(state)) != "approved":
            raise PermissionError(f"no approved approval request for {subject!r}")
    cand_subject = getattr(candidate, "subject", None)
    if cand_subject is not None and cand_subject != subject:
        raise PermissionError(f"approval is bound to {cand_subject!r}, not {subject!r}")
    cand_binding = getattr(candidate, "binding", "") or ""
    if cand_binding != binding:
        raise PermissionError(
            f"approval is bound to a different payload for {subject!r}"
        )
    cand_detail = getattr(candidate, "detail", "") or ""
    if cand_detail != detail:
        raise PermissionError(f"approval detail does not describe {subject!r} payload")


def _require_approval(gate, subject, detail, binding, req_id=None) -> None:
    peeked = None
    peek_available = False
    if req_id and hasattr(gate, "get"):
        peeked = gate.get(req_id)
        peek_available = True
    elif hasattr(gate, "find_approved"):
        try:
            peeked = gate.find_approved(subject, binding=binding)
        except TypeError:
            peeked = gate.find_approved(subject)
        peek_available = True
    if peek_available:
        if peeked is None:
            raise PermissionError(f"no approved approval request for {subject!r}")
        _validate_approval(peeked, subject, detail, binding, require_approved=True)
    approved = None
    if hasattr(gate, "consume_approved"):
        approved = gate.consume_approved(subject, binding=binding, request_id=req_id)
    elif req_id and hasattr(gate, "consume"):
        approved = gate.consume(req_id, binding=binding)
    _validate_approval(approved, subject, detail, binding)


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
    allow_restricted: bool = False

    def tool_allowed(self, name: str) -> bool:
        """Deny wins; a non-empty allow list restricts to its members."""
        if name in self.deny_tools:
            return False
        if self.allow_tools:
            return name in self.allow_tools
        return not self.allow_restricted


class SessionRules:
    """An ordered rule set with evaluation."""

    def __init__(
        self, rules: list[SessionRule] | None = None, approval_gate=None, **kwargs
    ):
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None) or kwargs.pop(
                "approver_gate", None
            )
        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs.pop(key)
                break
        req_ids = kwargs.pop("approval_request_ids", None) or kwargs.pop(
            "approval_ids", None
        )
        if kwargs:
            raise TypeError(f"unknown SessionRules arguments: {sorted(kwargs)}")
        self._approval_gate = approval_gate
        self._rules: list[SessionRule] = []
        initial = list(rules or [])
        if initial and approval_gate is None:
            raise PermissionError(
                "initial session rules require an approved ApprovalGate request"
            )
        for idx, rule in enumerate(initial):
            copied = copy.deepcopy(rule)
            _compile_pattern(copied.pattern)
            if any(existing.name == copied.name for existing in self._rules):
                raise ValueError(f"a session rule named {copied.name!r} already exists")
            rule_req_id = None
            if isinstance(req_ids, dict):
                rule_req_id = req_ids.get(copied.name)
            elif isinstance(req_ids, (list, tuple)) and idx < len(req_ids):
                rule_req_id = req_ids[idx]
            elif req_id and len(initial) == 1:
                rule_req_id = req_id
            _require_approval(
                approval_gate,
                copied.name,
                session_rule_approval_detail(copied),
                session_rule_approval_binding(copied),
                rule_req_id,
            )
            self._rules.append(copied)

    def add(self, rule: SessionRule, **kwargs) -> None:
        kwargs.pop("approval_gate", None)
        kwargs.pop("gate", None)
        copied = copy.deepcopy(rule)
        if any(existing.name == copied.name for existing in self._rules):
            raise ValueError(f"a session rule named {copied.name!r} already exists")
        # Compile eagerly so a bad pattern fails at authoring time.
        _compile_pattern(copied.pattern)
        gate = getattr(self, "_approval_gate", None)
        if gate is None:
            raise PermissionError(
                "adding a session rule requires an approved ApprovalGate request"
            )
        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs[key]
                break
        _require_approval(
            gate,
            copied.name,
            session_rule_approval_detail(copied),
            session_rule_approval_binding(copied),
            req_id,
        )
        self._rules.append(copied)

    def remove(self, name: str, **kwargs) -> bool:
        kwargs.pop("approval_gate", None)
        kwargs.pop("gate", None)
        if not any(rule.name == name for rule in self._rules):
            return False
        gate = getattr(self, "_approval_gate", None)
        if gate is None:
            raise PermissionError(
                "removing a session rule requires an approved ApprovalGate request"
            )
        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs[key]
                break
        remaining = [rule for rule in self._rules if rule.name != name]
        _require_approval(
            gate,
            "session_rules",
            session_rules_approval_detail(remaining),
            session_rules_approval_binding(remaining),
            req_id,
        )
        self._rules = remaining
        return True

    def list(self) -> list[SessionRule]:
        return [copy.deepcopy(rule) for rule in self._rules]

    def evaluate(self, descriptor: dict) -> RuleEffects:
        effects = RuleEffects()
        allow_locked = False
        for rule in self._rules:
            if not rule.enabled:
                continue
            restricted_only = False
            try:
                matched = rule.matches(descriptor)
            except (TimeoutError, ValueError, re.error, RuntimeError, OSError):
                matched = True
                restricted_only = True
            if not matched:
                continue
            effects.matched.append(rule.name)
            effects.deny_tools.update(rule.deny_tools)
            if restricted_only:
                # Inconclusive match: fail closed. Deny every tool and
                # lock the allowlist empty so no later rule (matched
                # normally or not) can widen it back.
                effects.allow_tools.clear()
                effects.allow_restricted = True
                allow_locked = True
                continue
            for pin in rule.pin_context:
                if pin not in effects.pins:
                    effects.pins.append(pin)
            if rule.model_override:
                effects.model_override = rule.model_override
            if rule.allow_tools:
                if allow_locked or effects.allow_restricted:
                    effects.allow_tools.intersection_update(rule.allow_tools)
                else:
                    effects.allow_tools = set(rule.allow_tools)
                effects.allow_restricted = True
        return effects


class RuleStore(Protocol):
    def load(self) -> list[SessionRule]: ...

    def save(self, rules: list[SessionRule]) -> None: ...


def _gate_auth_key(gate):
    if gate is None:
        return None
    parts: list[str] = []
    tokens = getattr(gate, "_approver_tokens", None)
    if isinstance(tokens, dict):
        parts.extend(str(tokens[k]) for k in sorted(tokens, key=str) if tokens[k])
    decider = getattr(gate, "_decider_token", None)
    if decider:
        parts.append(str(decider))
    if not parts:
        return None
    return hashlib.sha256("\0".join(parts).encode("utf-8")).digest()


def _rules_auth_digest(rules, gate) -> str | None:
    key = _gate_auth_key(gate)
    if key is None:
        return None
    return hmac.new(
        key, session_rules_approval_detail(rules).encode("utf-8"), hashlib.sha256
    ).hexdigest()


class JsonRuleStore:
    """RuleStore over one JSON file (a missing file reads as empty)."""

    def __init__(self, path: Path, approval_gate=None, **kwargs):
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None) or kwargs.pop(
                "approver_gate", None
            )
        if kwargs:
            raise TypeError(f"unknown JsonRuleStore arguments: {sorted(kwargs)}")
        self._path = path
        self._approval_gate = approval_gate

    def load(self, **kwargs) -> list[SessionRule]:
        # Loading persisted policy is fail-closed: a gate-less store
        # must not resurrect rules written directly to the file.
        # (SessionRule construction itself stays pure data; the
        # approval boundary is add/remove/save/load.)
        if getattr(self, "_approval_gate", None) is None:
            raise PermissionError(
                "loading session rules requires a configured ApprovalGate"
            )
        if not self._path.exists():
            return []
        data = json.loads(self._path.read_text(encoding="utf-8"))
        if not isinstance(data, dict) or not isinstance(data.get("rules"), list):
            raise PermissionError(
                "persisted session rules lack a recorded approval digest; refusing to load bare rules"
            )
        rules = [SessionRule.from_dict(item) for item in data["rules"]]
        for rule in rules:
            _compile_pattern(rule.pattern)
        expected_digest = _rules_auth_digest(
            rules, getattr(self, "_approval_gate", None)
        )
        if (
            expected_digest is None
            or not hmac.compare_digest(
                str(data.get("binding", "")), session_rules_approval_binding(rules)
            )
            or not hmac.compare_digest(str(data.get("digest", "")), expected_digest)
        ):
            raise PermissionError(
                "persisted session rules do not match a recorded approval digest for this gate; refusing to load"
            )
        return rules

    def save(self, rules: list[SessionRule], **kwargs) -> None:
        kwargs.pop("approval_gate", None)
        kwargs.pop("gate", None)
        gate = getattr(self, "_approval_gate", None)
        if gate is None:
            raise PermissionError(
                "persisting session rules requires an approved ApprovalGate request"
            )
        rules = list(rules)
        if len({rule.name for rule in rules}) != len(rules):
            raise ValueError("duplicate session rule names in payload")
        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs[key]
                break
        for rule in rules:
            _compile_pattern(rule.pattern)
        if _gate_auth_key(gate) is None:
            raise PermissionError(
                "persisting session rules requires an ApprovalGate with a configured decider secret"
            )
        _require_approval(
            gate,
            "session_rules",
            session_rules_approval_detail(rules),
            session_rules_approval_binding(rules),
            req_id,
        )
        payload = (
            json.dumps(
                {
                    "rules": [rule.to_dict() for rule in rules],
                    "binding": session_rules_approval_binding(rules),
                    "digest": _rules_auth_digest(rules, gate),
                },
                indent=2,
            )
            + "\n"
        )
        directory = self._path.parent
        directory.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(dir=str(directory), suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write(payload)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(tmp_name, self._path)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(tmp_name)
            raise
        try:
            dir_fd = os.open(str(directory), os.O_RDONLY)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError:
            pass


__all__ = [
    "JsonRuleStore",
    "RuleEffects",
    "RuleStore",
    "SessionRule",
    "SessionRules",
    "rule_approval_binding",
    "rule_approval_detail",
    "session_rule_approval_binding",
    "session_rule_approval_detail",
    "session_rules_approval_binding",
    "session_rules_approval_detail",
]
