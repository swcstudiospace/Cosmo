"""Wave 5: agent loop wiring (contract §8.3, conformance C-02 + the
C-04 loop half + C-05 into a running session).

The production caller (`omega_prime/interface/loop_runner.py`) drives
a claimed dispatch through seat generation (§8.2) and
`OmegaPrimeAgent.run` to a terminal §3 lifecycle state. The model sits
at the repo's existing provider seam (`ScriptedModel`, the same seam
`evals/runner.py` uses); tool execution goes through the service's
invocation surface with a fake executor standing in for the Wave 4
MCP stdio executor, so every loop tool call lands a §7.3 receipt.
"""

import threading
import time

import pytest

from omega_prime.agent.model import ScriptedModel
from omega_prime.interface import (HitlClarifyInteraction, InterfaceService,
                                   LoopRunner, RefusalError)
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.store import SqliteLedger

TOOLS = [{"name": "lead_brief", "description": "brief",
          "inputSchema": {"type": "object"}},
         {"name": "clarify", "description": "ask the operator",
          "inputSchema": {"type": "object",
                          "properties": {"question": {"type": "string"}},
                          "required": ["question"]}},
         {"name": "skill_view", "description": "load a skill",
          "inputSchema": {"type": "object",
                          "properties": {"name": {"type": "string"}},
                          "required": ["name"]}},
         {"name": "write_file", "description": "write (blocked category)",
          "inputSchema": {"type": "object"}}]


class Clock:
    def __init__(self):
        self.t = 1_700_000_000.0

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


@pytest.fixture()
def svc(tmp_path):
    clock = Clock()
    skills_root = tmp_path / "skills"
    d = skills_root / "alpha-skill"
    d.mkdir(parents=True)
    (d / "SKILL.md").write_text("---\nname: alpha-skill\n---\nAlpha.\n")
    from omega_prime.interface.roster import RepoSkills
    skills = RepoSkills(skills_root)
    s = InterfaceService(
        SqliteLedger(str(tmp_path / "ledger.db")), InMemoryBus(),
        tmp_path / "run", clock=clock,
        discovery=lambda: TOOLS, skills_provider=skills,
        tool_executor=lambda tool, args: {"tool": tool, "arguments": args},
        skill_executor=skills.load)
    s._clock = clock
    assembled = tmp_path / "OMEGA_PRIME.xml"
    assembled.write_text("<assembled>SEAT-LAW</assembled>")
    s.assembled_prompt_path = assembled
    return s


def dispatch(svc, prompt="do the thing", idem="w5-1", **kw):
    return svc.dispatch("operator", {"prompt": prompt,
                                     "idempotency_key": idem, **kw})


def tool_call(name, arguments, call_id="call-1"):
    import json as _json
    return {"role": "assistant", "content": "", "tool_calls": [
        {"id": call_id, "type": "function",
         "function": {"name": name,
                      "arguments": _json.dumps(arguments)}}]}


def text(content):
    return {"role": "assistant", "content": content}


def runner(svc, model, **kw):
    kw.setdefault("poll_interval_s", 0.01)
    return LoopRunner(svc, model_factory=lambda d, seat: model, **kw)


# --- the end-to-end production path (C-02) --------------------------------

def test_dispatch_drives_through_loop_to_completed(svc):
    d = dispatch(svc)
    model = ScriptedModel([
        tool_call("lead_brief", {"q": 1}),
        text("all done"),
    ])
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    assert done["status"] == "COMPLETED"
    assert done["summary"] == "all done"
    assert done["stats"]["tool_calls"] == 1
    # §7.3 receipt for the loop's tool call, through the surface.
    receipts = [r for r in svc.ledger.receipts() if r.get("tool") == "lead_brief"]
    assert len(receipts) == 1 and receipts[0]["outcome"] == "ok"
    assert receipts[0]["caller"] == "claude-seat"
    # The seat the model saw is §8.2's composition, in order: verbatim
    # prompt, assembled logic, fixed protocol block.
    first_user = next(m for m in model.seen[0] if m.get("role") == "user")
    content = first_user["content"]
    assert content.index("do the thing") < content.index("SEAT-LAW")
    assert content.index("SEAT-LAW") < content.index("INTERFACE PROTOCOL")
    # Terminal is exactly-once: re-driving returns the record, no re-run.
    again = runner(svc, ScriptedModel([text("second run")])).run_dispatch(
        d["dispatch_id"])
    assert again["status"] == "COMPLETED" and again["summary"] == "all done"


def test_run_next_claims_oldest_queued(svc):
    d = dispatch(svc)
    model = ScriptedModel([text("ok")])
    done = runner(svc, model).run_next()
    assert done["dispatch_id"] == d["dispatch_id"]
    assert done["status"] == "COMPLETED"
    assert runner(svc, model).run_next() is None


def test_blocked_category_inside_loop_is_refused_not_executed(svc):
    d = dispatch(svc)
    model = ScriptedModel([
        tool_call("write_file", {"path": "x", "content": "y"}),
        text("finished anyway"),
    ])
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    assert done["status"] == "COMPLETED"
    receipts = [r for r in svc.ledger.receipts() if r.get("tool") == "write_file"]
    assert receipts and receipts[0]["outcome"] == "refused"
    assert receipts[0]["error_code"] == "GATE_REFUSAL"
    assert svc.ledger.refusals(), "the refusal is on the ledger (§7.4)"


def test_skill_view_inside_loop_loads_repo_skill(svc):
    d = dispatch(svc)
    model = ScriptedModel([
        tool_call("skill_view", {"name": "alpha-skill"}),
        text("skill applied"),
    ])
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    assert done["status"] == "COMPLETED"
    receipts = [r for r in svc.ledger.receipts() if r.get("skill") == "alpha-skill"]
    assert len(receipts) == 1 and receipts[0]["outcome"] == "ok"
    tool_rows = [m for m in model.seen[-1] if m.get("role") == "tool"]
    assert any("Alpha." in str(m.get("content")) for m in tool_rows)


def test_loop_failure_writes_failed_terminal(svc):
    d = dispatch(svc)

    class Boom:
        def complete(self, messages, tools=None):
            raise RuntimeError("provider down")

    done = runner(svc, Boom()).run_dispatch(d["dispatch_id"])
    assert done["status"] == "FAILED"
    assert "provider down" in done["summary"]
    with pytest.raises(RefusalError):  # terminal is final (§3.1)
        svc.complete("claude-seat", d["dispatch_id"], done["seat_id"], "again")


def test_no_provider_configured_refuses_and_leaves_queued(svc):
    d = dispatch(svc)
    bare = LoopRunner(svc)  # neither factory nor descriptor
    with pytest.raises(RefusalError) as e:
        bare.run_dispatch(d["dispatch_id"])
    assert e.value.code == "UPSTREAM_ERROR"
    # Fail-closed happened before any claim: still QUEUED, re-drivable.
    assert svc.ledger.get_dispatch(d["dispatch_id"])["status"] == "QUEUED"


def test_other_seats_dispatch_is_not_taken_over(svc):
    d = dispatch(svc)
    svc.claim("claude-seat", d["dispatch_id"], "seat-other")
    svc.start("claude-seat", d["dispatch_id"], "seat-other")
    with pytest.raises(RefusalError) as e:
        runner(svc, ScriptedModel([text("x")])).run_dispatch(d["dispatch_id"])
    assert e.value.code == "GATE_REFUSAL"


# --- clarify -> HITL relay (C-04, loop half) --------------------------------

def _answer_when_open(svc, dispatch_id, answer, errors):
    deadline = time.time() + 10
    while time.time() < deadline:
        for h in svc.ledger.hitl_for_dispatch(dispatch_id):
            if h["status"] == "open":
                try:
                    svc.answer_hitl("operator", dispatch_id,
                                    h["hitl_id"], answer)
                except Exception as exc:  # recorded, asserted by the test
                    errors.append(exc)
                return
        time.sleep(0.01)
    errors.append(AssertionError("no HITL question was raised"))


def test_clarify_becomes_hitl_question_and_answer_resumes(svc):
    d = dispatch(svc)
    model = ScriptedModel([
        tool_call("clarify", {"question": "which target?"}),
        text("used the answer"),
    ])
    errors = []
    operator = threading.Thread(
        target=_answer_when_open,
        args=(svc, d["dispatch_id"], "the second one", errors))
    operator.start()
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    operator.join(timeout=10)
    assert not errors
    assert done["status"] == "COMPLETED"
    assert done["stats"]["hitl"] == 1
    hitl = svc.ledger.hitl_for_dispatch(d["dispatch_id"])
    assert hitl[0]["question"] == "which target?"
    assert hitl[0]["status"] == "answered"
    assert hitl[0]["answer"] == "the second one"
    # The relayed answer reached the model as the clarify tool result.
    tool_rows = [m for m in model.seen[-1] if m.get("role") == "tool"]
    assert any("the second one" in str(m.get("content")) for m in tool_rows)
    classes = [e["class"] for e in svc.ledger.events(d["dispatch_id"])]
    assert "hitl.question" in classes and "hitl.answer" in classes


def test_clarify_expiry_fails_dispatch_with_hitl_expired(svc):
    d = dispatch(svc)
    model = ScriptedModel([
        tool_call("clarify", {"question": "anyone there?"}),
        text("never reached"),
    ])

    def expire():
        deadline = time.time() + 10
        while time.time() < deadline:
            if svc.ledger.hitl_for_dispatch(d["dispatch_id"]):
                svc._clock.advance(90001)  # past hitl_expiry_s
                return
            time.sleep(0.01)

    watcher = threading.Thread(target=expire)
    watcher.start()
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    watcher.join(timeout=10)
    assert done["status"] == "FAILED"
    assert "HITL_EXPIRED" in done["summary"]
    assert "no answer was invented" in done["summary"]
    classes = [e["class"] for e in svc.ledger.events(d["dispatch_id"])]
    assert "hitl.expired" in classes


def test_hitl_interaction_returns_relayed_answer(svc):
    d = dispatch(svc)
    svc.claim("claude-seat", d["dispatch_id"], "seat-1")
    svc.start("claude-seat", d["dispatch_id"], "seat-1")
    interaction = HitlClarifyInteraction(
        svc, d["dispatch_id"], seat_id="seat-1", poll_interval_s=0.01)
    errors = []
    operator = threading.Thread(
        target=_answer_when_open,
        args=(svc, d["dispatch_id"], "verbatim answer", errors))
    operator.start()
    assert interaction.ask("which one?") == "verbatim answer"
    operator.join(timeout=10)
    assert not errors
    assert svc.ledger.get_dispatch(d["dispatch_id"])["status"] == "RUNNING"


# --- steering pulled by the running session (§6, C-05) ----------------------

def test_steering_pulled_in_order_into_running_session(svc):
    d = dispatch(svc)
    svc.steer("operator", d["dispatch_id"], "first steer")
    svc.steer("operator", d["dispatch_id"], "second steer")
    model = ScriptedModel([
        tool_call("lead_brief", {}),
        text("steered"),
    ])
    done = runner(svc, model).run_dispatch(d["dispatch_id"])
    assert done["status"] == "COMPLETED"
    assert done["stats"]["steerings"] == 2
    # Pulled at a turn boundary and delivered to the session in order:
    # the second model call saw both steers, first before second.
    second_call = model.seen[1]
    steer_rows = [str(m.get("content")) for m in second_call
                  if m.get("role") == "user"
                  and "first steer" in str(m.get("content"))]
    assert steer_rows, "the steer row reached the running session"
    assert "first steer" in steer_rows[0]
    assert "second steer" in steer_rows[0]
    assert steer_rows[0].index("first steer") < steer_rows[0].index("second steer")
