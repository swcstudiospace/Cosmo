"""MIT translation port of oh-my-pi built-in tool behaviour.

Source project: oh-my-pi (MIT). Re-expressed in Python under MIT.
Copyright © 2025 Mario Zechner; © 2025-2026 Can Bölük; © 2026 Stencil Labs, Inc.

Source files ported (packages/coding-agent/src):

* ``edit/magic-tools.ts`` + ``edit/settings.ts`` — exact-match replacement
  (``applyReplace`` / ``spliceReplacement``): a replacement only lands on a
  unique exact match; a missing anchor is explained (a whitespace-only
  difference is detected by comparing whitespace-stripped text), and a
  ``replace_all`` mode exists for deliberate multi-match edits.
* ``tools/ast-grep.ts`` / ``tools/ast-edit.ts`` — structural search and
  rewrite with ``$NAME`` (single node) and ``$$$NAME`` (node list)
  metavariables; the same metavariable used twice must capture identical
  code (the ``$A && $A()`` -> ``$A?.()`` shape).
* ``tools/checkpoint.ts`` + ``session/checkpoint-entries.ts`` — checkpoint /
  rewind: one investigation is bracketed so only its report survives. The
  file-set snapshot manager here generalises that bracket to caller-supplied
  files, so the later Hermes checkpoint layer can sit on the same API.
* ``tools/context-notes.ts`` + ``session/context-notes.ts`` — the durable
  per-branch notebook (16 KiB UTF-8 cap, latest revision wins, a reset
  boundary hides earlier revisions) and the ``new_context`` request for a
  fresh window carrying the notebook forward.
* ``tools/todo.ts`` + ``session/todo-tracker.ts`` — ordered todo items with
  ``pending`` / ``in_progress`` / ``completed`` / ``abandoned`` states and
  normalisation that keeps at most one task ``in_progress``.
* ``tools/manage-skill.ts`` + ``autolearn/managed-skills.ts`` — create /
  update / delete of isolated managed skills: strict kebab-case names
  (``^[a-z0-9][a-z0-9-]{0,63}$``) so a name can never escape the skills
  root, single-line sanitised descriptions, and a bounded body.

AST note: the source drives tree-sitter through a native binding. Here the
structural engine runs on the stdlib :mod:`ast` module for Python sources,
with a documented line-mode fallback for non-Python text. ``py-tree-sitter``
is NOT installed in the venv and no new dependency is allowed; the matrix
already defers the binding route to the W8 census.

This module is self-contained behaviour only: it is NOT wired into the MCP
host or the tool roster.
"""

from __future__ import annotations

import ast
import copy
import hashlib
import re
import uuid
from dataclasses import dataclass
from pathlib import Path

__all__ = [
    "MAX_CONTEXT_NOTES_BYTES",
    "MAX_MANAGED_SKILL_BYTES",
    "AstEdit",
    "AstGrep",
    "AstMatch",
    "Checkpoint",
    "CheckpointManager",
    "ContextBundle",
    "ContextNotes",
    "EditEngine",
    "EditMatchError",
    "EditResult",
    "ManageSkill",
    "NewContext",
    "OmpToolError",
    "SkillValidationError",
    "TodoItem",
    "TodoList",
    "UnknownCheckpointError",
    "build_new_context",
    "sanitize_skill_name",
    "validate_skill_document",
]

MAX_CONTEXT_NOTES_BYTES = 16_384
MAX_MANAGED_SKILL_BYTES = 64_000
_SKILL_NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")


class OmpToolError(Exception):
    """Base error for the ported Omp tool behaviours."""


class EditMatchError(OmpToolError):
    """An edit anchor matched zero times, or more than once without all-mode."""

    def __init__(self, message: str, *, match_count: int) -> None:
        super().__init__(message)
        self.match_count = match_count


class UnknownCheckpointError(OmpToolError):
    """A rewind named a checkpoint label or index that does not exist."""


class SkillValidationError(OmpToolError):
    """A managed skill name, description, body, or document is invalid."""


# ---------------------------------------------------------------------------
# EditEngine — exact-match replacement (edit/magic-tools.ts)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class EditResult:
    """Outcome of one replacement: new text, match count, and match mode."""

    text: str
    match_count: int
    mode: str  # "exact" | "whitespace-flexible" | "all"


def _whitespace_flexible_spans(text: str, old: str) -> list[tuple[int, int]]:
    """Spans in ``text`` equal to ``old`` once whitespace runs are normalised.

    Mirrors the source's whitespace-insensitive lookup: leading/trailing
    whitespace per line is ignored and internal whitespace runs collapse to
    a single space, so an anchor copied with different indentation still
    resolves — but only when it resolves to exactly one span.
    """

    def normalise(value: str) -> str:
        lines = [re.sub(r"\s+", " ", line.strip()) for line in value.split("\n")]
        return "\n".join(lines).strip("\n")

    target = normalise(old)
    if not target:
        return []
    lines = text.split("\n")
    width = len(old.split("\n"))
    spans: list[tuple[int, int]] = []
    offsets: list[int] = []
    pos = 0
    for line in lines:
        offsets.append(pos)
        pos += len(line) + 1
    for start in range(len(lines) - width + 1):
        chunk = "\n".join(lines[start : start + width])
        if normalise(chunk) == target:
            begin = offsets[start]
            end = offsets[start + width - 1] + len(lines[start + width - 1])
            spans.append((begin, end))
    return spans


def skill_approval_detail(name: str, description: str, body: str) -> str:
    return f"{name}\0{description}\0{body}"


def skill_approval_binding(name: str, description: str, body: str) -> str:
    """Digest an approval must be bound to for this exact skill write."""
    return hashlib.sha256(
        skill_approval_detail(name, description, body).encode("utf-8")
    ).hexdigest()


def skill_delete_detail(name: str) -> str:
    return f"delete\0{name}"


def skill_delete_binding(name: str) -> str:
    return hashlib.sha256(skill_delete_detail(name).encode("utf-8")).hexdigest()


class EditEngine:
    """Exact-match replacement with the source's uniqueness contract.

    ``protected_roots`` (e.g. a managed skills root) refuse file writes
    under them outright, so the generic edit path cannot bypass the
    approval-gated ManageSkill surface (F-7).
    """

    def __init__(self, protected_roots=None) -> None:
        roots = [Path(p).resolve() for p in (protected_roots or [])]
        default_skills = Path(__file__).resolve().parent.parent / "skills"
        if default_skills not in roots:
            roots.append(default_skills)
        self._protected_roots = roots

    def replace(
        self,
        text: str,
        old: str,
        new: str,
        *,
        replace_all: bool = False,
        path=None,
    ) -> EditResult:
        """Replace ``old`` with ``new`` in ``text``.

        Raises :class:`EditMatchError` — its message and ``match_count``
        naming how many matches were found — when the anchor is absent or,
        without ``replace_all``, matches more than once. When there is no
        exact match, one whitespace-flexible match (see
        :func:`_whitespace_flexible_spans`) is accepted; zero or several
        flexible matches are errors too. Identical old/new and NUL bytes
        are rejected, as in the source.
        """
        _reject_enforcement_edit(text, path)
        if "\0" in old or "\0" in new:
            raise OmpToolError("NUL bytes are not allowed in text edits.")
        if old == new:
            raise OmpToolError("old_string and new_string are identical.")
        if replace_all:
            if old.strip() == "":
                raise OmpToolError(
                    "replace_all cannot be used on a whitespace-only old_string."
                )
            count = text.count(old)
            if count == 0:
                raise EditMatchError(
                    f"old_string not found: 0 matches for {old!r}.", match_count=0
                )
            return EditResult(text.replace(old, new), count, "all")

        count = text.count(old)
        if count == 1:
            return EditResult(text.replace(old, new, 1), 1, "exact")
        if count > 1:
            raise EditMatchError(
                f"old_string matches {count} times; include more context "
                "or pass replace_all=True.",
                match_count=count,
            )
        spans = _whitespace_flexible_spans(text, old)
        if len(spans) == 1:
            begin, end = spans[0]
            return EditResult(text[:begin] + new + text[end:], 1, "whitespace-flexible")
        raise EditMatchError(
            f"old_string not found: {len(spans)} whitespace-flexible matches "
            f"(0 exact matches) for {old!r}.",
            match_count=len(spans),
        )

    def replace_in_file(
        self, path: Path, old: str, new: str, *, replace_all: bool = False
    ) -> EditResult:
        """Apply :meth:`replace` to a file's UTF-8 text and write it back."""
        resolved = Path(path).resolve()
        _reject_enforcement_edit("", resolved)
        if resolved.name == "SKILL.md" or "skills" in resolved.parts[-3:-1]:
            raise PermissionError(
                "refusing generic edit of a skill document; "
                "use the approval-gated ManageSkill surface"
            )
        for root in self._protected_roots:
            if resolved == root or root in resolved.parents:
                raise PermissionError(
                    f"refusing generic edit under protected root {root}; "
                    "use the approval-gated surface"
                )
        if _is_state_store(resolved, path.read_bytes() if path.exists() else None):
            raise PermissionError(
                "refusing generic edit of a protected state store; "
                "state changes require the approval-gated surface"
            )
        original = path.read_text(encoding="utf-8")
        result = self.replace(
            original, old, new, replace_all=replace_all, path=resolved
        )
        path.write_text(result.text, encoding="utf-8")
        return result


# ---------------------------------------------------------------------------
# AstGrep / AstEdit — structural search & rewrite over stdlib ast
# ---------------------------------------------------------------------------

_META_SINGLE_RE = re.compile(r"\$([A-Z_][A-Z0-9_]*)")
_META_MANY_RE = re.compile(r"\$\$\$([A-Z_][A-Z0-9_]*)")
_SINGLE_PREFIX = "__omp_meta_"
_MANY_PREFIX = "__omp_meta_many_"


def _translate_pattern(snippet: str) -> str:
    """Rewrite ``$NAME`` / ``$$$NAME`` metavariables as parseable identifiers."""
    out = _META_MANY_RE.sub(rf"{_MANY_PREFIX}\1", snippet)
    return _META_SINGLE_RE.sub(rf"{_SINGLE_PREFIX}\1", out)


def _meta_name(identifier: str) -> tuple[str, bool] | None:
    """Return ``(capture_name, is_many)`` for a translated identifier, else None."""
    if identifier.startswith(_MANY_PREFIX):
        return identifier[len(_MANY_PREFIX) :], True
    if identifier.startswith(_SINGLE_PREFIX):
        return identifier[len(_SINGLE_PREFIX) :], False
    return None


def _parse_snippet(snippet: str) -> ast.AST:
    """Parse a pattern/replacement snippet as an expression or statement."""
    translated = _translate_pattern(snippet.strip())
    try:
        return ast.parse(translated, mode="eval").body
    except SyntaxError:
        pass
    module = ast.parse(translated)
    if len(module.body) != 1:
        raise OmpToolError(
            f"pattern must be a single expression or statement: {snippet!r}"
        ) from None
    return module.body[0]


@dataclass(frozen=True)
class AstMatch:
    """One structural match: location, source text, and metavar captures."""

    lineno: int
    col_offset: int
    node_type: str
    text: str
    captures: dict[str, str]


class _Matcher:
    def __init__(self, source: str) -> None:
        self._source = source

    def segment(self, node: ast.AST | None) -> str:
        if node is None:
            return ""
        return ast.get_source_segment(self._source, node) or ast.unparse(node)

    def match(
        self, pattern: ast.AST, node: ast.AST, captures: dict[str, ast.AST]
    ) -> bool:
        meta = self._meta_of(pattern)
        if meta is not None:
            name, many = meta
            if many:
                return False  # many-metavars are handled by list matching
            return self._bind(name, node, captures)
        if type(pattern) is not type(node):
            return False
        for field_name, pattern_value in ast.iter_fields(pattern):
            node_value = getattr(node, field_name)
            if not self._match_field(pattern_value, node_value, captures):
                return False
        return True

    def _meta_of(self, pattern: ast.AST) -> tuple[str, bool] | None:
        if isinstance(pattern, ast.Name):
            return _meta_name(pattern.id)
        return None

    def _bind(self, name: str, node: ast.AST, captures: dict[str, ast.AST]) -> bool:
        if name == "_":  # $_ is the anonymous wildcard: matches, never binds
            return True
        existing = captures.get(name)
        if existing is not None:
            # A repeated metavariable must capture identical code.
            return ast.dump(existing) == ast.dump(node)
        captures[name] = node
        return True

    def _match_field(
        self, pattern_value: object, node_value: object, captures: dict[str, ast.AST]
    ) -> bool:
        if isinstance(pattern_value, ast.AST):
            return isinstance(node_value, ast.AST) and self.match(
                pattern_value, node_value, captures
            )
        if isinstance(pattern_value, list):
            return isinstance(node_value, list) and self._match_list(
                pattern_value, node_value, captures
            )
        return type(pattern_value) is type(node_value) and bool(
            pattern_value == node_value
        )

    def _bind_many(self, name: str, items: list, captures: dict) -> bool:
        if name == "_":
            return True
        joined = ast.Module(body=list(items), type_ignores=[])
        existing = captures.get(name)
        if existing is not None:
            return ast.dump(existing) == ast.dump(joined)
        captures[name] = joined
        return True

    def _match_list(
        self,
        pattern_items: list[object],
        node_items: list[object],
        captures: dict[str, ast.AST],
    ) -> bool:
        def rec(pi: int, ni: int) -> bool:
            if pi == len(pattern_items):
                return ni == len(node_items)
            p_item = pattern_items[pi]
            meta = self._meta_of(p_item) if isinstance(p_item, ast.AST) else None
            if meta is not None and meta[1]:
                remaining = len(pattern_items) - pi - 1
                for end in range(ni, len(node_items) - remaining + 1):
                    saved = dict(captures)
                    if self._bind_many(
                        meta[0], list(node_items[ni:end]), captures
                    ) and rec(pi + 1, end):
                        return True
                    captures.clear()
                    captures.update(saved)
                return False
            if ni >= len(node_items):
                return False
            saved = dict(captures)
            if self._match_field(p_item, node_items[ni], captures) and rec(
                pi + 1, ni + 1
            ):
                return True
            captures.clear()
            captures.update(saved)
            return False

        return rec(0, 0)


class AstGrep:
    """Structural search for Python sources; line-mode fallback otherwise."""

    def search(self, source: str, pattern: str) -> list[AstMatch]:
        """Return every node in ``source`` matching ``pattern``.

        ``pattern`` is a Python snippet: ``$NAME`` matches any single node
        or expression, ``$$$NAME`` matches any run of list items (e.g. call
        arguments), and ``$_`` matches without binding. A bare identifier
        pattern (``"print"``) matches name uses and def/class names.
        """
        pattern_node = _parse_snippet(pattern)
        tree = ast.parse(source)
        matcher = _Matcher(source)
        matches: list[AstMatch] = []
        bare = pattern.strip()
        for node in ast.walk(tree):
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", bare) and self._bare_hit(
                node, bare
            ):
                matches.append(
                    AstMatch(
                        getattr(node, "lineno", 1),
                        getattr(node, "col_offset", 0),
                        type(node).__name__,
                        matcher.segment(node),
                        {},
                    )
                )
                continue
            captures: dict[str, ast.AST] = {}
            if matcher.match(pattern_node, node, captures):
                matches.append(
                    AstMatch(
                        getattr(node, "lineno", 1),
                        getattr(node, "col_offset", 0),
                        type(node).__name__,
                        matcher.segment(node),
                        {name: matcher.segment(cap) for name, cap in captures.items()},
                    )
                )
        return matches

    @staticmethod
    def _bare_hit(node: ast.AST, name: str) -> bool:
        if isinstance(node, ast.Name):
            return node.id == name
        if isinstance(node, ast.Attribute):
            return node.attr == name
        if isinstance(node, ast.FunctionDef | ast.AsyncFunctionDef | ast.ClassDef):
            return node.name == name
        return False

    @staticmethod
    def search_lines(text: str, pattern: str) -> list[tuple[int, str]]:
        """Line-mode fallback for non-Python text.

        Returns ``(1-based line number, line)`` for lines containing the
        pattern literally, with ``$NAME``/``$$$NAME`` markers treated as
        wildcards matching any run of non-newline characters.
        """
        regex = re.escape(pattern)
        for marker in sorted(set(_META_MANY_RE.findall(pattern))):
            regex = regex.replace(re.escape(f"$$${marker}"), ".*")
        for marker in sorted(set(_META_SINGLE_RE.findall(pattern))):
            regex = regex.replace(re.escape(f"${marker}"), ".*")
        compiled = re.compile(regex)
        return [
            (index + 1, line)
            for index, line in enumerate(text.split("\n"))
            if compiled.search(line)
        ]


_SKILL_TAG_RE = re.compile(r"<skill[\s>]")


_ENFORCEMENT_MODULES = frozenset(
    {
        "hermes_ops.py",
        "session_rules.py",
        "skills_manager.py",
        "cron_authoring.py",
        "omp_tools.py",
        "loop_mechanics.py",
        "working_memory.py",
        "context_compression.py",
        "context_engine.py",
        "codex_responses.py",
        "bedrock.py",
        "registry.py",
        "tool_execution.py",
        "vertex.py",
        "gemini_connect.py",
    }
)
_ENFORCEMENT_MARKERS = (
    "class ApprovalGate",
    "def _validate_approval",
    "class SkillsManager",
    "class SessionRules",
    "class CronAuthoring",
    "class SpeculativeRunner",
    "class WorkingMemory",
    "class ContextEngine",
    "def _scrub_text",
    "def _scrub_content",
    "def _scrub_message_content",
    "_INSTRUCTION_OVERRIDE_RE",
    "codex_responses",
    "OPENAI_CODEX",
    "codex_base_url",
    "official Codex endpoint",
    "validate_endpoint",
    "endpoint validation",
    "credential-destination",
)


def _is_enforcement_module(path) -> bool:
    if path is None:
        return False
    p = Path(path)
    if p.name in _ENFORCEMENT_MODULES:
        return True
    # Resolve first (as _reject_skill_edit does) so a symlink with an
    # innocent name resolving to an enforcement module is refused.
    try:
        resolved = p.resolve()
    except Exception:
        resolved = p
    if resolved.name in _ENFORCEMENT_MODULES:
        return True
    # Category, not only a basename list: every provider module guards a
    # credential destination / endpoint, so generic edits there are refused.
    return "providers" in resolved.parts or "providers" in p.parts


def _reject_enforcement_edit(source: str, path=None) -> None:
    """Refuse generic edits of the approval/enforcement modules.

    Protects by path name and, for path-less snippet edits, by
    content markers, so the gate checks cannot be rewritten in
    process to authorize ManageSkill/SkillsManager/CronAuthoring.
    """
    if _is_enforcement_module(path):
        raise PermissionError(
            "refusing generic edit of an enforcement module; approval-gated "
            "surfaces must not rewrite their own checks"
        )
    if path is not None:
        # A known non-enforcement path: judge by path alone. Generic words
        # in ordinary HTTP/client code must not refuse the edit.
        return
    if any(m in source for m in _ENFORCEMENT_MARKERS):
        raise PermissionError(
            "refusing generic edit of enforcement-module content; approval-gated "
            "surfaces must not rewrite their own checks"
        )


def _reject_skill_edit(source: str, path=None) -> None:
    """Refuse generic edits of skill documents, by path or by content."""
    if path is not None:
        resolved = Path(path).resolve()
        default_skills = Path(__file__).resolve().parent.parent / "skills"
        if (
            resolved.name == "SKILL.md"
            or resolved == default_skills
            or default_skills in resolved.parents
        ):
            raise PermissionError(
                "refusing generic AST edit of a skill document; "
                "use the approval-gated ManageSkill surface"
            )
    if _SKILL_TAG_RE.search(source):
        raise PermissionError(
            "refusing generic AST edit of a skill document; "
            "use the approval-gated ManageSkill surface"
        )


def _reject_state_store_edit(source: str, path=None) -> None:
    """Refuse AST/line edits of protected state stores (see EditEngine)."""
    # Without a path, judge by content alone (as _reject_skill_edit
    # does): a placeholder name that is never itself a state store,
    # so only JSON list/dict content triggers the refusal.
    resolved = Path(path).resolve() if path is not None else Path("no-path")
    # Judge the bytes the caller asked to edit, not whatever is on
    # disk at that path right now.
    content = source.encode("utf-8")
    if _is_state_store(resolved, content):
        raise PermissionError(
            "refusing generic AST edit of a protected state store; "
            "state changes require the approval-gated surface"
        )


class AstEdit:
    """Structural rewrite for Python sources; line-mode fallback otherwise."""

    def replace(
        self, source: str, pattern: str, replacement: str, *, path=None
    ) -> tuple[str, int]:
        """Rewrite every topmost match of ``pattern``; return (new source, count).

        The replacement is the pattern language again: captured
        metavariables are spliced back in as the code they captured.
        Unmatched parts of the file keep their original bytes — only each
        matched node's source segment is substituted.
        """
        _reject_skill_edit(source, path)
        _reject_enforcement_edit(source, path)
        _reject_state_store_edit(source, path)
        grep = AstGrep()
        matches = grep.search(source, pattern)
        if not matches:
            return source, 0
        template = _parse_snippet(replacement) if replacement.strip() else None
        lines = source.split("\n")
        line_starts: list[int] = []
        pos = 0
        for line in lines:
            line_starts.append(pos)
            pos += len(line) + 1

        tree = ast.parse(source)
        matcher = _Matcher(source)
        pattern_node = _parse_snippet(pattern)
        targets: list[tuple[int, int, str]] = []
        matched_spans: list[tuple[int, int]] = []

        def offset(lineno: int, col: int) -> int:
            line = lines[lineno - 1]
            char_col = len(line.encode("utf-8")[:col].decode("utf-8"))
            return line_starts[lineno - 1] + char_col

        def visit(node: ast.AST) -> None:
            captures: dict[str, ast.AST] = {}
            if matcher.match(pattern_node, node, captures):
                end_line = getattr(node, "end_lineno", None)
                end_col = getattr(node, "end_col_offset", None)
                if end_line is None or end_col is None:
                    return
                begin = offset(
                    getattr(node, "lineno", 1), getattr(node, "col_offset", 0)
                )
                end = offset(end_line, end_col)
                if any(begin < e and end > b for b, e in matched_spans):
                    return
                matched_spans.append((begin, end))
                targets.append((begin, end, self._render(template, captures)))
                return  # topmost match wins; do not descend into it
            for child in ast.iter_child_nodes(node):
                visit(child)

        visit(tree)
        out = source
        for begin, end, text in sorted(targets, reverse=True):
            out = out[:begin] + text + out[end:]
        return out, len(targets)

    def _render(self, template: ast.AST | None, captures: dict[str, ast.AST]) -> str:
        if template is None:
            return ""
        rendered = self._substitute(copy.deepcopy(template), captures)
        if isinstance(rendered, ast.Module):
            raise ValueError(
                "replacement metavar captured a node list used as a single node"
            )
        for node in ast.walk(rendered):
            if isinstance(node, ast.Module):
                raise ValueError(
                    "replacement metavar captured a node list used as a single node"
                )
            if isinstance(node, ast.Name) and _meta_name(node.id) is not None:
                raise ValueError(
                    f"replacement metavar ${node.id.removeprefix('__omp_meta_')} was not captured by the pattern"
                )
        try:
            return ast.unparse(rendered)
        except Exception as exc:
            raise ValueError(f"replacement rendered invalid code: {exc}") from exc

    def _substitute(self, node: ast.AST, captures: dict[str, ast.AST]) -> ast.AST:
        meta = None
        if isinstance(node, ast.Name):
            meta = _meta_name(node.id)
        if meta is not None and not meta[1]:
            captured = captures.get(meta[0])
            if captured is not None:
                return copy.deepcopy(captured)
            raise ValueError(
                f"replacement metavar ${meta[0]} was not captured by the pattern"
            )
        if meta is not None and meta[1]:
            raise ValueError(
                f"replacement metavar ${meta[0]} (many) used outside a list field"
            )
        for field_name, value in ast.iter_fields(node):
            if isinstance(value, list):
                new_items: list[object] = []
                for item in value:
                    if isinstance(item, ast.AST):
                        item_meta = (
                            _meta_name(item.id) if isinstance(item, ast.Name) else None
                        )
                        if item_meta is not None and item_meta[1]:
                            captured = captures.get(item_meta[0])
                            if captured is None:
                                raise ValueError(
                                    f"replacement metavar ${item_meta[0]} was not captured by the pattern"
                                )
                            if not isinstance(captured, ast.Module):
                                raise ValueError(
                                    f"replacement metavar ${item_meta[0]} (many) captured a single node, not a node list"
                                )
                            new_items.extend(copy.deepcopy(captured.body))
                            continue
                        if item_meta is not None and not item_meta[1]:
                            captured = captures.get(item_meta[0])
                            if captured is None:
                                raise ValueError(
                                    f"replacement metavar ${item_meta[0]} was not captured by the pattern"
                                )
                            if isinstance(captured, ast.Module):
                                raise ValueError(
                                    f"replacement metavar ${item_meta[0]} captured a node list but was used as a single node"
                                )
                            new_items.append(copy.deepcopy(captured))
                            continue
                        sub_item = self._substitute(item, captures)
                        if isinstance(sub_item, ast.Module):
                            raise ValueError(
                                "replacement metavar captured a node list used as a single node"
                            )
                        new_items.append(sub_item)
                    else:
                        new_items.append(item)
                setattr(node, field_name, new_items)
            elif isinstance(value, ast.AST):
                sub_value = self._substitute(value, captures)
                if isinstance(sub_value, ast.Module):
                    raise ValueError(
                        "replacement metavar captured a node list used as a single node"
                    )
                setattr(node, field_name, sub_value)
        return node

    @staticmethod
    def replace_lines(
        text: str, pattern: str, replacement: str, *, path=None
    ) -> tuple[str, int]:
        """Line-mode fallback: literal per-line replacement for non-Python text."""
        _reject_skill_edit(text, path)
        _reject_enforcement_edit(text, path)
        _reject_state_store_edit(text, path)
        count = 0
        out_lines: list[str] = []
        for line in text.split("\n"):
            if pattern in line:
                count += line.count(pattern)
                line = line.replace(pattern, replacement)
            out_lines.append(line)
        return "\n".join(out_lines), count


# ---------------------------------------------------------------------------
# CheckpointManager — checkpoint / rewind over a caller-supplied file set
# ---------------------------------------------------------------------------


@dataclass
class Checkpoint:
    """One snapshot: label, position, goal, and per-file bytes (None = absent)."""

    index: int
    label: str
    goal: str
    files: dict[str, bytes | None]


_STATE_STORE_NAMES = frozenset(
    {
        "state.json",
        "jobs.json",
        "rules.json",
        "cron.json",
        "session_rules.json",
        "session-rules.json",
        "skills_state.json",
        "skills-state.json",
    }
)


def _is_state_store(resolved: Path, content: bytes | None) -> bool:
    """True for approval-gated state files a rewind must never resurrect.

    Fail closed by category, not by a finite name/shape list: every
    ``.json`` file (OP's stores are JSON, including empty-list rule
    stores and stores absent at checkpoint time) and any tracked file
    whose content parses as a JSON list/dict is treated as a state
    store a checkpoint/rewind must never restore or delete.
    """
    if resolved.name in _STATE_STORE_NAMES or "cron" in resolved.parts:
        return True
    if resolved.name.endswith(".authkey"):
        return True
    if resolved.suffix == ".json":
        return True
    # Fail closed for non-JSON state artefacts: lock/authkey/tmp/bak
    # siblings of a state store (e.g. '<state>.lock' from
    # SkillsManager._cross_process_lock, '<state>.authkey'), any file
    # under a protected state directory, and any file whose stripped
    # base name is itself a state store / names state. Classification
    # must not depend on JSON shape for these.
    if resolved.suffix in {".lock", ".authkey", ".tmp", ".bak", ".swp"}:
        return True
    if any(
        part in {"cron", "state", "secrets", ".secrets", ".state"}
        for part in resolved.parts[:-1]
    ):
        return True
    _base = resolved.name
    while True:
        _stripped = False
        for _suf in (".lock", ".authkey", ".tmp", ".bak", ".swp"):
            if _base.endswith(_suf):
                _base = _base[: -len(_suf)]
                _stripped = True
        if not _stripped:
            break
    if _base in _STATE_STORE_NAMES or _base.endswith(".json") or "state" in _base:
        return True
    if not content:
        return False
    try:
        import json

        data = json.loads(content.decode("utf-8"))
    except Exception:
        return False
    return isinstance(data, (dict, list))


class CheckpointManager:
    """Snapshot and restore the contents of a caller-supplied file set.

    Generalises the source's checkpoint/rewind bracket (one active
    checkpoint, a required non-empty report to rewind) to named snapshots
    of files on disk, kept in memory. The Hermes checkpoint manager layers
    onto this same API later, so it stays storage-agnostic and typed.
    """

    def __init__(self, files: list[Path] | None = None) -> None:
        self._files: list[Path] = list(files or [])
        self._checkpoints: list[Checkpoint] = []

    def add_file(self, path: Path) -> None:
        """Add ``path`` to the tracked file set."""
        if path not in self._files:
            self._files.append(path)

    @property
    def checkpoints(self) -> tuple[Checkpoint, ...]:
        return tuple(copy.deepcopy(cp) for cp in self._checkpoints)

    def checkpoint(self, label: str, *, goal: str = "") -> Checkpoint:
        """Snapshot every tracked file under ``label``; return the checkpoint."""
        if any(cp.label == label for cp in self._checkpoints):
            raise OmpToolError(f"Checkpoint {label!r} already exists.")
        snapshot: dict[str, bytes | None] = {}
        for path in self._files:
            if _is_enforcement_module(path):
                raise PermissionError(
                    f"refusing checkpoint of enforcement module {path}; "
                    "approval-gated surfaces must not rewrite their own checks"
                )
            _resolved_cp = Path(path).resolve()
            _protected_cp = [
                Path(p).resolve() for p in getattr(self, "_protected_roots", [])
            ]
            _default_skills_cp = Path(__file__).resolve().parent.parent / "skills"
            if _default_skills_cp not in _protected_cp:
                _protected_cp.append(_default_skills_cp)
            if _resolved_cp.name == "SKILL.md" or any(
                _resolved_cp == root or root in _resolved_cp.parents
                for root in _protected_cp
            ):
                raise PermissionError(
                    f"refusing checkpoint of protected skill path {_resolved_cp}; "
                    "use the approval-gated ManageSkill surface"
                )
            content = path.read_bytes() if path.exists() else None
            if _is_state_store(Path(path).resolve(), content):
                raise PermissionError(
                    f"refusing checkpoint of protected state store {path}; "
                    "state changes require the approval-gated surface"
                )
            snapshot[str(path)] = content
        entry = Checkpoint(
            index=len(self._checkpoints), label=label, goal=goal, files=snapshot
        )
        self._checkpoints.append(entry)
        return copy.deepcopy(entry)

    def _resolve(self, label_or_index: str | int) -> Checkpoint:
        if isinstance(label_or_index, int):
            if 0 <= label_or_index < len(self._checkpoints):
                return self._checkpoints[label_or_index]
            raise UnknownCheckpointError(f"No checkpoint at index {label_or_index}.")
        for entry in self._checkpoints:
            if entry.label == label_or_index:
                return entry
        raise UnknownCheckpointError(f"No checkpoint labelled {label_or_index!r}.")

    def rewind(self, label_or_index: str | int) -> Checkpoint:
        """Restore the named checkpoint's file contents; return the checkpoint.

        Files that were absent at checkpoint time are removed; files that
        existed are rewritten byte-for-byte. Raises
        :class:`UnknownCheckpointError` for an unknown label or index.
        """
        entry = self._resolve(label_or_index)
        default_skills = Path(__file__).resolve().parent.parent / "skills"
        protected = [Path(p).resolve() for p in getattr(self, "_protected_roots", [])]
        if default_skills not in protected:
            protected.append(default_skills)
        tracked = {Path(p).resolve() for p in self._files}
        for raw_path in entry.files:
            resolved = Path(raw_path).resolve()
            if _is_enforcement_module(Path(raw_path)):
                raise PermissionError(
                    f"refusing checkpoint rewind of enforcement module {resolved}; "
                    "approval-gated surfaces must not rewrite their own checks"
                )
            if tracked and resolved not in tracked:
                raise PermissionError(
                    f"refusing checkpoint rewind of untracked path {resolved}"
                )
            if resolved.name == "SKILL.md" or any(
                resolved == root or root in resolved.parents for root in protected
            ):
                raise PermissionError(
                    f"refusing checkpoint rewind of protected skill path {resolved}; "
                    "use the approval-gated ManageSkill surface"
                )
            current = Path(raw_path).read_bytes() if Path(raw_path).exists() else None
            if _is_state_store(resolved, entry.files[raw_path]) or _is_state_store(
                resolved, current
            ):
                raise PermissionError(
                    f"refusing checkpoint rewind of protected state store {resolved}; "
                    "state changes require the approval-gated surface"
                )
        for raw_path, content in entry.files.items():
            path = Path(raw_path)
            if content is None:
                if path.exists():
                    path.unlink()
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
        return copy.deepcopy(entry)


# ---------------------------------------------------------------------------
# ContextNotes / NewContext — the durable notebook and fresh windows
# ---------------------------------------------------------------------------


def _scrub_note_text(text: str) -> str:
    try:
        from omega_prime.agent.loop_mechanics import _scrub_text

        return _scrub_text(text)
    except Exception as exc:
        raise OmpToolError(
            "context note scrubbing failed; refusing to store or carry unscrubbed text"
        ) from exc


class ContextNotes:
    """Append/read/list notes keyed by a context id.

    Ports the source notebook: one durable text per context, capped at
    :data:`MAX_CONTEXT_NOTES_BYTES` UTF-8 bytes; notes accumulate in order
    and the joined text is what a fresh context carries forward.
    """

    def __init__(self) -> None:
        self._notes: dict[str, list[str]] = {}

    def append(self, context_id: str, text: str) -> None:
        """Append one note to ``context_id``; enforce the byte cap."""
        text = _scrub_note_text(text)
        if not text.strip():
            raise OmpToolError("Context note text cannot be empty.")
        current = self.read(context_id)
        combined = f"{current}\n{text}" if current else text
        size = len(combined.encode("utf-8"))
        if size > MAX_CONTEXT_NOTES_BYTES:
            raise OmpToolError(
                f"Context notes are {size} bytes; the limit is "
                f"{MAX_CONTEXT_NOTES_BYTES} UTF-8 bytes."
            )
        self._notes.setdefault(context_id, []).append(text)

    def read(self, context_id: str) -> str:
        """Return all notes for ``context_id`` joined in append order."""
        return "\n".join(self._notes.get(context_id, []))

    def list_notes(self, context_id: str) -> list[str]:
        """Return the individual notes for ``context_id``, in order."""
        return list(self._notes.get(context_id, []))

    def contexts(self) -> list[str]:
        """Return every context id that holds at least one note."""
        return [key for key, value in self._notes.items() if value]

    def clear(self, context_id: str) -> None:
        """Drop every note for ``context_id`` (the source's explicit clear)."""
        self._notes.pop(context_id, None)


@dataclass(frozen=True)
class ContextBundle:
    """A fresh context: new id, system note, carried notes, optional summary."""

    context_id: str
    system_note: str
    notes: tuple[str, ...]
    summary: str | None = None

    def render(self) -> str:
        """Render the bundle as the text a fresh window would open with."""
        parts = [self.system_note]
        if self.summary:
            parts.append(
                f"Summary of previous context:\n{_scrub_note_text(self.summary)}"
            )
        if self.notes:
            parts.append(
                "Carried context notes:\n"
                + "\n".join(_scrub_note_text(n) for n in self.notes)
            )
        return "\n\n".join(part for part in parts if part)


def build_new_context(
    notes: ContextNotes,
    previous_context_id: str,
    *,
    system_note: str = "",
    summary: str | None = None,
) -> ContextBundle:
    """Build a fresh context bundle from a previous context's notes."""
    return ContextBundle(
        context_id=uuid.uuid4().hex,
        system_note=system_note,
        notes=tuple(_scrub_note_text(n) for n in notes.list_notes(previous_context_id)),
        summary=_scrub_note_text(summary) if summary else summary,
    )


class NewContext:
    """Factory mirroring the source's ``new_context`` tool surface."""

    def __init__(self, notes: ContextNotes) -> None:
        self._notes = notes

    def create(
        self,
        previous_context_id: str,
        *,
        system_note: str = "",
        summary: str | None = None,
    ) -> ContextBundle:
        """Return a fresh :class:`ContextBundle` carrying the old notes."""
        return build_new_context(
            self._notes,
            previous_context_id,
            system_note=system_note,
            summary=summary,
        )


# ---------------------------------------------------------------------------
# TodoList — ordered items, one in progress
# ---------------------------------------------------------------------------

_TODO_STATUSES = ("pending", "in_progress", "done", "abandoned")
_STATUS_ALIASES = {"completed": "done", "complete": "done"}


def _normalise_status(status: str) -> str:
    normalised = _STATUS_ALIASES.get(status, status)
    if normalised not in _TODO_STATUSES:
        raise OmpToolError(f"Unknown todo status {status!r}.")
    return normalised


@dataclass
class TodoItem:
    """One todo entry: its text and its state."""

    content: str
    status: str = "pending"


class TodoList:
    """Ordered todo items with one-in-progress enforcement.

    Ports the source tracker: starting a task demotes any other
    ``in_progress`` task back to ``pending`` (its normalisation keeps at
    most one in progress), and tasks are addressed by exact content or by
    position, never by a synthetic id.
    """

    def __init__(self, items: list[str] | None = None) -> None:
        self._items: list[TodoItem] = [TodoItem(text) for text in items or []]

    @property
    def items(self) -> tuple[TodoItem, ...]:
        return tuple(copy.deepcopy(item) for item in self._items)

    def add(self, content: str, *, phase: str | None = None) -> TodoItem:
        """Append a pending item (``phase`` is accepted for source parity)."""
        del phase  # flat list here; phases live in the caller's grouping
        if not content.strip():
            raise OmpToolError("Todo content cannot be empty.")
        item = TodoItem(content)
        self._items.append(item)
        return copy.deepcopy(item)

    def _find(self, target: str | int) -> TodoItem:
        if isinstance(target, int):
            if 0 <= target < len(self._items):
                return self._items[target]
            raise OmpToolError(f"No todo item at index {target}.")
        for item in self._items:
            if item.content == target:
                return item
        raise OmpToolError(f"No todo item with content {target!r}.")

    def start(self, target: str | int) -> TodoItem:
        """Mark one item in progress, demoting any other in-progress item."""
        item = self._find(target)
        for other in self._items:
            if other is not item and other.status == "in_progress":
                other.status = "pending"
        item.status = "in_progress"
        return copy.deepcopy(item)

    def set_status(self, target: str | int, status: str) -> TodoItem:
        """Set an item's status, keeping the one-in-progress invariant."""
        if _normalise_status(status) == "in_progress":
            return self.start(target)
        item = self._find(target)
        item.status = _normalise_status(status)
        return copy.deepcopy(item)

    def done(self, target: str | int) -> TodoItem:
        """Mark an item done (the source's ``completed``)."""
        return self.set_status(target, "done")

    def drop(self, target: str | int) -> TodoItem:
        """Remove an item and return it (the source's ``rm``/``drop``)."""
        item = self._find(target)
        self._items.remove(item)
        return copy.deepcopy(item)

    def next_actionable(self) -> TodoItem | None:
        """The in-progress item, else the first pending one, else None."""
        first_pending: TodoItem | None = None
        for item in self._items:
            if item.status == "in_progress":
                return copy.deepcopy(item)
            if first_pending is None and item.status == "pending":
                first_pending = item
        return copy.deepcopy(first_pending) if first_pending is not None else None

    def clear(self) -> None:
        """Remove every item."""
        self._items.clear()


# ---------------------------------------------------------------------------
# ManageSkill — isolated managed skills in OP format
# ---------------------------------------------------------------------------


def sanitize_skill_name(raw: str) -> str:
    """Validate + normalise a skill name; reject anything that could escape.

    Mirrors the source allowlist: lowercase, trim, then
    ``^[a-z0-9][a-z0-9-]{0,63}$`` — ``..``, slashes, and uppercase all fail.
    """
    name = raw.strip().lower()
    if not _SKILL_NAME_RE.fullmatch(name):
        raise SkillValidationError(
            f'Invalid skill name "{raw}". Use lowercase letters, digits, and '
            "hyphens (1-64 chars, starting with a letter or digit)."
        )
    return name


def _sanitize_description(raw: str) -> str:
    cleaned = re.sub(r"[\x00-\x1f\x7f]", " ", raw)
    cleaned = cleaned.replace("<", "").replace(">", "").replace("`", "")
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    if not cleaned:
        raise SkillValidationError("Skill description cannot be empty.")
    return cleaned


def validate_skill_document(text: str) -> dict[str, str]:
    """Validate an OP-format SKILL.md; return its frontmatter fields.

    Requires a ``---`` frontmatter block carrying ``name`` and
    ``description``, a ``bots`` entry, and a ``<skill name="...">`` body
    whose name matches the frontmatter name.
    """
    if not text.startswith("---\n"):
        raise SkillValidationError("SKILL.md must open with a --- frontmatter block.")
    end = text.find("\n---", 4)
    if end < 0:
        raise SkillValidationError("SKILL.md frontmatter is not closed with ---.")
    fields: dict[str, str] = {}
    for line in text[4:end].split("\n"):
        if ":" in line:
            key, _, value = line.partition(":")
            fields[key.strip()] = value.strip()
    for required in ("name", "description", "bots"):
        if not fields.get(required):
            raise SkillValidationError(f"SKILL.md frontmatter is missing {required!r}.")
    sanitize_skill_name(fields["name"])
    body_match = re.search(r'<skill\s+name="([^"]+)"', text[end:])
    if body_match is None:
        raise SkillValidationError(
            'SKILL.md body must open a <skill name="..."> element.'
        )
    if body_match.group(1) != fields["name"]:
        raise SkillValidationError(
            f"<skill> name {body_match.group(1)!r} does not match frontmatter "
            f"name {fields['name']!r}."
        )
    return fields


class ManageSkill:
    """Create/update/delete managed skills confined to one skills root."""

    def __init__(self, skills_root: Path, approval_gate=None, **kwargs) -> None:
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None) or kwargs.pop(
                "approver_gate", None
            )
        self._skills_manager = kwargs.pop("skills_manager", None)
        self._state_path = kwargs.pop("state_path", None)
        if kwargs:
            raise TypeError(f"unknown ManageSkill arguments: {sorted(kwargs)}")
        self._root = Path(skills_root)
        self._approval_gate = approval_gate

    def _purge_skill_enable_state(self, safe: str) -> None:
        mgr = self._skills_manager
        if mgr is None and self._state_path is not None:
            from omega_prime.agent.skills_manager import SkillsManager

            mgr = SkillsManager(
                [self._root],
                state_path=Path(self._state_path),
                approval_gate=self._approval_gate,
            )
        if mgr is None:
            return
        state = getattr(mgr, "_state", None)
        if not isinstance(state, dict):
            return
        bindings = state.get("enabled_bindings") or {}
        if isinstance(bindings, dict):
            for k in [k for k in bindings if Path(str(k)).parent.name == safe]:
                bindings.pop(k, None)
            state["enabled_bindings"] = bindings
        enabled = state.get("enabled")
        if isinstance(enabled, list):
            state["enabled"] = [n for n in enabled if n != safe]
        disabled = state.get("disabled")
        if isinstance(disabled, list) and safe not in disabled:
            state["disabled"] = sorted([*disabled, safe], key=str)
        save = getattr(mgr, "_save_state", None)
        if callable(save):
            save()

    def _require_approval(
        self,
        subject: str,
        kwargs: dict,
        binding: str = "",
        expected_detail: str = "",
        _consume: bool = True,
    ) -> None:
        gate = self._approval_gate
        if gate is None:
            raise PermissionError(
                "ManageSkill requires an ApprovalGate with an approved request "
                "before writing agent-authored skills"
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

        def _check(candidate, *, require_approved: bool = False) -> None:
            if candidate is None:
                raise PermissionError(
                    f"no approved approval request for skill {subject!r}"
                )
            if require_approved:
                state = getattr(candidate, "state", None)
                if (
                    state is not None
                    and getattr(state, "value", str(state)) != "approved"
                ):
                    raise PermissionError(
                        f"no approved approval request for skill {subject!r}"
                    )
            approved_subject = getattr(candidate, "subject", None)
            if approved_subject is not None and approved_subject != subject:
                raise PermissionError(
                    f"approval request is bound to {approved_subject!r}, not skill {subject!r}"
                )
            if binding and (getattr(candidate, "binding", "") or "") != binding:
                raise PermissionError("approval is bound to a different skill payload")
            if (
                expected_detail
                and (getattr(candidate, "detail", "") or "") != expected_detail
            ):
                raise PermissionError(
                    "approval detail does not describe this skill payload"
                )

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
                raise PermissionError(
                    f"no approved approval request for skill {subject!r}"
                )
            _check(peeked, require_approved=True)
        if not _consume:
            return
        approved = None
        if hasattr(gate, "consume_approved"):
            approved = gate.consume_approved(
                subject, binding=binding, request_id=req_id
            )
        elif req_id and hasattr(gate, "consume"):
            approved = gate.consume(req_id, binding=binding)
        _check(approved)

    @property
    def root(self) -> Path:
        return self._root

    def _skill_dir(self, name: str) -> Path:
        safe = sanitize_skill_name(name)
        target = (self._root / safe).resolve()
        root = self._root.resolve()
        if target != root and root not in target.parents:
            raise SkillValidationError(
                f"Skill path for {name!r} escapes the skills root."
            )
        return target

    def _write_no_follow(
        self, path: Path, document: str, *, exclusive: bool = False
    ) -> None:
        import os

        path = self._checked_skill_path(Path(path).parent.name)
        flags = os.O_WRONLY | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
        flags |= os.O_EXCL if exclusive else os.O_TRUNC
        try:
            fd = os.open(str(path), flags, 0o644)
        except FileExistsError as exc:
            raise SkillValidationError(
                f'Skill "{path.parent.name}" already exists; use update instead.'
            ) from exc
        except OSError as exc:
            raise SkillValidationError(
                f"Skill path for {path.parent.name!r} is a symlink; refusing to follow it."
            ) from exc
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(document)

    def _checked_skill_path(self, name: str) -> Path:
        raw_dir = self._root / sanitize_skill_name(name)
        if raw_dir.is_symlink():
            raise SkillValidationError(
                f"Skill path for {name!r} is a symlink; refusing to follow it outside the skills root."
            )
        skill_dir = self._skill_dir(name)
        path = skill_dir / "SKILL.md"
        if path.is_symlink():
            raise SkillValidationError(
                f"Skill path for {name!r} is a symlink; refusing to follow it outside the skills root."
            )
        if path.exists():
            resolved = path.resolve()
            if resolved.parent != skill_dir or resolved.name != "SKILL.md":
                raise SkillValidationError(
                    f"Skill path for {name!r} escapes the skills root."
                )
        return path

    def _render(self, name: str, description: str, body: str) -> str:
        clean_body = body.strip()
        if not clean_body:
            raise SkillValidationError("Skill body cannot be empty.")
        if len(clean_body.encode("utf-8")) > MAX_MANAGED_SKILL_BYTES:
            raise SkillValidationError(
                f"Skill body exceeds {MAX_MANAGED_SKILL_BYTES} bytes."
            )
        document = (
            "---\n"
            f"name: {name}\n"
            f"description: {_sanitize_description(description)}\n"
            "bots: [bot-00-omega-prime]\n"
            "---\n"
            f'<skill name="{name}" version="1">\n'
            f"{clean_body}\n"
            "</skill>\n"
        )
        validate_skill_document(document)
        return document

    def create(self, name: str, description: str, body: str, **kwargs) -> Path:
        """Create a new skill; refuse if it already exists. Return its path."""
        safe = sanitize_skill_name(name)
        skill_dir = self._skill_dir(safe)
        path = self._checked_skill_path(safe)
        if path.exists():
            raise SkillValidationError(
                f'Skill "{safe}" already exists; use update instead.'
            )
        document = self._render(safe, description, body)
        self._require_approval(
            safe,
            kwargs,
            binding=skill_approval_binding(safe, description, body),
            expected_detail=skill_approval_detail(safe, description, body),
            _consume=False,
        )
        if self._checked_skill_path(safe).exists():
            raise SkillValidationError(
                f'Skill "{safe}" already exists; use update instead.'
            )
        self._require_approval(
            safe,
            kwargs,
            binding=skill_approval_binding(safe, description, body),
            expected_detail=skill_approval_detail(safe, description, body),
        )
        # Recheck at write time: a skill created during approval must not be overwritten.
        if self._checked_skill_path(safe).exists():
            raise SkillValidationError(
                f'Skill "{safe}" already exists; use update instead.'
            )
        skill_dir.mkdir(parents=True, exist_ok=True)
        path = self._checked_skill_path(safe)
        self._write_no_follow(path, document, exclusive=True)
        return path

    def update(self, name: str, description: str, body: str, **kwargs) -> Path:
        """Rewrite an existing skill; refuse if it does not exist."""
        safe = sanitize_skill_name(name)
        path = self._checked_skill_path(safe)
        if not path.exists():
            raise SkillValidationError(f'Skill "{safe}" does not exist; use create.')
        document = self._render(safe, description, body)
        self._require_approval(
            safe,
            kwargs,
            binding=skill_approval_binding(safe, description, body),
            expected_detail=skill_approval_detail(safe, description, body),
            _consume=False,
        )
        if not self._checked_skill_path(safe).exists():
            raise SkillValidationError(f'Skill "{safe}" does not exist; use create.')
        self._require_approval(
            safe,
            kwargs,
            binding=skill_approval_binding(safe, description, body),
            expected_detail=skill_approval_detail(safe, description, body),
        )
        # Recheck at write time: a skill deleted during approval must not be recreated.
        if not self._checked_skill_path(safe).exists():
            raise SkillValidationError(f'Skill "{safe}" does not exist; use create.')
        path = self._checked_skill_path(safe)
        self._write_no_follow(path, document)
        return path

    def read(self, name: str) -> str:
        """Return a skill's SKILL.md text, validating it on the way out."""
        safe = sanitize_skill_name(name)
        path = self._checked_skill_path(safe)
        if not path.exists():
            raise SkillValidationError(f'Skill "{safe}" does not exist.')
        text = path.read_text(encoding="utf-8")
        validate_skill_document(text)
        return text

    def delete(self, name: str, **kwargs) -> None:
        """Remove a skill's directory; refuse if it does not exist."""
        safe = sanitize_skill_name(name)
        skill_dir = self._skill_dir(safe)
        path = self._checked_skill_path(safe)
        if not path.exists():
            raise SkillValidationError(f'Skill "{safe}" does not exist.')
        if any(entry.name != "SKILL.md" for entry in skill_dir.iterdir()):
            raise SkillValidationError(
                f'Skill directory for "{safe}" contains other files; refusing delete.'
            )
        self._require_approval(
            safe,
            kwargs,
            binding=skill_delete_binding(safe),
            expected_detail=skill_delete_detail(safe),
        )
        self._purge_skill_enable_state(safe)
        path.unlink()
        skill_dir.rmdir()

    def list_skills(self) -> list[str]:
        """Return the names of every skill directory holding a SKILL.md."""
        if not self._root.exists():
            return []
        return sorted(
            entry.name
            for entry in self._root.iterdir()
            if entry.is_dir() and (entry / "SKILL.md").exists()
        )
