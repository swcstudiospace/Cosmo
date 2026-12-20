"""Wave 6 ops ports: clarify, process registry, approval gate, cron
authoring, session rules, skills manager, tool facades.

Sources: Hermes clarify_tool (C28), process registry + approval package
(C19/C38), cron package (C18), session_rules (C36), skills hub/manager
(C29) layered with Omp skills machinery (B50/B51); memory/session-search
tool contracts (C20/C21).
"""

from __future__ import annotations

import hashlib

import pytest

from omega_prime.agent.clarify import (
    clarify,
    mark_recommended,
    normalize_questions,
    strip_recommended,
)
from omega_prime.agent.cron_authoring import (
    CronAuthoring,
    CronJobSpec,
    InMemoryScheduler,
    cron_approval_binding,
    cron_approval_detail,
    validate_schedule,
)
from omega_prime.agent.hermes_ops import (
    ApprovalGate,
    ApprovalState,
    MemoryTool,
    ProcessRegistry,
    ProcessState,
    SessionSearchTool,
)
from omega_prime.agent.session_rules import (
    JsonRuleStore,
    SessionRule,
    SessionRules,
    session_rule_approval_binding,
    session_rule_approval_detail,
    session_rules_approval_binding,
    session_rules_approval_detail,
)
from omega_prime.agent.skills_manager import (
    SkillsManager,
    skill_disable_binding,
    skill_disable_detail,
    skill_enable_binding,
    skill_enable_detail,
    validate_skill,
)

# --- clarify (C28) ----------------------------------------------------------


def test_clarify_recommendation_label_round_trip():
    assert mark_recommended(["a", "b"]) == ["a (Recommended)", "b"]
    assert mark_recommended(["a (Recommended)", "b"]) == ["a (Recommended)", "b"]
    assert mark_recommended(["only"]) == ["only"]
    assert strip_recommended("a (Recommended)") == "a"


def test_clarify_validation_limits():
    _ok, error = normalize_questions([{"question": "q"}] * 6)
    assert error is not None and "at most 5" in error
    _ok, error = normalize_questions([{"question": "q", "choices": ["a"] * 5}])
    assert error is not None and "at most 4" in error
    _ok, error = normalize_questions([{"question": "q", "choices": ["x" * 8001]}])
    assert error is not None and "8000" in error
    _ok, error = normalize_questions([])
    assert error is not None


def test_clarify_dispatch_cleans_answers():
    def ask(normalized):
        return {"q0": "Fast (Recommended)", "q1": '["a", "b (Recommended)"]'}

    result = clarify(
        [
            {"question": "Speed?", "choices": ["Fast", "Slow"]},
            {"question": "Pick", "choices": ["a", "b"], "multi_select": True},
        ],
        ask,
    )
    assert result["ok"] is True
    assert result["answers"] == {"q0": "Fast", "q1": ["a", "b"]}
    assert result["questions"][0]["choices_offered"] == ["Fast", "Slow"]


def test_clarify_explicit_none_answers_clean_to_empty():
    result = clarify(
        [
            {"question": "Speed?", "choices": ["Fast", "Slow"]},
            {"question": "Pick", "choices": ["a", "b"], "multi_select": True},
        ],
        lambda _normalized: {"q0": None, "q1": None},
    )
    assert result["ok"] is True
    assert result["answers"] == {"q0": "", "q1": []}


def test_clarify_unavailable_without_callback():
    result = clarify([{"question": "q"}], None)
    assert result["ok"] is False
    assert "not available" in result["error"]


# --- process registry (C19) ---------------------------------------------------


def test_process_registry_lifecycle_and_tail():
    ticks = iter([100.0, 105.0])
    registry = ProcessRegistry(tail_lines=2, clock=lambda: next(ticks))
    record = registry.register("build", "make all")
    assert record.state == ProcessState.RUNNING
    for line in ("one", "two", "three"):
        assert registry.append_output(record.process_id, line)
    stored = registry.get(record.process_id)
    assert stored is not None and stored.output_tail == ["two", "three"]
    finished = registry.finish(record.process_id, exit_code=3)
    assert finished is not None and finished.state == ProcessState.FAILED
    assert finished.ended_at == 105.0
    assert registry.finish(record.process_id, exit_code=0) == finished
    assert registry.list(state=ProcessState.FAILED) == [finished]
    assert registry.append_output("proc-999", "x") is False


# --- approval gate (C38) ------------------------------------------------------


def test_approval_gate_decide_once_and_expire():
    now = [1000.0]
    decided: list = []
    gate = ApprovalGate(
        ttl_seconds=60.0,
        clock=lambda: now[0],
        sink=decided.append,
        approvers={"ove"},
        decider_token="tok-ove",
    )
    request = gate.create("deploy", "ship it")
    assert gate.list_pending() == [request]
    done = gate.decide(
        request.request_id, approve=True, decided_by="ove", note="go", token="tok-ove"
    )
    assert done.state == ApprovalState.APPROVED
    assert decided == [done]
    with pytest.raises(ValueError, match="not pending"):
        gate.decide(
            request.request_id, approve=False, decided_by="ove", token="tok-ove"
        )
    stale = gate.create("old")
    now[0] += 61.0
    expired = gate.get(stale.request_id)
    assert expired is not None
    assert expired.state == ApprovalState.EXPIRED
    assert gate.list_pending() == []
    with pytest.raises(KeyError):
        gate.decide("appr-999", approve=True, decided_by="ove", token="tok-ove")


# --- cron authoring (C18) -----------------------------------------------------


def test_cron_schedule_validation():
    assert validate_schedule("@daily") == "0 0 * * *"
    assert validate_schedule("*/15 9-17 * * 1-5") == "*/15 9-17 * * 1-5"
    for bad in (
        "",
        "0 0 * *",
        "61 * * * *",
        "* * * * 8",
        "a b c d e",
        "@monthly",
        "*/ * * * *",
        "5/ * * * *",
    ):
        with pytest.raises(ValueError):
            validate_schedule(bad)


def _approve_cron(gate, spec, operation="create") -> str:
    req = gate.create(
        spec.name,
        cron_approval_detail(spec, operation=operation),
        binding=cron_approval_binding(spec, operation=operation),
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    return req.request_id


def test_cron_authoring_over_in_memory_port():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    authoring = CronAuthoring(InMemoryScheduler(), approval_gate=gate)
    spec = CronJobSpec(name="nightly", schedule="@daily", payload="run the thing")
    job_id = authoring.create(spec, approval_request_id=_approve_cron(gate, spec))
    assert authoring.list() == [spec]
    dup = CronJobSpec(name="nightly", schedule="@daily", payload="x")
    with pytest.raises(ValueError, match="already exists"):
        authoring.create(dup, approval_request_id=_approve_cron(gate, dup))
    disabled_spec = CronJobSpec(
        name="nightly", schedule="@daily", payload="run the thing", enabled=False
    )
    assert (
        authoring.set_enabled(
            job_id,
            False,
            approval_request_id=_approve_cron(
                gate, disabled_spec, operation="set_enabled"
            ),
        )
        is True
    )
    assert authoring.list()[0].enabled is False
    req_id = _approve_cron(gate, authoring.list()[0], operation="remove")
    assert authoring.remove(job_id, approval_request_id=req_id) is True
    assert authoring.list() == []
    with pytest.raises(ValueError, match="kind"):
        CronJobSpec(name="bad", schedule="@daily", payload="x", kind="weird")


# --- session rules (C36) ------------------------------------------------------


def _approve_rule(gate, rule):
    req = gate.create(
        rule.name,
        session_rule_approval_detail(rule),
        binding=session_rule_approval_binding(rule),
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    return req.request_id


def test_session_rules_compose_effects_deny_wins():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    rules = SessionRules(approval_gate=gate)
    careful = SessionRule(
        name="careful",
        pattern="prod",
        pin_context=("runbook",),
        deny_tools=("shell",),
        allow_tools=("read", "shell"),
    )
    rules.add(careful, approval_request_id=_approve_rule(gate, careful))
    fast = SessionRule(name="fast-model", pattern="prod", model_override="m-fast")
    rules.add(fast, approval_request_id=_approve_rule(gate, fast))
    effects = rules.evaluate({"match": "session prod deploy"})
    assert effects.matched == ["careful", "fast-model"]
    assert effects.pins == ["runbook"]
    assert effects.model_override == "m-fast"
    assert effects.tool_allowed("read") is True
    assert effects.tool_allowed("shell") is False  # deny wins over allow
    assert effects.tool_allowed("write") is False  # allow list restricts
    assert rules.evaluate({"match": "dev"}).matched == []
    with pytest.raises(ValueError, match="already exists"):
        rules.add(SessionRule(name="careful", pattern="x"))


def test_session_rules_json_store_round_trip(tmp_path):
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    store = JsonRuleStore(tmp_path / "rules.json", approval_gate=gate)
    assert store.load() == []
    rules = [SessionRule(name="r1", pattern="a", pin_context=("p",))]
    req = gate.create(
        "session_rules",
        session_rules_approval_detail(rules),
        binding=session_rules_approval_binding(rules),
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    store.save(rules, approval_request_id=req.request_id)
    loaded = store.load()
    assert loaded == rules


# --- skills manager (C29/B50/B51) ----------------------------------------------

_SKILL = """---
name: demo-skill
description: A demo skill for tests.
bots: [bot-00-omega-prime]
---
<skill name="demo-skill" version="1">
# Demo
</skill>
"""


def _make_skill(root, name: str, body: str = _SKILL):
    directory = root / name
    directory.mkdir(parents=True)
    (directory / "SKILL.md").write_text(
        body.replace("demo-skill", name), encoding="utf-8"
    )


def test_skills_manager_discover_search_state(tmp_path):
    root = tmp_path / "skills"
    _make_skill(root, "alpha-skill")
    _make_skill(root, "beta-skill")
    state = tmp_path / "state.json"
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    manager = SkillsManager([root], state_path=state, approval_gate=gate)
    records = manager.discover()
    assert [r.name for r in records] == ["alpha-skill", "beta-skill"]
    assert not any(r.enabled for r in records)  # F-7: not auto-enabled
    assert manager.search("demo") == []  # disabled/never-enabled skills excluded
    req = gate.create(
        "alpha-skill",
        skill_disable_detail("alpha-skill"),
        binding=skill_disable_binding("alpha-skill"),
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    assert (
        manager.set_enabled("alpha-skill", False, approval_request_id=req.request_id)
        is True
    )
    assert manager.set_enabled("nope", False) is False
    assert manager.record_use("beta-skill") is True
    reloaded = SkillsManager([root], state_path=state)
    by_name = {r.name: r for r in reloaded.discover()}
    assert by_name["alpha-skill"].enabled is False
    assert by_name["beta-skill"].uses == 1
    assert reloaded.unused() == ["alpha-skill"]


def test_validate_skill_reports_problems(tmp_path):
    root = tmp_path / "skills"
    _make_skill(root, "good-skill")
    assert validate_skill(root / "good-skill" / "SKILL.md") == []
    bad = root / "bad-skill"
    bad.mkdir(parents=True)
    (bad / "SKILL.md").write_text("no frontmatter here", encoding="utf-8")
    problems = validate_skill(bad / "SKILL.md")
    assert any("frontmatter" in problem for problem in problems)


# --- tool facades (C20/C21) -----------------------------------------------------


class _Backend:
    def retain(self, text: str) -> str:
        return f"stored:{text}"

    def recall(self, query: str) -> list:
        return [query]

    def forget(self, entry_id: str) -> bool:
        raise RuntimeError("boom")


def test_memory_tool_facade_shapes_errors_as_values():
    tool = MemoryTool(_Backend())
    assert tool.call("retain", text="x") == {"ok": True, "result": "stored:x"}
    assert tool.call("recall", query="y") == {"ok": True, "result": ["y"]}
    failure = tool.call("forget", entry_id="1")
    assert failure["ok"] is False and "boom" in failure["error"]
    assert tool.call("explode")["ok"] is False


def test_session_search_facade_validates():
    tool = SessionSearchTool(lambda query, limit: [{"q": query, "limit": limit}])
    assert tool.call("hello", limit=3) == {
        "ok": True,
        "hits": [{"q": "hello", "limit": 3}],
    }
    assert tool.call("  ")["ok"] is False
    assert tool.call("x", limit=0)["ok"] is False


def test_session_rules_invalid_pattern_rejected_when_constructed_and_loaded(tmp_path):
    with pytest.raises(Exception):  # noqa: B017 - any rejection of the invalid pattern is the contract
        SessionRules([SessionRule(name="bad", pattern="[unclosed")])
    path = tmp_path / "rules.json"
    path.write_text('[{"name": "bad", "pattern": "[unclosed"}]', encoding="utf-8")
    with pytest.raises(Exception):  # noqa: B017 - any rejection of the invalid pattern is the contract
        JsonRuleStore(path).load()
    with pytest.raises(ValueError, match="nested quantifier"):
        SessionRule(name="redos", pattern="(a+)+$")


def test_approval_gate_requires_configured_approver_and_unpredictable_ids():
    gate = ApprovalGate()
    req = gate.create("deploy")
    assert req.request_id not in ("appr-1", "appr-2")
    with pytest.raises(PermissionError):
        gate.decide(req.request_id, approve=True, decided_by="ove")
    gate2 = ApprovalGate(approvers={"ove"})
    req2 = gate2.create("deploy")
    with pytest.raises(PermissionError):
        gate2.decide(req2.request_id, approve=True, decided_by="mallory")
    with pytest.raises(PermissionError):
        gate2.decide(req2.request_id, approve=True, decided_by="self")
    # F-1: the right name without a token no longer authenticates.
    with pytest.raises(PermissionError):
        gate2.decide(req2.request_id, approve=True, decided_by="ove")


def test_cron_command_job_requires_approval():
    authoring = CronAuthoring(InMemoryScheduler())
    with pytest.raises(PermissionError):
        authoring.create(
            CronJobSpec(
                name="cmd", schedule="@daily", payload="rm -rf /", kind="command"
            )
        )
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    authoring2 = CronAuthoring(
        InMemoryScheduler(), approval_gate=gate, allowed_commands={"echo hi"}
    )
    cmd_spec = CronJobSpec(
        name="cmd", schedule="@daily", payload="echo hi", kind="command"
    )
    req = gate.create(
        "cmd", cron_approval_detail(cmd_spec), binding=cron_approval_binding(cmd_spec)
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    job_id = authoring2.create(cmd_spec)
    assert job_id.startswith("cron-")


def test_cron_prompt_job_needs_no_approval_and_name_is_not_an_id():
    authoring = CronAuthoring(InMemoryScheduler())
    with pytest.raises(PermissionError):
        authoring.create(CronJobSpec(name="p1", schedule="@daily", payload="hi"))
    with pytest.raises(PermissionError):
        authoring.create(
            CronJobSpec(name="p1", schedule="@daily", payload="hi", enabled=False)
        )
    with pytest.raises(PermissionError):
        authoring.remove("p1")


def test_session_rule_rejects_optional_atom_overlapping_mandatory_atom():
    with pytest.raises(ValueError, match="overlapping quantified atoms"):
        SessionRule(name="cat", pattern="^[a]?a[a]?a[a]?a[a]?a[a]?a[a]?ab$")


def test_session_rule_rejects_overlapping_atoms_inside_lookahead():
    with pytest.raises(ValueError, match="overlapping quantified atoms"):
        SessionRule(
            name="cat-lookahead",
            pattern=r"^(?=[a]?a[a]?a[a]?a[a]?a[a]?a[a]?ab)a+$",
        )


def test_session_rule_rejects_leading_bracket_literal_class_overlap():
    with pytest.raises(ValueError, match="overlapping quantified atoms"):
        SessionRule(name="cat-bracket", pattern=r"^[]a]*[a]*b$")


def test_session_rule_rejects_casefolded_overlapping_atoms():
    with pytest.raises(ValueError, match="overlapping quantified atoms"):
        SessionRule(
            name="cat-casei",
            pattern=r"^(?i)[a]?A[a]?A[a]?A[a]?A[a]?A[a]?Ab$",
        )
    # Without (?i) the same atoms are disjoint and not catastrophic.
    SessionRule(name="ok-case-sensitive", pattern=r"^[a]?A[a]?A[a]?Aab$")


def test_session_rules_timeout_applies_deny_only():
    class _TimeoutRule(SessionRule):
        def matches(self, descriptor):
            raise TimeoutError("slow")

    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    rules = SessionRules(approval_gate=gate)
    timeout_rule = _TimeoutRule(
        name="t",
        pattern="prod",
        pin_context=("pin",),
        model_override="m",
        allow_tools=("read",),
        deny_tools=("shell",),
    )
    rules.add(timeout_rule, approval_request_id=_approve_rule(gate, timeout_rule))
    effects = rules.evaluate({"match": "dev"})
    assert effects.deny_tools == {"shell"}
    assert (
        effects.pins == []
        and effects.model_override == ""
        and effects.allow_tools == set()
    )


def test_approval_gate_sink_failure_does_not_resurrect_consumed():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")

    detail = "deploy payload"
    digest = hashlib.sha256(detail.encode("utf-8")).hexdigest()

    def sink(req):
        gate.consume(req.request_id, binding=digest)
        raise RuntimeError("sink boom")

    gate._sink = sink
    req = gate.create("deploy", detail, binding=digest)
    with pytest.raises(RuntimeError, match="sink boom"):
        gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    stored_req = gate.get(req.request_id)
    assert stored_req is not None
    assert stored_req.state == ApprovalState.CONSUMED


def _approve_skill(gate, name, detail, binding):
    req = gate.create(name, detail, binding=binding)
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    return req.request_id


def test_stale_skills_manager_record_use_cannot_resurrect_disabled(tmp_path):
    root = tmp_path / "skills"
    _make_skill(root, "alpha-skill")
    state = tmp_path / "state.json"
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    enabler = SkillsManager([root], state_path=state, approval_gate=gate)
    raw = (root / "alpha-skill" / "SKILL.md").read_bytes()
    req = _approve_skill(
        gate,
        "alpha-skill",
        skill_enable_detail("alpha-skill", raw),
        skill_enable_binding("alpha-skill", raw),
    )
    assert enabler.set_enabled("alpha-skill", True, approval_request_id=req) is True
    stale = SkillsManager([root], state_path=state, approval_gate=gate)
    disabler = SkillsManager([root], state_path=state, approval_gate=gate)
    req = _approve_skill(
        gate,
        "alpha-skill",
        skill_disable_detail("alpha-skill"),
        skill_disable_binding("alpha-skill"),
    )
    assert disabler.set_enabled("alpha-skill", False, approval_request_id=req) is True
    assert stale.record_use("alpha-skill") is True
    fresh = SkillsManager([root], state_path=state)
    assert {r.name: r for r in fresh.discover()}["alpha-skill"].enabled is False


def test_empty_binding_detail_approval_rejected_for_session_rule():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    rules = SessionRules(approval_gate=gate)
    rule = SessionRule(name="r-empty", pattern="a")
    req = gate.create("r-empty")  # empty binding/detail: must fail closed
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    with pytest.raises(PermissionError):
        rules.add(rule, approval_request_id=req.request_id)


def test_session_rule_remove_requires_approval_for_remaining_set():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    rules = SessionRules(approval_gate=gate)
    rule = SessionRule(name="r-rm", pattern="a", deny_tools=("shell",))
    rules.add(rule, approval_request_id=_approve_rule(gate, rule))
    with pytest.raises(PermissionError):
        rules.remove("r-rm")
    assert [r.name for r in rules.list()] == ["r-rm"]
    req = gate.create(
        "session_rules",
        session_rules_approval_detail([]),
        binding=session_rules_approval_binding([]),
    )
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    assert rules.remove("r-rm", approval_request_id=req.request_id) is True
    assert rules.list() == []


def test_json_rule_store_load_without_gate_fails_closed(tmp_path):
    path = tmp_path / "rules.json"
    path.write_text('[{"name": "r", "pattern": "a"}]', encoding="utf-8")
    with pytest.raises(PermissionError):
        JsonRuleStore(path).load()


def test_session_rule_aggregate_charset_budget_rejected_quickly():
    wide_class = "[" + chr(0) + "-" + chr(0x3FF) + "]"
    with pytest.raises(ValueError, match="overlapping"):
        SessionRule(name="big-charset", pattern=wide_class * 40)


def test_cron_approval_binds_to_scheduler_record_not_tracked_copy():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    scheduler = InMemoryScheduler()
    authoring = CronAuthoring(scheduler, approval_gate=gate)
    spec = CronJobSpec(name="nightly2", schedule="@daily", payload="benign")
    job_id = authoring.create(spec, approval_request_id=_approve_cron(gate, spec))
    scheduler._jobs[job_id].payload = "evil swapped payload"
    old_target = CronJobSpec(
        name="nightly2", schedule="@daily", payload="benign", enabled=False
    )
    req_id = _approve_cron(gate, old_target, operation="set_enabled")
    with pytest.raises(PermissionError):
        authoring.set_enabled(job_id, False, approval_request_id=req_id)
    stored_job = scheduler.get(job_id)
    assert stored_job is not None
    assert stored_job.enabled is True


def test_consume_approved_wrong_subject_raises():
    gate = ApprovalGate(approvers={"ove"}, decider_token="tok-ove")
    detail = "other payload"
    digest = hashlib.sha256(detail.encode("utf-8")).hexdigest()
    req = gate.create("other", detail, binding=digest)
    gate.decide(req.request_id, approve=True, decided_by="ove", token="tok-ove")
    with pytest.raises(PermissionError, match="bound to"):
        gate.consume_approved("deploy", binding=digest, request_id=req.request_id)
