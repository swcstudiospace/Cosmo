"""The served surface: tool roster index + the repo skill set (§7, §9).

Wave 4 wiring. The tool roster is whatever capability discovery
(§9) currently lists — the interface executes tools only through
Omega Prime's own registry (§7.1), so a name discovery does not list
is not invocable, full stop. The skill set is the repo's own:
`omega_prime/skills/<name>/SKILL.md` (§7.2). A skill invocation loads
the skill's instructions for the executing seat; it is not a separate
executor.
"""

from pathlib import Path

from .canon import sha256_text

DEFAULT_SKILLS_ROOT = Path(__file__).resolve().parents[1] / "skills"


def roster_index(capability_doc: dict) -> dict:
    """Map tool name -> capability entry (schema hash + category)."""
    return {e["name"]: e for e in capability_doc.get("tools", [])}


class RepoSkills:
    """The repo skill set, as provider (names) and loader (content).

    Callable, matching the service's `skills_provider` shape: returns
    the sorted skill names for the capability document. `load` is the
    skill executor: it returns the skill's SKILL.md text with its
    sha256, so the seat receives the instructions verbatim and the
    receipt can cite exactly what was loaded.
    """

    def __init__(self, root=None):
        self.root = Path(root) if root is not None else DEFAULT_SKILLS_ROOT

    def names(self) -> list:
        if not self.root.is_dir():
            return []
        return sorted(p.parent.name for p in self.root.glob("*/SKILL.md"))

    def __call__(self) -> list:
        return self.names()

    def load(self, skill: str) -> dict:
        if skill not in self.names():
            raise KeyError(f"no such repo skill: {skill}")
        path = self.root / skill / "SKILL.md"
        text = path.read_text(encoding="utf-8")
        return {"skill": skill, "path": str(path),
                "sha256": sha256_text(text), "content": text}
