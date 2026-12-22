"""Production caller for the agent loop (contract §8.3, conformance C-02).

Wave 5 wiring. Until this module, `OmegaPrimeAgent.run` /
`run_conversation` had no production caller: only tests and the eval
runner invoked the loop, and `agent/delegate.py`'s `delegate_task` is
an internal fan-out helper, not an interface. This module is the
caller the contract requires (§8.3): the interface service acting
under §8.2 — no other production caller is conformant.

What a run does, in order:

1. Takes a CLAIMED dispatch (claiming a QUEUED one first, as the
   `claude-seat` principal) and moves it to RUNNING through the §3
   lifecycle. A terminal dispatch is returned untouched — terminal
   transitions are exactly-once, and re-driving one is refused by the
   service, never attempted here.
2. Generates the seat deterministically per §8.2
   (`InterfaceService.generate_seat`: dispatch verbatim + assembled
   OMEGA_PRIME.xml + the fixed protocol block) and composes the seat
   message from exactly those three parts, in that order.
3. Builds the loop's tool registry from the interface's own surface:
   every tool capability discovery lists is registered with a handler
   that executes through `InterfaceService.invoke_tool` — the §7
   surface whose default executor is the Wave 4 `McpStdioExecutor`
   and whose §7.3 receipt is written per call. The §7.4 gate is the
   service's, unchanged: a blocked category comes back as a refused
   receipt and surfaces to the model as a tool error, never as an
   execution. There is no fallback across tool surfaces (§1.3): a
   dispatch bound to the Omega Prime surface executes through it or
   fails on the record. Two names are intercepted before the surface
   because the contract assigns them their own paths:
   - `clarify` is the loop's clarify path, owned by §5: its handler
     runs `omega_prime.tools.clarify.clarify` against a
     `HitlClarifyInteraction`, which raises the question through the
     HITL relay and returns the relayed answer (the C-04 loop half).
   - `skill_view` is a skill load, owned by §7.2: its handler runs
     `InterfaceService.invoke_skill`, whose default executor is the
     Wave 4 `RepoSkills` loader, with its own §7.3 receipt.
4. Pulls steering (§6) into the running session: a `before_model`
   hook pulls new `steering.intent` events in seq order at each turn
   boundary and injects them verbatim through the loop's own steer
   queue — pulled by the session, never pushed into a running turn.
5. Drives `OmegaPrimeAgent.run` and writes the outcome back through
   the §3 lifecycle exactly once: the loop finalizer's own
   `completed` verdict maps to COMPLETED with the final response as
   the summary; anything else maps to FAILED with the turn exit
   reason named. A HITL question that expires unanswered fails the
   dispatch with `HITL_EXPIRED` in the summary — no answer is ever
   invented (§5).

The model sits at the repo's existing provider seam, and the
production provider is Muse itself (Provider-in-Reverse, owner
ruling 2026-12-23): pass `session_model` — a
`omega_prime.providers.claude_session.ClaudeSessionModel` — and
every loop model call is fulfilled by a Muse seat through the
estate's Session Provider machinery. A caller may still inject a
`model_factory` (dispatch, seat) -> Model (tests use it with
`ScriptedModel`). The older `model_descriptor` path, routed through
`OmegaPrimeAgent.from_prime`, is deprecated: it is the standalone-
bot provider logic the owner ruled accidental (the Prime native
package it loads was retired with the prime-agent submodule), kept
parseable for the record and used by no production caller. The
interface holds no model credential and invents no provider
(contract §0): with no model configured at all, `run_dispatch`
refuses with `UPSTREAM_ERROR` and leaves the dispatch QUEUED.
"""

import time

from omega_prime.agent.harness import inject_steer
from omega_prime.agent.runtime import OmegaPrimeAgent
from omega_prime.tools.clarify import clarify as _clarify_tool
from omega_prime.tools.registry import ToolRegistry

from .errors import GATE_REFUSAL, HITL_EXPIRED, UPSTREAM_ERROR, RefusalError
from .service import TERMINAL

SEAT_PRINCIPAL = "claude-seat"


def compose_seat_message(seat: dict) -> str:
    """The seat's content is exactly §8.2's three parts, in order:
    (a) the dispatch's verbatim prompt, (b) the assembled logic
    verbatim, (c) the fixed protocol block. Nothing is added."""
    return (seat["prompt"] + "\n\n" + seat["assembled"]
            + "\n\n" + seat["protocol"])


class HitlExpiredError(Exception):
    """A HITL relay question expired unanswered (§5). Carries the
    contract's refusal code; the caller surfaces it, never an answer."""

    code = HITL_EXPIRED

    def __init__(self, hitl_id: str):
        super().__init__(f"{HITL_EXPIRED}: hitl question {hitl_id} "
                         "expired unanswered")
        self.hitl_id = hitl_id


class HitlClarifyInteraction:
    """The loop's clarify transport, bound to the §5 HITL relay.

    `ask` raises the question on the dispatch (the dispatch moves to
    WAITING_HITL), then polls the relay record until the operator's
    answer lands (the dispatch returns to RUNNING in `answer_hitl`)
    and returns that answer verbatim. Expiry is enforced by the
    service's own sweep: an expired question raises
    `HitlExpiredError`. There is no default answer and no timeout
    invented here — the expiry bound is the service's
    `hitl_expiry_s` (§10 manifest), not this class's.
    """

    def __init__(self, service, dispatch_id, *, seat_id,
                 poll_interval_s=0.5, sleeper=time.sleep):
        self.service = service
        self.dispatch_id = dispatch_id
        self.seat_id = seat_id
        self.poll_interval_s = poll_interval_s
        self.sleeper = sleeper
        # Set when a question expires unanswered. The repo's clarify
        # tool converts interaction failures into an error result for
        # the model (its own contract), so the runner also reads this
        # after the run: an expired question fails the dispatch with
        # HITL_EXPIRED even though the loop itself only saw the
        # tool's "undeliverable" error — never an invented answer.
        self.expired_hitl_id = None

    def ask(self, question: str) -> str:
        record = self.service.raise_hitl(
            SEAT_PRINCIPAL, self.dispatch_id, question, self.seat_id)
        hitl_id = record["hitl_id"]
        while True:
            self.service.sweep_hitl()
            current = self.service.ledger.get_hitl(hitl_id)
            if current is None:
                raise RefusalError(UPSTREAM_ERROR,
                                   f"hitl record {hitl_id} missing")
            if current["status"] == "answered":
                return current["answer"]
            if current["status"] == "expired":
                self.expired_hitl_id = hitl_id
                raise HitlExpiredError(hitl_id)
            self.sleeper(self.poll_interval_s)


def _surface_tools(service) -> list:
    """The tools the loop may call: exactly what capability discovery
    lists (§7.1). Raw discovery entries carry the served schemas; when
    only the roster index is available, names carry a generic object
    schema — the surface is the same either way."""
    if service.discovery is not None:
        return [{"name": t["name"],
                 "description": t.get("description") or "",
                 "inputSchema": t.get("inputSchema")} for t in service.discovery()]
    return [{"name": name, "description": "", "inputSchema": None}
            for name in service.roster()]


def _make_handler(service, dispatch_id, seat_id, name, interaction):
    def handler(**arguments):
        if name == "clarify":
            # §5 owns the clarify path: the HITL relay, not the §7
            # tool surface (whose gate classifies `clarify` as a
            # blocked write-class name — left exactly as ruled).
            return _clarify_tool(interaction, arguments.get("question"))
        if name == "skill_view":
            skill = arguments.get("name") or arguments.get("skill")
            if not isinstance(skill, str) or not skill:
                return {"error": "skill_view requires a skill name"}
            out = service.invoke_skill(SEAT_PRINCIPAL, dispatch_id, skill,
                                       via="loop")
            receipt = out["receipt"]
            if receipt["outcome"] != "ok":
                return {"error": receipt["detail"],
                        "error_code": receipt["error_code"]}
            return out["result"]
        out = service.invoke_tool(SEAT_PRINCIPAL, dispatch_id, name,
                                  arguments, seat_id=seat_id)
        receipt = out["receipt"]
        if receipt["outcome"] != "ok":
            return {"error": receipt["detail"],
                    "error_code": receipt["error_code"],
                    "outcome": receipt["outcome"]}
        return out["result"]

    return handler


def build_loop_registry(service, dispatch_id, *, seat_id, interaction=None):
    """A ToolRegistry whose every handler executes through the
    interface's invocation surface (see module docstring, step 3)."""
    registry = ToolRegistry()
    for entry in _surface_tools(service):
        name = entry["name"]
        registry.register(
            name,
            entry["description"] or
            f"Omega Prime tool {name}, executed through the interface "
            "invocation surface (contract §7)",
            entry["inputSchema"] or {"type": "object"},
            _make_handler(service, dispatch_id, seat_id, name, interaction))
    return registry


class _SteeringPull:
    """`before_model` hook: pull §6 steering into the session, in
    order, at turn boundaries. Returns None (never a stop decision)."""

    def __init__(self, service, dispatch_id):
        self.service = service
        self.dispatch_id = dispatch_id
        self.cursor = 0
        self.agent = None  # bound by LoopRunner before the run

    def __call__(self, messages, tools):
        for event in self.service.pull_steers(self.dispatch_id,
                                              since_seq=self.cursor):
            self.cursor = max(self.cursor, int(event["seq"]))
            text = event.get("text")
            if self.agent is not None and isinstance(text, str) and text.strip():
                inject_steer(self.agent, text)
        return None


class LoopRunner:
    """The interface service's production caller for the agent loop.

    One runner drives dispatches for one service instance. `seat_id`
    defaults to a per-dispatch id; a dispatch claimed by another seat
    is refused, never taken over.
    """

    def __init__(self, service, *, model_factory=None, session_model=None,
                 model_descriptor=None,
                 seat_id=None, poll_interval_s=0.5, sleeper=time.sleep,
                 max_iterations=None):
        self.service = service
        self.model_factory = model_factory
        self.session_model = session_model
        self.model_descriptor = model_descriptor
        self.seat_id = seat_id
        self.poll_interval_s = poll_interval_s
        self.sleeper = sleeper
        self.max_iterations = max_iterations

    # -- construction -------------------------------------------------
    def _build_agent(self, dispatch, seat, registry, steering):
        options = {"registry": registry,
                   "session_name": dispatch["session_id"] or dispatch["dispatch_id"],
                   "before_model": steering}
        if self.max_iterations is not None:
            options["max_iterations"] = self.max_iterations
        if self.model_factory is not None:
            model = self.model_factory(dispatch, seat)
            return OmegaPrimeAgent(model, **options)
        if self.session_model is not None:
            return OmegaPrimeAgent(self.session_model, **options)
        if self.model_descriptor is not None:
            return OmegaPrimeAgent.from_prime(self.model_descriptor, **options)
        raise RefusalError(
            UPSTREAM_ERROR,
            "no model provider configured for the interface loop caller; "
            "the dispatch stays QUEUED (the interface invents no provider)")

    # -- the production path -------------------------------------------
    def run_dispatch(self, dispatch_id):
        """Drive one dispatch to its terminal state through the loop.

        Returns the terminal dispatch record. A dispatch already
        terminal is returned as-is (exactly-once: it is not re-run).
        """
        service = self.service
        d = service.ledger.get_dispatch(dispatch_id)
        if d is None:
            raise RefusalError(UPSTREAM_ERROR, f"no such dispatch {dispatch_id}")
        if d["status"] in TERMINAL:
            return d
        if (self.model_factory is None and self.session_model is None
                and self.model_descriptor is None):
            # Fail closed BEFORE claiming (§1.3): with no provider
            # configured the dispatch stays QUEUED for a caller that
            # has one; it is never claimed into a run that cannot start.
            raise RefusalError(
                UPSTREAM_ERROR,
                "no model provider configured for the interface loop "
                "caller; the dispatch stays QUEUED (the interface "
                "invents no provider)")
        seat_id = self.seat_id or f"seat-loop-{dispatch_id}"
        if d["status"] == "QUEUED":
            d = service.claim(SEAT_PRINCIPAL, dispatch_id, seat_id)
        elif d.get("seat_id") != seat_id:
            raise RefusalError(
                GATE_REFUSAL,
                f"dispatch {dispatch_id} is {d['status']} under seat "
                f"{d.get('seat_id')!r}; the loop caller does not take over "
                "another seat's session")
        if d["status"] == "CLAIMED":
            d = service.start(SEAT_PRINCIPAL, dispatch_id, seat_id)
        elif d["status"] != "RUNNING" or d.get("seat_id") != seat_id:
            raise RefusalError(
                GATE_REFUSAL,
                f"dispatch {dispatch_id} is {d['status']}; only a CLAIMED "
                "or own RUNNING dispatch can be driven by this caller")

        seat = service.generate_seat(dispatch_id)
        interaction = HitlClarifyInteraction(
            service, dispatch_id, seat_id=seat_id,
            poll_interval_s=self.poll_interval_s, sleeper=self.sleeper)
        registry = build_loop_registry(service, dispatch_id,
                                       seat_id=seat_id,
                                       interaction=interaction)
        steering = _SteeringPull(service, dispatch_id)
        agent = self._build_agent(d, seat, registry, steering)
        steering.agent = agent
        try:
            result = agent.run(compose_seat_message(seat),
                               task_id=dispatch_id)
        except HitlExpiredError as exc:
            return service.fail(
                SEAT_PRINCIPAL, dispatch_id, seat_id,
                f"{HITL_EXPIRED}: hitl question {exc.hitl_id} expired "
                "unanswered; no answer was invented (§5)")
        except Exception as exc:  # a loop failure is a FAILED dispatch, not a crash
            return service.fail(
                SEAT_PRINCIPAL, dispatch_id, seat_id,
                f"loop error: {type(exc).__name__}: {exc}")
        if interaction.expired_hitl_id is not None:
            return service.fail(
                SEAT_PRINCIPAL, dispatch_id, seat_id,
                f"{HITL_EXPIRED}: hitl question {interaction.expired_hitl_id} "
                "expired unanswered; no answer was invented (§5)")
        final = result.get("final_response") if isinstance(result, dict) else None
        reason = result.get("turn_exit_reason") if isinstance(result, dict) else None
        completed = isinstance(result, dict) and (
            result.get("completed") is True
            or (reason == "omega_command" and isinstance(final, str) and bool(final)))
        if completed:
            return service.complete(SEAT_PRINCIPAL, dispatch_id, seat_id,
                                    final or "")
        return service.fail(
            SEAT_PRINCIPAL, dispatch_id, seat_id,
            f"loop ended without completion (turn_exit_reason={reason!r})")

    def run_next(self):
        """Claim the oldest QUEUED dispatch and drive it; None when
        the queue is empty. This is the drain entry a seat process
        loops over (subject to the service's own bounds/kill switch
        at acceptance and claim time)."""
        self.service.sweep_leases()
        for d in self.service.ledger.all_dispatches():
            if d["status"] == "QUEUED":
                return self.run_dispatch(d["dispatch_id"])
        return None
