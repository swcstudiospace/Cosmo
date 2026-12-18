"""Skills management: catalogue, validation, enable state, usage (ports).

MIT ports from Hermes Agent (``tools/skills_hub.py``, ``tools/skill_manager_tool.py``
-- matrix C29) layered with oh-my-pi's skills machinery
(``capability/skill.ts`` / ``extensibility/skills.ts`` -- B50) and its
autolearn bookkeeping (``autolearn/managed-skills.ts`` -- B51). Hermes:
(c) 2025 Nous Research; oh-my-pi: (c) 2025 Mario Zechner,
(c) 2025-2026 Can Bölük, (c) 2026 Stencil Labs, Inc.; both MIT.

Omega Prime's SKILL.md format is the invariant (matrix A8): this manager
works over OP-format skills only. It discovers skills across roots,
validates their frontmatter and ``<skill>`` body marker, searches the
catalogue, and keeps enable/disable + usage state in one JSON file.
Network hub operations (install from a remote hub) are NOT ported: OP
skills arrive through the repository, and a manager that fetches code
from the network does not belong in the agent core. Autolearn here is
bookkeeping -- usage counts the curator can act on -- never self-editing.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path

_FRONTMATTER = re.compile(r"\A---\n(.*?)\n---\n", re.DOTALL)
_SKILL_TAG = re.compile(r"<skill\s+name=\"([^\"]+)\"")


def parse_frontmatter(text: str) -> dict:
    """Parse the simple YAML frontmatter OP skills use.

    Handles scalar keys and inline ``[a, b]`` lists -- the full shape of
    OP's skill frontmatter. Returns {} when no frontmatter block exists.
    """
    match = _FRONTMATTER.match(text)
    if match is None:
        return {}
    data: dict = {}
    for line in match.group(1).splitlines():
        key, sep, value = line.partition(":")
        if not sep:
            continue
        value = value.strip()
        if value.startswith("[") and value.endswith("]"):
            data[key.strip()] = [
                item.strip() for item in value[1:-1].split(",") if item.strip()
            ]
        else:
            data[key.strip()] = value
    return data


@dataclass
class SkillRecord:
    name: str
    description: str
    bots: tuple[str, ...]
    path: Path
    root: Path
    enabled: bool = True
    uses: int = 0


def validate_skill(path: Path) -> list[str]:
    """Problems with one SKILL.md (empty list = valid OP-format skill)."""
    problems: list[str] = []
    if not path.exists():
        return [f"{path} does not exist"]
    text = path.read_text(encoding="utf-8")
    frontmatter = parse_frontmatter(text)
    if not frontmatter:
        problems.append("missing frontmatter block")
        return problems
    name = frontmatter.get("name", "")
    if not name:
        problems.append("frontmatter has no name")
    elif name != path.parent.name:
        problems.append(f"frontmatter name {name!r} != directory {path.parent.name!r}")
    if not frontmatter.get("description"):
        problems.append("frontmatter has no description")
    tag = _SKILL_TAG.search(text)
    if tag is None:
        problems.append("body has no <skill name=...> element")
    elif name and tag.group(1) != name:
        problems.append(f"<skill> name {tag.group(1)!r} != frontmatter name {name!r}")
    return problems


class SkillsManager:
    """Catalogue + state over one or more OP skills roots."""

    def __init__(
        self, roots: list[Path], state_path: Path | None = None, approval_gate=None, **kwargs
    ):
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None)
        if kwargs:
            raise TypeError(f"unknown SkillsManager arguments: {sorted(kwargs)}")
        self._roots = [Path(root) for root in roots]
        self._state_path = state_path
        self._approval_gate = approval_gate
        self._state: dict = {"disabled": [], "uses": {}, "enabled": []}
        if state_path is not None and state_path.exists():
            loaded = json.loads(state_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                self._state.update(loaded)

    def _save_state(self) -> None:
        if self._state_path is not None:
            self._state_path.write_text(
                json.dumps(self._state, indent=2) + "\n", encoding="utf-8"
            )

    def discover(self) -> list[SkillRecord]:
        """Every ``<root>/<skill>/SKILL.md``, in root then name order."""
        records: list[SkillRecord] = []
        disabled = set(self._state.get("disabled", []))
        # F-7: a file appearing under a skills root is NOT auto-enabled.
        # Only skills explicitly enabled in state surface as enabled, so
        # an unapproved direct write cannot become a live skill.
        explicitly_enabled = set(self._state.get("enabled", []))
        uses = self._state.get("uses", {})
        for root in self._roots:
            if not root.exists():
                continue
            for skill_md in sorted(root.glob("*/SKILL.md")):
                frontmatter = parse_frontmatter(skill_md.read_text(encoding="utf-8"))
                name = str(frontmatter.get("name") or skill_md.parent.name)
                bots = frontmatter.get("bots", [])
                records.append(
                    SkillRecord(
                        name=name,
                        description=str(frontmatter.get("description", "")),
                        bots=tuple(bots) if isinstance(bots, list) else (str(bots),),
                        path=skill_md,
                        root=root,
                        enabled=name in explicitly_enabled and name not in disabled,
                        uses=int(uses.get(name, 0)),
                    )
                )
        return records

    def search(self, query: str, *, limit: int = 10) -> list[SkillRecord]:
        """Term-overlap ranking over name + description."""
        terms = {term for term in re.split(r"\W+", query.lower()) if term}
        if not terms:
            return []
        scored: list[tuple[int, str, SkillRecord]] = []
        for record in self.discover():
            haystack = f"{record.name} {record.description}".lower()
            score = sum(1 for term in terms if term in haystack)
            if score:
                scored.append((score, record.name, record))
        scored.sort(key=lambda item: (-item[0], item[1]))
        return [record for _score, _name, record in scored[:limit]]

    def set_enabled(self, name: str, enabled: bool, **kwargs) -> bool:
        known = {record.name for record in self.discover()}
        if name not in known:
            return False
        if enabled:
            import hashlib

            gate = (
                kwargs.pop("approval_gate", None)
                or kwargs.pop("gate", None)
                or getattr(self, "_approval_gate", None)
            )
            if gate is None:
                raise PermissionError(
                    "enabling a skill requires an approved ApprovalGate request"
                )
            req_id = None
            for key in ("approval_request_id", "approval_id", "approved_request_id", "request_id"):
                if kwargs.get(key):
                    req_id = kwargs[key]
                    break
            binding = hashlib.sha256(f"enable\0{name}".encode()).hexdigest()
            approved = None
            last_error: Exception | None = None
            for candidate_binding in (binding, ""):
                try:
                    approved = gate.consume_approved(
                        name, binding=candidate_binding, request_id=req_id
                    )
                except PermissionError as exc:
                    last_error = exc
                    approved = None
                if approved is not None:
                    break
            if approved is None:
                raise PermissionError(
                    f"no approved approval request to enable skill {name!r}"
                ) from last_error
            if getattr(approved, "subject", name) != name:
                raise PermissionError(f"approval is bound to another skill, not {name!r}")
        disabled = set(self._state.get("disabled", []))
        enabled_set = set(self._state.get("enabled", []))
        if enabled:
            disabled.discard(name)
            enabled_set.add(name)
        else:
            disabled.add(name)
            enabled_set.discard(name)
        self._state["disabled"] = sorted(disabled)
        self._state["enabled"] = sorted(enabled_set)
        self._save_state()
        return True

    def record_use(self, name: str) -> bool:
        """Autolearn bookkeeping: count a use; never edits the skill."""
        known = {record.name for record in self.discover()}
        if name not in known:
            return False
        uses = self._state.setdefault("uses", {})
        uses[name] = int(uses.get(name, 0)) + 1
        self._save_state()
        return True

    def unused(self) -> list[str]:
        """Skills with zero recorded uses (curator input, not an action)."""
        uses = self._state.get("uses", {})
        return [
            record.name
            for record in self.discover()
            if int(uses.get(record.name, 0)) == 0
        ]


__all__ = ["SkillRecord", "SkillsManager", "parse_frontmatter", "validate_skill"]
