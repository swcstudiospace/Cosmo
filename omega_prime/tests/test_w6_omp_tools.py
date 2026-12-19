"""Wave 6 tests: ported oh-my-pi tool behaviours (omp_tools)."""

from __future__ import annotations

import pytest

from omega_prime.agent.omp_tools import (
    AstEdit,
    AstGrep,
    CheckpointManager,
    ContextNotes,
    EditEngine,
    EditMatchError,
    ManageSkill,
    NewContext,
    OmpToolError,
    SkillValidationError,
    TodoList,
    UnknownCheckpointError,
    sanitize_skill_name,
    skill_approval_binding,
    skill_approval_detail,
    skill_delete_binding,
    skill_delete_detail,
    validate_skill_document,
)


class TestEditEngine:
    def test_unique_exact_match(self) -> None:
        result = EditEngine().replace("a = 1\nb = 2\n", "a = 1", "a = 10")
        assert result.text == "a = 10\nb = 2\n"
        assert result.match_count == 1
        assert result.mode == "exact"

    def test_zero_matches_error_lists_count(self) -> None:
        with pytest.raises(EditMatchError) as caught:
            EditEngine().replace("hello\n", "missing", "x")
        assert caught.value.match_count == 0
        assert "0" in str(caught.value)

    def test_multiple_matches_error_lists_count(self) -> None:
        with pytest.raises(EditMatchError) as caught:
            EditEngine().replace("x\nx\nx\n", "x", "y")
        assert caught.value.match_count == 3
        assert "3" in str(caught.value)

    def test_replace_all(self) -> None:
        result = EditEngine().replace("x x x", "x", "y", replace_all=True)
        assert result.text == "y y y"
        assert result.match_count == 3

    def test_whitespace_flexible_fallback(self) -> None:
        text = "def f():\n        return 1\n"
        result = EditEngine().replace(
            text, "def f():\n    return 1", "def f():\n    return 2"
        )
        assert result.mode == "whitespace-flexible"
        assert "return 2" in result.text

    def test_whitespace_flexible_ambiguous_is_error(self) -> None:
        text = "  a b\n    a b\n"
        with pytest.raises(EditMatchError):
            EditEngine().replace(text, "a b", "c")

    def test_identical_old_new_rejected(self) -> None:
        with pytest.raises(OmpToolError):
            EditEngine().replace("abc", "a", "a")

    def test_replace_in_file(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        path = tmp_path / "f.txt"
        path.write_text("one two", encoding="utf-8")
        EditEngine().replace_in_file(path, "two", "three")
        assert path.read_text(encoding="utf-8") == "one three"


class TestAst:
    SOURCE = (
        "import logging\n"
        "logger = logging.getLogger(__name__)\n"
        "print('hello')\n"
        "print('world')\n"
        "x = compute(1, 2)\n"
    )

    def test_grep_single_metavar(self) -> None:
        matches = AstGrep().search(self.SOURCE, "print($MSG)")
        assert len(matches) == 2
        assert matches[0].captures["MSG"] == "'hello'"

    def test_grep_many_metavar(self) -> None:
        matches = AstGrep().search(self.SOURCE, "compute($$$ARGS)")
        assert len(matches) == 1
        assert "1" in matches[0].captures["ARGS"]

    def test_grep_repeated_metavar_must_match_identically(self) -> None:
        source = "a and a()\nb and c()\n"
        matches = AstGrep().search(source, "$A and $A()")
        assert len(matches) == 1
        assert matches[0].captures["A"] == "a"

    def test_grep_bare_name(self) -> None:
        matches = AstGrep().search(self.SOURCE, "print")
        assert len(matches) == 2

    def test_edit_rewrite(self) -> None:
        out, count = AstEdit().replace(
            self.SOURCE, "print($$$ARGS)", "logger.info($$$ARGS)"
        )
        assert count == 2
        assert "logger.info('hello')" in out
        assert "print(" not in out
        assert "x = compute(1, 2)" in out  # untouched code keeps its bytes

    def test_edit_swap_arguments(self) -> None:
        out, count = AstEdit().replace(
            "assertEqual(first, second)\n", "assertEqual($A, $B)", "assertEqual($B, $A)"
        )
        assert count == 1
        assert "assertEqual(second, first)" in out

    def test_edit_after_non_ascii_same_line(self) -> None:
        out, count = AstEdit().replace("x = 'café'; print(1)\n", "print($X)", "run($X)")
        assert count == 1
        assert out == "x = 'café'; run(1)\n"

    def test_edit_no_match(self) -> None:
        out, count = AstEdit().replace(self.SOURCE, "missing($X)", "other($X)")
        assert count == 0
        assert out == self.SOURCE

    def test_state_store_without_path_refused_by_content(self) -> None:
        with pytest.raises(PermissionError):
            AstEdit.replace_lines('{"rules": []}', "rules", "x")
        with pytest.raises(PermissionError):
            AstEdit().replace('{"a": 1}\n', "a", "b")

    def test_line_mode_fallback(self) -> None:
        text = "fn main() {}\nlet x = call();\n"
        hits = AstGrep.search_lines(text, "let $NAME = call();")
        assert hits == [(2, "let x = call();")]
        out, count = AstEdit.replace_lines(text, "call()", "run()")
        assert count == 1
        assert "run()" in out


class TestCheckpointManager:
    def test_checkpoint_and_rewind_restore(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        first = tmp_path / "a.txt"
        second = tmp_path / "b.txt"
        first.write_text("original", encoding="utf-8")
        manager = CheckpointManager([first, second])
        manager.checkpoint("before", goal="explore")
        first.write_text("changed", encoding="utf-8")
        second.write_text("created later", encoding="utf-8")
        entry = manager.rewind("before")
        assert entry.goal == "explore"
        assert first.read_text(encoding="utf-8") == "original"
        assert not second.exists()  # absent at checkpoint time -> removed

    def test_rewind_by_index(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        path = tmp_path / "a.txt"
        path.write_text("v1", encoding="utf-8")
        manager = CheckpointManager([path])
        manager.checkpoint("one")
        path.write_text("v2", encoding="utf-8")
        manager.rewind(0)
        assert path.read_text(encoding="utf-8") == "v1"

    def test_unknown_label_raises_typed_error(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager = CheckpointManager([tmp_path / "a.txt"])
        with pytest.raises(UnknownCheckpointError):
            manager.rewind("nope")
        with pytest.raises(UnknownCheckpointError):
            manager.rewind(7)

    def test_duplicate_label_rejected(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager = CheckpointManager([tmp_path / "a.txt"])
        manager.checkpoint("one")
        with pytest.raises(OmpToolError):
            manager.checkpoint("one")


class TestContextNotes:
    def test_append_read_list(self) -> None:
        notes = ContextNotes()
        notes.append("ctx-1", "first")
        notes.append("ctx-1", "second")
        notes.append("ctx-2", "other")
        assert notes.read("ctx-1") == "first\nsecond"
        assert notes.list_notes("ctx-1") == ["first", "second"]
        assert notes.contexts() == ["ctx-1", "ctx-2"]

    def test_byte_cap_enforced(self) -> None:
        notes = ContextNotes()
        with pytest.raises(OmpToolError):
            notes.append("ctx", "x" * 20_000)

    def test_new_context_carries_notes(self) -> None:
        notes = ContextNotes()
        notes.append("old", "keep this")
        bundle = NewContext(notes).create(
            "old", system_note="You are the agent.", summary="did things"
        )
        assert bundle.context_id != "old"
        assert bundle.notes == ("keep this",)
        rendered = bundle.render()
        assert "You are the agent." in rendered
        assert "did things" in rendered
        assert "keep this" in rendered


class TestTodoList:
    def test_one_in_progress_enforced(self) -> None:
        todo = TodoList(["first", "second", "third"])
        todo.start("first")
        todo.start("second")
        states = {item.content: item.status for item in todo.items}
        assert states == {
            "first": "pending",
            "second": "in_progress",
            "third": "pending",
        }

    def test_done_and_next_actionable(self) -> None:
        todo = TodoList(["a", "b"])
        todo.start(0)
        todo.done(0)
        assert todo.items[0].status == "done"
        assert todo.next_actionable() is not None
        assert todo.next_actionable().content == "b"  # type: ignore[union-attr]

    def test_completed_alias_and_drop(self) -> None:
        todo = TodoList(["a", "b"])
        todo.set_status("a", "completed")
        assert todo.items[0].status == "done"
        dropped = todo.drop("b")
        assert dropped.content == "b"
        assert len(todo.items) == 1

    def test_unknown_item_raises(self) -> None:
        with pytest.raises(OmpToolError):
            TodoList(["a"]).start("missing")


def _approved_manager(tmp_path):  # type: ignore[no-untyped-def]
    from omega_prime.agent.hermes_ops import ApprovalGate

    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    return ManageSkill(tmp_path, approval_gate=gate), gate


def _approve(gate, subject: str, binding: str = "", detail: str = "") -> str:  # type: ignore[no-untyped-def]
    req = gate.create(subject, detail, binding=binding)
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    return req.request_id


class TestManageSkill:
    def test_create_writes_op_format(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager, gate = _approved_manager(tmp_path)
        _approve(
            gate,
            "my-skill",
            binding=skill_approval_binding(
                "my-skill", "Use when testing.", "# My Skill\n\nBody text."
            ),
            detail=skill_approval_detail(
                "my-skill", "Use when testing.", "# My Skill\n\nBody text."
            ),
        )
        path = manager.create(
            "my-skill", "Use when testing.", "# My Skill\n\nBody text."
        )
        text = path.read_text(encoding="utf-8")
        fields = validate_skill_document(text)
        assert fields["name"] == "my-skill"
        assert fields["bots"] == "[bot-00-omega-prime]"
        assert '<skill name="my-skill" version="1">' in text
        assert manager.list_skills() == ["my-skill"]

    def test_update_and_delete(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager, gate = _approved_manager(tmp_path)
        _approve(
            gate,
            "skill-one",
            binding=skill_approval_binding("skill-one", "desc", "body"),
            detail=skill_approval_detail("skill-one", "desc", "body"),
        )
        manager.create("skill-one", "desc", "body")
        _approve(
            gate,
            "skill-one",
            binding=skill_approval_binding("skill-one", "desc v2", "body v2"),
            detail=skill_approval_detail("skill-one", "desc v2", "body v2"),
        )
        manager.update("skill-one", "desc v2", "body v2")
        assert "body v2" in manager.read("skill-one")
        _approve(
            gate,
            "skill-one",
            binding=skill_delete_binding("skill-one"),
            detail=skill_delete_detail("skill-one"),
        )
        manager.delete("skill-one")
        assert manager.list_skills() == []

    def test_create_existing_and_update_missing_refused(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager, gate = _approved_manager(tmp_path)
        _approve(
            gate,
            "dup",
            binding=skill_approval_binding("dup", "desc", "body"),
            detail=skill_approval_detail("dup", "desc", "body"),
        )
        _approve(
            gate,
            "ghost",
            binding=skill_approval_binding("ghost", "desc", "body"),
            detail=skill_approval_detail("ghost", "desc", "body"),
        )
        manager.create("dup", "desc", "body")
        _approve(
            gate,
            "dup",
            binding=skill_approval_binding("dup", "desc", "body"),
            detail=skill_approval_detail("dup", "desc", "body"),
        )
        with pytest.raises(SkillValidationError):
            manager.create("dup", "desc", "body")
        with pytest.raises(SkillValidationError):
            manager.update("ghost", "desc", "body")

    def test_path_escapes_refused(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager, gate = _approved_manager(tmp_path)
        for bad in ("../escape", "a/b", "..", "", "UPPER case", "-leading"):
            _approve(
                gate,
                bad,
                binding=skill_approval_binding(bad, "desc", "body"),
                detail=skill_approval_detail(bad, "desc", "body"),
            )
        for bad in ("../escape", "a/b", "..", "", "UPPER case", "-leading"):
            with pytest.raises(SkillValidationError):
                manager.create(bad, "desc", "body")
        assert sanitize_skill_name("  Good-Name ") == "good-name"

    def test_create_without_approval_refused(self, tmp_path) -> None:  # type: ignore[no-untyped-def]
        manager = ManageSkill(tmp_path)
        with pytest.raises(PermissionError):
            manager.create("nope-skill", "desc", "body")
        assert manager.list_skills() == []

    def test_invalid_document_rejected(self) -> None:
        with pytest.raises(SkillValidationError):
            validate_skill_document("no frontmatter here")
        with pytest.raises(SkillValidationError):
            validate_skill_document(
                "---\nname: a\ndescription: d\nbots: [bot-00-omega-prime]\n---\n"
                '<skill name="other" version="1">\nx\n</skill>\n'
            )
