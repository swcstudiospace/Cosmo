"""Muse session provider (Provider-in-Reverse, owner ruling
2026-12-23): the loop's model calls are Session Provider dispatches
on the harness bridge, fulfilled by a Muse seat.

These tests run behind a fake bridge client whose scripted seat
double fulfils dispatches in-process — the same discipline as
``FakeTransport`` for the wire providers. The seat double reads the
request file the provider wrote and verifies its attachment hash,
so the by-reference channel is exercised end to end. The live proof
(a real Muse seat) is a programme record, not a unit test.
"""

import hashlib
import json

import pytest

from omega_prime.providers.base import ProviderError
from omega_prime.providers.claude_seat import render_model_seat
from omega_prime.providers.claude_session import ClaudeSessionModel

TOOLS = [
    {"type": "function",
     "function": {"name": "lead_brief", "description": "brief",
                  "parameters": {"type": "object", "properties": {}}}},
    {"type": "function",
     "function": {"name": "omega_capacity", "description": "capacity",
                  "parameters": {"type": "object", "properties": {}}}},
]


class FakeClock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        return self.t

    def sleep(self, s):
        self.t += s


class FakeBridge:
    """In-memory bridge contract + a scripted seat.

    ``script`` entries are consumed one per model-turn dispatch:
    an assistant-message dict (seat returns it), ``("fail", summary)``
    (seat completes FAILED), ``("no-event",)`` (seat completes with
    no response event), ``("ignore",)`` (nobody ever claims it).
    """

    def __init__(self, request_dir, script=(), create_refusal=None):
        self.request_dir = request_dir
        self.script = list(script)
        self.create_refusal = create_refusal
        self.created = []
        self.dispatches = {}
        self.events = {}
        self._acted = set()
        self._n = 0

    # -- provider-facing contract -----------------------------------
    def create_dispatch(self, body):
        if self.create_refusal is not None:
            return self.create_refusal
        self._n += 1
        dispatch_id = f"dsp-fake{self._n:04d}"
        self.created.append(body)
        self.dispatches[dispatch_id] = {
            "dispatch_id": dispatch_id, "status": "QUEUED", "summary": ""}
        self.events[dispatch_id] = []
        return 202, {"dispatch_id": dispatch_id, "status": "QUEUED"}

    def get_dispatch(self, dispatch_id):
        self._seat_act(dispatch_id)
        return 200, dict(self.dispatches[dispatch_id])

    def get_events(self, dispatch_id):
        return 200, {"events": list(self.events[dispatch_id])}

    # -- the scripted seat ---------------------------------------------
    def _seat_act(self, dispatch_id):
        if dispatch_id in self._acted:
            return
        self._acted.add(dispatch_id)
        if not self.script:
            return
        action = self.script.pop(0)
        if action == ("ignore",):
            return
        body = self.created[-1]
        attachment = body["arguments"]["attachments"][0]
        blob = (self.request_dir / attachment["name"]).read_bytes()
        assert hashlib.sha256(blob).hexdigest() == attachment["sha256"]
        assert len(blob) == attachment["size"]
        request = json.loads(blob)
        record = self.dispatches[dispatch_id]
        if isinstance(action, tuple) and action[0] == "fail":
            record["status"] = "FAILED"
            record["summary"] = action[1]
            return
        record["status"] = "COMPLETED"
        if action == ("no-event",):
            return
        self.events[dispatch_id].append({
            "class": "session.event",
            "author": "seat-model-test",
            "payload": {"kind": "model.response",
                        "request_id": request["request_id"],
                        "message": action},
        })


def make_model(tmp_path, script=(), **kw):
    bridge = FakeBridge(tmp_path, script)
    clock = FakeClock()
    model = ClaudeSessionModel(
        bridge, request_dir=tmp_path, clock=clock, sleeper=clock.sleep,
        poll_interval_s=1.0, **kw)
    return model, bridge


UNREACHABLE = ("claude-session bridge unreachable: "
               "<urlopen error [Errno 111] Connection refused>")


class RestartingBridge(FakeBridge):
    """A bridge that dies mid-poll and restarts (the renewal-cycle
    class that stranded the live trace's second turn).

    ``drops`` maps a dispatch ordinal (1 = first created) to how
    many of its initial ``get_dispatch`` polls raise the
    bridge-unreachable error. On the last dropped poll the scripted
    seat finishes the dispatch anyway — its completion lands on the
    restarted process, exactly as the live seat's did — unless
    ``finish_on_drop`` is False. ``events_drop_calls`` makes the
    first N ``get_events`` calls raise unreachable too (the bridge
    dropping again between the status read and the events read).
    """

    def __init__(self, request_dir, script=(), drops=None,
                 finish_on_drop=True, events_drop_calls=0):
        super().__init__(request_dir, script)
        self.drops = dict(drops or {})
        self.finish_on_drop = finish_on_drop
        self.events_drop_calls = events_drop_calls
        self._ordinals = {}
        self._polls = {}
        self._events_dropped = 0

    def create_dispatch(self, body):
        status, payload = super().create_dispatch(body)
        if payload.get("dispatch_id"):
            self._ordinals[payload["dispatch_id"]] = self._n
        return status, payload

    def get_dispatch(self, dispatch_id):
        allowed = self.drops.get(self._ordinals.get(dispatch_id, 0), 0)
        seen = self._polls.get(dispatch_id, 0)
        self._polls[dispatch_id] = seen + 1
        if seen < allowed:
            if seen == allowed - 1 and self.finish_on_drop:
                self._seat_act(dispatch_id)
            raise ProviderError(UNREACHABLE)
        return super().get_dispatch(dispatch_id)

    def get_events(self, dispatch_id):
        if self._events_dropped < self.events_drop_calls:
            self._events_dropped += 1
            raise ProviderError(UNREACHABLE)
        return super().get_events(dispatch_id)


def make_restarting_model(tmp_path, script=(), drops=None,
                          deadline_s=1200.0, **bridge_kw):
    bridge = RestartingBridge(tmp_path, script, drops=drops, **bridge_kw)
    clock = FakeClock()
    model = ClaudeSessionModel(
        bridge, request_dir=tmp_path, clock=clock, sleeper=clock.sleep,
        poll_interval_s=1.0, deadline_s=deadline_s)
    return model, bridge


def test_complete_returns_seat_text_message(tmp_path):
    model, _ = make_model(tmp_path, script=[
        {"role": "assistant", "content": "the desk is healthy",
         "finish_reason": "stop"}])
    row = model.complete([{"role": "user", "content": "status?"}], TOOLS)
    assert row == {"role": "assistant", "content": "the desk is healthy",
                   "finish_reason": "stop"}
    assert model.last_usage is None
    assert model.last_fallback is False


def test_tool_calls_normalized_to_wire_shape(tmp_path):
    model, _ = make_model(tmp_path, script=[
        {"role": "assistant", "content": "",
         "tool_calls": [{"type": "function",
                         "function": {"name": "lead_brief",
                                      "arguments": {"verbose": True}}}],
         "finish_reason": "tool_calls"}])
    row = model.complete([{"role": "user", "content": "look"}], TOOLS)
    (call,) = row["tool_calls"]
    assert call["type"] == "function"
    assert call["id"]  # filled when the seat omits it
    assert call["function"]["name"] == "lead_brief"
    assert json.loads(call["function"]["arguments"]) == {"verbose": True}


def test_unoffered_tool_is_refused_at_the_seam(tmp_path):
    model, _ = make_model(tmp_path, script=[
        {"role": "assistant", "content": "",
         "tool_calls": [{"id": "c1", "type": "function",
                         "function": {"name": "deploy_everything",
                                      "arguments": "{}"}}]}])
    with pytest.raises(ProviderError, match="not offered"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)


def test_seat_failure_names_the_summary(tmp_path):
    model, _ = make_model(tmp_path, script=[("fail", "request unreadable")])
    with pytest.raises(ProviderError, match="FAILED: request unreadable"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)


def test_completed_without_response_event_fails_closed(tmp_path):
    model, _ = make_model(tmp_path, script=[("no-event",)])
    with pytest.raises(ProviderError, match=r"without a model\.response"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)


def test_deadline_names_dispatch_and_state(tmp_path):
    model, bridge = make_model(tmp_path, script=[("ignore",)],
                               deadline_s=5.0)
    with pytest.raises(ProviderError, match="unfulfilled"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)
    # The dispatch is left open (a caller deadline never kills the
    # session); nothing was fabricated.
    assert bridge.dispatches[model.last_dispatch_id]["status"] == "QUEUED"


def test_create_refusal_names_the_bridge_code(tmp_path):
    bridge = FakeBridge(tmp_path, create_refusal=(
        403, {"error_code": "GATE_REFUSAL",
              "detail": "hourly dispatch bound reached (10)"}))
    model = ClaudeSessionModel(bridge, request_dir=tmp_path)
    with pytest.raises(ProviderError, match="GATE_REFUSAL"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)


def test_request_rides_by_reference_not_in_the_prompt(tmp_path):
    model, bridge = make_model(tmp_path, script=[
        {"role": "assistant", "content": "ok", "finish_reason": "stop"}])
    secret_transcript = "TRANSCRIPT-MARKER-12345"
    model.complete([{"role": "user", "content": secret_transcript}], TOOLS)
    (body,) = bridge.created
    args = body["arguments"]
    assert args["required_capabilities"] == ["model-turn"]
    assert args["tier"] == "ember"
    assert secret_transcript not in args["prompt"]
    (attachment,) = args["attachments"]
    blob = (tmp_path / attachment["name"]).read_bytes()
    assert hashlib.sha256(blob).hexdigest() == attachment["sha256"]
    request = json.loads(blob)
    assert request["kind"] == "model-turn"
    assert request["messages"][0]["content"] == secret_transcript
    assert request["tools"] == TOOLS
    assert body["idempotency_key"] == request["request_id"]


def test_model_seat_render_is_deterministic_and_bounded():
    a = render_model_seat("seat-model-test", max_turns=7)
    b = render_model_seat("seat-model-test", max_turns=7)
    assert a == b
    assert "seat-model-test" in a
    assert "at most 7 model turns" in a
    for rule in ("model-turn", "model.response", "RELEASE",
                 "Never invent a tool result", "never execute"):
        assert rule in a


# -- through the production caller ------------------------------------

def test_loop_runner_drives_a_dispatch_through_the_session_model(tmp_path):
    """The W5 production path with the Muse session provider wired:
    the seat's tool call executes through the interface surface and
    its final text completes the dispatch."""
    from omega_prime.interface import InterfaceService, LoopRunner
    from omega_prime.interface.events import InMemoryBus
    from omega_prime.interface.roster import RepoSkills
    from omega_prime.interface.store import SqliteLedger

    skills_root = tmp_path / "skills"
    (skills_root / "alpha-skill").mkdir(parents=True)
    (skills_root / "alpha-skill" / "SKILL.md").write_text(
        "---\nname: alpha-skill\n---\nAlpha.\n")
    skills = RepoSkills(skills_root)
    surface = [{"name": "lead_brief", "description": "brief",
                "inputSchema": {"type": "object"}}]
    svc = InterfaceService(
        SqliteLedger(str(tmp_path / "ledger.db")), InMemoryBus(),
        tmp_path / "run",
        discovery=lambda: surface, skills_provider=skills,
        tool_executor=lambda tool, args: {"tool": tool, "arguments": args},
        skill_executor=skills.load)
    assembled = tmp_path / "OMEGA_PRIME.xml"
    assembled.write_text("<assembled>SEAT-LAW</assembled>")
    svc.assembled_prompt_path = assembled

    request_dir = tmp_path / "requests"
    request_dir.mkdir()
    model, _bridge = make_model(request_dir, script=[
        {"role": "assistant", "content": "",
         "tool_calls": [{"id": "c1", "type": "function",
                         "function": {"name": "lead_brief",
                                      "arguments": "{}"}}],
         "finish_reason": "tool_calls"},
        {"role": "assistant", "content": "report: the desk answered",
         "finish_reason": "stop"},
    ])
    runner = LoopRunner(svc, session_model=model)
    record = svc.dispatch("operator", {"prompt": "assess the desk",
                                       "idempotency_key": "pf-1"})
    final = runner.run_dispatch(record["dispatch_id"])
    assert final["status"] == "COMPLETED"
    assert "report: the desk answered" in final["summary"]
    receipts = [r for r in svc.ledger.receipts()
                if r["dispatch_id"] == record["dispatch_id"]]
    assert any(r["tool"] == "lead_brief" and r["outcome"] == "ok"
               for r in receipts)


# -- bridge restarts inside the polling window -------------------------

def test_poll_survives_bridge_restart_and_consumes_the_turn(tmp_path):
    """The live re-run's failure, replayed: the bridge dies mid-poll
    and the seat's completion lands on the restarted process. The
    provider re-reads the dispatch state on reconnection and
    consumes the turn instead of failing the run."""
    model, bridge = make_restarting_model(tmp_path, script=[
        {"role": "assistant", "content": "report: written during the outage",
         "finish_reason": "stop"}], drops={1: 3})
    row = model.complete([{"role": "user", "content": "report"}], TOOLS)
    assert row == {"role": "assistant",
                   "content": "report: written during the outage",
                   "finish_reason": "stop"}
    assert bridge.dispatches[model.last_dispatch_id]["status"] == "COMPLETED"


def test_events_read_drop_after_restart_recovers(tmp_path):
    """The bridge answers the status read, then drops again before
    the events read: the provider falls back into the recovery poll
    and still consumes the completed turn."""
    model, _ = make_restarting_model(tmp_path, script=[
        {"role": "assistant", "content": "ok", "finish_reason": "stop"}],
        events_drop_calls=1)
    row = model.complete([{"role": "user", "content": "look"}], TOOLS)
    assert row["content"] == "ok"


def test_bridge_down_past_deadline_fails_named(tmp_path):
    """Recovery is bounded by the same deadline: a bridge that never
    comes back fails the call with the named unreachable error, and
    the dispatch is left open — nothing is fabricated or cancelled."""
    model, bridge = make_restarting_model(
        tmp_path, script=[("ignore",)], drops={1: 10 ** 6},
        finish_on_drop=False, deadline_s=5.0)
    with pytest.raises(ProviderError, match="still unreachable"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)
    assert bridge.dispatches[model.last_dispatch_id]["status"] == "QUEUED"


def test_dispatch_failed_during_outage_fails_named(tmp_path):
    """A dispatch that FAILED while the bridge was down fails the
    call with that named state on reconnection — the failure is
    surfaced, never consumed as a response."""
    model, _ = make_restarting_model(
        tmp_path, script=[("fail", "seat died in the restart")],
        drops={1: 2})
    with pytest.raises(ProviderError, match="FAILED: seat died in the restart"):
        model.complete([{"role": "user", "content": "look"}], TOOLS)


def test_loop_runner_completes_across_a_bridge_restart(tmp_path):
    """The production caller across the exact live shape: turn 1
    clean, turn 2's bridge restarts mid-poll with the seat's report
    landing on the restarted process — the interface dispatch still
    COMPLETES carrying the report."""
    from omega_prime.interface import InterfaceService, LoopRunner
    from omega_prime.interface.events import InMemoryBus
    from omega_prime.interface.roster import RepoSkills
    from omega_prime.interface.store import SqliteLedger

    skills_root = tmp_path / "skills"
    (skills_root / "alpha-skill").mkdir(parents=True)
    (skills_root / "alpha-skill" / "SKILL.md").write_text(
        "---\nname: alpha-skill\n---\nAlpha.\n")
    skills = RepoSkills(skills_root)
    surface = [{"name": "lead_brief", "description": "brief",
                "inputSchema": {"type": "object"}}]
    svc = InterfaceService(
        SqliteLedger(str(tmp_path / "ledger.db")), InMemoryBus(),
        tmp_path / "run",
        discovery=lambda: surface, skills_provider=skills,
        tool_executor=lambda tool, args: {"tool": tool, "arguments": args},
        skill_executor=skills.load)
    assembled = tmp_path / "OMEGA_PRIME.xml"
    assembled.write_text("<assembled>SEAT-LAW</assembled>")
    svc.assembled_prompt_path = assembled

    request_dir = tmp_path / "requests"
    request_dir.mkdir()
    model, _bridge = make_restarting_model(request_dir, script=[
        {"role": "assistant", "content": "",
         "tool_calls": [{"id": "c1", "type": "function",
                         "function": {"name": "lead_brief",
                                      "arguments": "{}"}}],
         "finish_reason": "tool_calls"},
        {"role": "assistant", "content": "report: survived the restart",
         "finish_reason": "stop"},
    ], drops={2: 2})
    runner = LoopRunner(svc, session_model=model)
    record = svc.dispatch("operator", {"prompt": "assess the desk",
                                       "idempotency_key": "pf-restart"})
    final = runner.run_dispatch(record["dispatch_id"])
    assert final["status"] == "COMPLETED"
    assert "report: survived the restart" in final["summary"]
    receipts = [r for r in svc.ledger.receipts()
                if r["dispatch_id"] == record["dispatch_id"]]
    assert any(r["tool"] == "lead_brief" and r["outcome"] == "ok"
               for r in receipts)
