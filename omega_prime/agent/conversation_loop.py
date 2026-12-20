"""One conversation turn: interrupt, budget, one model call, tool round or text, finalize.

Adapted from Hermes ``agent/conversation_loop.py`` (``run_conversation`` and the
iteration in ``_run_conversation_turn``) and ``agent/turn_iteration_prep.py``.
The system prompt is installed once, before the loop, and is not rebuilt after
a tool round. Messages already appended are not rewritten here; compression is
the only sanctioned rewrite, and this loop does not call it.
"""

from __future__ import annotations

import contextlib
import copy
import secrets
import time
import uuid
import weakref
from collections import deque
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Any

from omega_prime.agent.budget import IterationBudget
from omega_prime.agent.degraded import guarded_hook
from omega_prime.agent.harness import (
    account_output,
    apply_tool_marks,
    drain_steer,
    emit,
    prepare_speculative,
    restore_tools,
    run_before_model,
    take_leftover_steer,
    wrap_tools,
)
from omega_prime.agent.interrupt import InterruptFlag
from omega_prime.agent.magic_keywords import notices_for_turn
from omega_prime.agent.model import Model
from omega_prime.agent.modes import apply_plan_mode
from omega_prime.agent.prime_hooks import (
    accounting_usage,
    evaluate_autonomous,
    evaluate_goal,
    merge_usage,
    sum_usages,
)
from omega_prime.agent.prompt_builder import build_system_prompt, steer_user_row
from omega_prime.agent.session_lease import SessionLease
from omega_prime.agent.turn_final_response import (
    FinalResponseVerdict,
    finish_text_response,
)
from omega_prime.agent.turn_finalizer import finalize_turn
from omega_prime.agent.turn_tool_round import ToolRoundVerdict, run_tool_round


@dataclass
class Agent:
    """What the loop reads. Not ``AIAgent``: no credential, gateway, or callback parameters.

    ``tools`` is a name → callable map. ``interrupt`` is polled at the start of each
    iteration. ``pending_steer`` is delivered as its own user row after a tool result.
    ``lease`` is held for the turn. A budget the caller omits is per-turn and refilled
    from ``max_iterations``. A budget the caller passes is a session cap and is not reset.

    Omp harness options (all ``None`` by default, keeping the Hermes turn): ``before_model``
    may mutate the outgoing request or stop the turn before it is billed; ``pause_gate``
    parks the loop at both action boundaries; ``output_budget`` caps model-visible
    output chars; ``speculative_tools`` names discard-safe tools to pre-execute.

    Omp mode options: ``plan_mode`` refuses write tools without calling them;
    ``extensions`` is an :class:`ExtensionHooks` whose ``before_model`` hooks run
    before the legacy ``before_model`` hook each iteration.

    Durability options: ``journal`` is a :class:`TurnJournal` that persists
    every appended row; ``run_id`` names the run (a fresh hex id by default).

    Observability: ``tracer`` is a :class:`Tracer` recording one span per
    model call.

    Magic keywords: ``magic_keywords`` is a
    :class:`MagicKeywordSettings` (all on when omitted). A user turn
    containing ``ultrathink``, ``orchestrate``, or ``workflowz`` as
    standalone prose gains that word's notice rows for the turn.

    Substrate surface: ``substrate`` is a :class:`SubstrateSession` (or
    duck-typed equivalent). Each turn opens it once (brief cached after the
    first open), prepends its brief block to the system prompt, and emits
    the prompt plus a turn-end note. Tool calls are reported from the tool
    round. ``None`` keeps the turn fully local.

    Prime hooks: ``prime_hooks`` is a :class:`PrimeHooks` built from the
    registry's ``runtime_bindings`` (or ``None``). ``None`` keeps the exact
    pre-v10 turn: no implicit continuation, no usage accounting, no extra
    result keys.

    Engine: ``force_engine`` sends a scripted or fake model through the omp
    RPC driver when the binary and allowlist are ready. Auto mode otherwise
    leaves those models on the Python loop. ``engine_stage`` (``plan`` or
    ``execute``) picks that stage's model for engine turns; None defers to
    ``OMEGA_PRIME_ENGINE_STAGE``.
    """

    model: Model
    tools: dict[str, Any] | None = None
    max_iterations: int = 90
    budget: IterationBudget | None = None
    interrupt: InterruptFlag | None = None
    pending_steer: str | None = None
    lease: SessionLease | None = None
    before_model: Any | None = None
    pause_gate: Any | None = None
    output_budget: Any | None = None
    speculative_tools: Any | None = None
    plan_mode: bool = False
    extensions: Any | None = None
    journal: Any | None = None
    run_id: str | None = None
    tracer: Any | None = None
    magic_keywords: Any | None = None
    substrate: Any | None = None
    prime_hooks: Any | None = None
    force_engine: bool = False
    engine_stage: str | None = None
    delegate_depth: int = 0
    max_depth: int = 2
    max_children: int = 1
    child_model: Any | None = None
    child_tool_hook: Any | None = None
    _cached_system_prompt: str | None = None
    _turn_budget: IterationBudget | None = None

    def __post_init__(self) -> None:
        if self.tools is None:
            self.tools = {}
        # Only the budget this agent created is per-turn. A caller-supplied budget
        # stays a session cap so spending it still stops later turns.
        if self.budget is None:
            self.budget = IterationBudget(self.max_iterations)
            self._turn_budget = self.budget
        else:
            self._turn_budget = None
        if self.interrupt is None:
            self.interrupt = InterruptFlag()
        if self.lease is None:
            self.lease = SessionLease()


def run_conversation(
    agent: Agent,
    user_message: Any,
    system_message: str | None = None,
    conversation_history: list | None = None,
    task_id: str | None = None,
    *,
    wait: bool = False,
) -> dict:
    """Run one turn. Return ``final_response`` and ``messages``.

    The session lease is taken before the turn and released on the way out,
    including when the turn raises. ``wait`` forwards verbatim into
    ``lease.acquire``: the default fast-fails on a held lease exactly as
    before; heartbeat re-entry opts into atomic waiting.
    """
    lease = agent.lease
    if lease is None:
        lease = SessionLease()
        agent.lease = lease
    lease.acquire(wait=wait)
    try:
        from omega_prime.engine.attach import route_turn

        history = conversation_history if conversation_history is not None else None
        since = len(history) if history is not None else 0
        routed = None
        if not _engine_preempted(agent):
            routed = route_turn(
                agent,
                user_message,
                system_message=system_message,
                conversation_history=history,
                task_id=task_id,
                interrupt=agent.interrupt,
            )
        if routed is not None:
            return _seal_engine_turn(agent, routed, since)
        system_message = _open_substrate(agent, user_message, system_message)
        result = _run_conversation_turn(
            agent,
            user_message,
            system_message=system_message,
            conversation_history=conversation_history,
            task_id=task_id,
        )
        _close_substrate_turn(agent, result)
        return result
    finally:
        lease.release()


def _engine_preempted(agent: Agent) -> bool:
    """True when a shared stop already applies, so omp must not start."""
    interrupt = agent.interrupt
    if interrupt is not None and interrupt.is_set():
        return True
    budget = agent.budget
    if (
        budget is not None
        and budget is not agent._turn_budget
        and budget.remaining <= 0
    ):
        return True
    pause = agent.pause_gate
    return bool(pause is not None and not pause.wait_until_resumed(interrupt))


def _token_usage(raw: Any) -> dict[str, int] | None:
    """Map an omp usage object onto the loop's token counters."""
    if not isinstance(raw, dict):
        return None
    known = {}
    for key in ("total_tokens", "prompt_tokens", "completion_tokens"):
        value = raw.get(key)
        if isinstance(value, int) and not isinstance(value, bool) and value >= 0:
            known[key] = value
    if known:
        return known
    prompt = raw.get("input")
    if prompt is None:
        prompt = raw.get("input_tokens")
    completion = raw.get("output")
    if completion is None:
        completion = raw.get("output_tokens")
    mapped: dict[str, int] = {}
    if isinstance(prompt, int) and not isinstance(prompt, bool) and prompt >= 0:
        mapped["prompt_tokens"] = prompt
    if (
        isinstance(completion, int)
        and not isinstance(completion, bool)
        and completion >= 0
    ):
        mapped["completion_tokens"] = completion
    return mapped or None


def _seal_engine_turn(agent: Agent, routed: dict, since: int) -> dict:
    """Journal the engine turn and charge goal and autonomous accounting."""
    if routed.get("interrupted"):
        interrupt = agent.interrupt
        if interrupt is not None:
            routed["interrupt_message"] = getattr(interrupt, "message", None)
            interrupt.clear()
    messages = routed.get("messages")
    rows = messages if isinstance(messages, list) else []
    run_id = _begin_journal(agent)
    _journal_new_rows(agent, run_id, rows, since)
    hooks = getattr(agent, "prime_hooks", None)
    if getattr(hooks, "present", True) is False:
        hooks = None
    if hooks is not None:
        engine = routed.get("engine")
        raw = engine.get("usage") if isinstance(engine, dict) else None
        charged = accounting_usage([_token_usage(raw)])
        goal = evaluate_goal(hooks, agent, charged, turn_id=run_id)
        report = goal.get("report") if isinstance(goal, dict) else None
        if report is not None:
            routed["goal_completion"] = report
        auto = evaluate_autonomous(hooks, agent, routed, turn_id=run_id)
        verdict = auto.get("verdict") if isinstance(auto, dict) else None
        if isinstance(verdict, dict) and verdict.get("action") == "stop":
            routed["autonomous_stop"] = verdict
        if charged is not None:
            routed["usage"] = charged
    budget = agent.budget
    calls = routed.get("api_calls")
    engine = routed.get("engine")
    started = bool(engine.get("started")) if isinstance(engine, dict) else False
    if budget is not None and ((isinstance(calls, int) and calls > 0) or started):
        budget.consume()
    emit(agent, "turn_end", turn_exit_reason=routed.get("turn_exit_reason"))
    _finish_journal(agent, run_id, routed)
    return routed


def _run_conversation_turn(
    agent: Agent,
    user_message: Any,
    *,
    system_message: str | None,
    conversation_history: list | None,
    task_id: str | None,
) -> dict:
    messages: list = conversation_history if conversation_history is not None else []
    emit(agent, "turn_start")
    run_id = _begin_journal(agent)
    since = len(messages)
    _install_system_prompt(agent, messages, system_message)
    messages.append({"role": "user", "content": user_message})
    if isinstance(user_message, str):
        messages.extend(
            notices_for_turn(user_message, agent.tools, agent.magic_keywords)
        )
    _emit_new_rows(agent, messages, since)
    _journal_new_rows(agent, run_id, messages, since)

    api_call_count = 0
    final_response: str | None = None
    interrupted = False
    failed = False
    turn_exit_reason: str | None = None
    budget = agent.budget
    if budget is None:
        budget = IterationBudget(agent.max_iterations)
        agent.budget = budget
        agent._turn_budget = budget
    elif budget is getattr(agent, "_turn_budget", None):
        assert budget is not None
        budget.refill(agent.max_iterations)

    # Prime boundary state. ``None`` hooks keep the exact pre-v10 turn; the
    # block below only reads them. Usage from every successful model call is
    # captured here and charged exactly once per logical turn boundary,
    # separate from the permission to append a continuation. Accounting
    # always runs; continuation is granted only past every precedence stop.
    hooks = getattr(agent, "prime_hooks", None)
    if getattr(hooks, "present", True) is False:
        hooks = None
    pending_usages: list = []
    turn_usage: dict[str, int] | None = None
    goal_report: dict | None = None
    autonomous_stop: dict | None = None
    # Whether goal work was observed in this public run: a fresh read of an
    # active goal at turn start, an active boundary, or a successful
    # goal-lifecycle tool row. Distinguishes a real clear during ongoing
    # work (cancels the other family's continuation) from never-set absence
    # (no veto on independent autonomy). ``prime_status`` alone reports
    # "cleared" for both, so the turn-local observation is authoritative.
    # A startup read failure degrades loudly and vetoes implicit calls for
    # this public run, while later boundaries still accrue paid usage.
    goal_ever_active, goal_startup_degraded = _goal_startup_state(hooks, agent, run_id)
    # Start of this run's own rows in the shared transcript. Refusal and
    # lifecycle scans stay scoped here, never to prior turns' history.
    turn_begin = len(messages)

    original_tools = wrap_tools(agent)
    if agent.plan_mode:
        assert agent.tools is not None
        agent.tools = apply_plan_mode(agent.tools)
    try:
        while api_call_count < agent.max_iterations and budget.remaining > 0:
            if agent.pause_gate is not None and not agent.pause_gate.wait_until_resumed(
                agent.interrupt
            ):
                interrupted = True
                turn_exit_reason = "interrupted_by_user"
                break
            if agent.interrupt is not None and agent.interrupt.is_set():
                interrupted = True
                turn_exit_reason = "interrupted_by_user"
                break
            stop = _run_extension_hooks(agent, messages)
            if stop is None:
                stop = run_before_model(agent, messages, agent.tools)
            if stop is not None:
                turn_exit_reason = str(stop.get("reason", "stopped_before_model"))
                break
            if not budget.consume():
                turn_exit_reason = "budget_exhausted"
                break
            api_call_count += 1
            started = time.monotonic()
            assistant_message = agent.model.complete(messages, original_tools)
            _trace_model_call(agent, started)
            if hooks is not None:
                pending_usages.append(_capture_usage(agent))
            if not isinstance(assistant_message, dict):
                raise TypeError("model.complete must return an assistant message dict")
            if not account_output(agent, assistant_message.get("content")):
                turn_exit_reason = "output_budget_exceeded"
                break
            if _tool_calls(assistant_message):
                # A later tool round supersedes a previous continuation answer;
                # an unfinished tool tail must still receive its visible close.
                final_response = None
                _fold_queued_steer(agent)
                since = len(messages)
                if agent.speculative_tools and not agent.plan_mode:
                    prepare_speculative(
                        agent, original_tools, _tool_calls(assistant_message)
                    )
                verdict: ToolRoundVerdict | FinalResponseVerdict = run_tool_round(
                    agent,
                    assistant_message=assistant_message,
                    messages=messages,
                    task_id=task_id,
                )
                late_steer = drain_steer(agent)
                if late_steer:
                    messages.append(steer_user_row(late_steer))
                apply_tool_marks(agent, messages, since)
                _emit_new_rows(agent, messages, since)
                _journal_new_rows(agent, run_id, messages, since)
                if not account_output(
                    agent, *[_tool_content(row) for row in messages[since:]]
                ):
                    turn_exit_reason = "output_budget_exceeded"
                    break
                if verdict.action == "break":
                    final_response = verdict.final_response
                    turn_exit_reason = verdict.turn_exit_reason
                    break
                continue
            finish_reason = assistant_message.get("finish_reason") or "stop"
            since = len(messages)
            verdict = finish_text_response(
                agent,
                assistant_message=assistant_message,
                messages=messages,
                finish_reason=str(finish_reason),
            )
            _emit_new_rows(agent, messages, since)
            _journal_new_rows(agent, run_id, messages, since)
            if hooks is None:
                final_response = verdict.final_response
                turn_exit_reason = verdict.turn_exit_reason
                break
            # One logical-turn boundary: charge this boundary's usage once to
            # the real goal and driver, then yield to every precedence stop
            # before any continuation. Continuation appends user rows to the
            # same transcript and stays inside this lease, journal run, and
            # cumulative cap/budget. The final response is preserved even when
            # a stop wins; the stop itself is exposed in turn_exit_reason so
            # a limit, pause, clear, stale, or gate outcome can never read as
            # a completed text-response success.
            outcome = _prime_text_boundary(
                agent,
                hooks,
                verdict,
                finish_reason=str(finish_reason),
                interrupted=interrupted,
                failed=failed,
                pending_usages=pending_usages,
                run_id=run_id,
                api_call_count=api_call_count,
                max_iterations=agent.max_iterations,
                budget_remaining=budget.remaining,
                messages=messages,
                turn_begin=turn_begin,
                goal_ever_active=goal_ever_active,
                goal_startup_degraded=goal_startup_degraded,
            )
            turn_usage = merge_usage(turn_usage, outcome["aggregate"])
            pending_usages.clear()
            goal_ever_active = outcome["goal_ever_active"]
            if outcome["report"] is not None:
                goal_report = outcome["report"]
            if outcome["autonomous_stop"] is not None:
                autonomous_stop = outcome["autonomous_stop"]
            if outcome["rows"] is None:
                final_response = verdict.final_response
                turn_exit_reason = outcome["turn_exit_reason"]
                break
            # Keep the accepted answer if a later continuation is vetoed before
            # another answer arrives (interrupt, before-model, output budget).
            final_response = verdict.final_response
            since = len(messages)
            messages.extend(outcome["rows"])
            _emit_new_rows(agent, messages, since)
            _journal_new_rows(agent, run_id, messages, since)
            continue

        if turn_exit_reason is None:
            if api_call_count >= agent.max_iterations:
                turn_exit_reason = (
                    f"max_iterations_reached({api_call_count}/{agent.max_iterations})"
                )
            elif budget.remaining <= 0:
                turn_exit_reason = "budget_exhausted"
            else:
                turn_exit_reason = "stopped"

        _report_leftover_steer(agent)
        if hooks is not None and pending_usages:
            # A tail with no text boundary (tool-row budget/cap exit): charge
            # its successful calls once to the goal and the driver under
            # terminal semantics. The loop's own exit reason stands; no gate
            # runs and no continuation is requested for a turn that cannot
            # continue, but paid work is never left uncounted.
            tail = sum_usages(pending_usages)
            turn_usage = merge_usage(turn_usage, tail)
            charged = accounting_usage(pending_usages)
            pending_usages.clear()
            goal = evaluate_goal(hooks, agent, charged, turn_id=run_id)
            if goal["report"] is not None:
                goal_report = goal["report"]
            tail_stop = _terminal_driver_stop(
                hooks, agent, charged, turn_exit_reason, run_id
            )
            if tail_stop is not None:
                autonomous_stop = tail_stop
        since = len(messages)
        result = finalize_turn(
            agent,
            final_response=final_response,
            messages=messages,
            api_call_count=api_call_count,
            interrupted=interrupted,
            failed=failed,
            turn_exit_reason=turn_exit_reason,
            task_id=task_id,
        )
        if hooks is not None:
            # Unknown usage stays unknown (None), never fabricated.
            result["usage"] = turn_usage
            if goal_report is not None:
                result["goal_completion"] = goal_report
            if autonomous_stop is not None:
                result["autonomous_stop"] = autonomous_stop
        _emit_new_rows(agent, messages, since)
        _journal_new_rows(agent, run_id, messages, since)
        emit(agent, "turn_end", turn_exit_reason=result["turn_exit_reason"])
        _finish_journal(agent, run_id, result)
        return result
    except BaseException as exc:
        if hooks is not None and isinstance(exc, Exception) and pending_usages:
            # Successful calls preceding a later provider failure are accrued
            # to the goal and the driver while the original exception
            # propagates with its type intact. No gate runs for a failed turn;
            # the driver sees terminal semantics. Accounting failures degrade
            # loudly and never replace it.
            with contextlib.suppress(Exception):
                charged = accounting_usage(pending_usages)
                evaluate_goal(hooks, agent, charged, turn_id=run_id)
                _terminal_driver_stop(hooks, agent, charged, type(exc).__name__, run_id)
        raise
    finally:
        restore_tools(agent, original_tools)


def _capture_usage(agent: Agent) -> Any:
    """Snapshot the provider's latest-call usage. Real shapes are dict or None."""
    usage = getattr(agent.model, "last_usage", None)
    if isinstance(usage, dict):
        return dict(usage)
    return usage


def _goal_startup_state(
    hooks: Any, agent: Agent, run_id: str | None = None
) -> tuple[bool, bool]:
    """Fresh read of goal work plus startup-hook health as the run opens.

    Returns ``(active, startup_degraded)``. The read goes through the
    existing redacted guarded-hook mechanism, so a factory failure emits
    one ``prime_degraded`` event instead of vanishing silently; the veto
    is remembered by the caller for this public run. Read-only; never
    accrues. Later boundaries still charge paid usage when a fresh store
    is reachable again.
    """
    factory = getattr(hooks, "goal_factory", None) if hooks is not None else None
    if not callable(factory):
        return (False, False)
    status = guarded_hook(
        agent, "goals", lambda: factory().prime_status(), turn_id=run_id
    )
    if status is None:
        return (False, True)
    return (
        isinstance(status, dict) and status.get("prime_status") == "active",
        False,
    )


def _refusal_reason(messages: list, turn_begin: int) -> str | None:
    """Honest stop reason when the run's most recent tool round was refused.

    Only the tool rows after the last assistant row that carries tool calls
    inside ``messages[turn_begin:]`` are read, so a refusal the model recovered
    from in a later round is not terminal, while a refusal in the final round
    that precedes the final answer still is.
    """
    run = messages[turn_begin:]
    last_round = 0
    for index, row in enumerate(run):
        if (
            isinstance(row, dict)
            and row.get("role") == "assistant"
            and row.get("tool_calls")
        ):
            last_round = index + 1
    for row in run[last_round:]:
        if isinstance(row, dict) and row.get("role") == "tool":
            content = row.get("content")
            # Anchored to the failure wire: refusals arrive as failed rows
            # (``error: ...`` from the dispatcher-raised registry denial),
            # never as successful returned document data that merely mentions
            # the same words.
            if isinstance(content, str) and content.startswith("error:"):
                if "policy forbids" in content:
                    return "policy_refused"
                if "approval required" in content:
                    return "approval_refused"
    return None


def _cap_reason(
    api_call_count: int, max_iterations: int, budget_remaining: int
) -> str | None:
    """Honest stop reason when the run hit a bound, else ``None``.

    The outer iteration cap keeps its own actual reason; only a
    caller-supplied budget exhaustion reads as ``budget_exhausted``.
    Mirrors the loop's post-loop fallback strings exactly.
    """
    if api_call_count >= max_iterations:
        return f"max_iterations_reached({api_call_count}/{max_iterations})"
    if budget_remaining <= 0:
        return "budget_exhausted"
    return None


def _goal_lifecycle_seen(messages: list, turn_begin: int) -> bool:
    """Whether this run successfully executed a goal-lifecycle tool."""
    for row in messages[turn_begin:]:
        if (
            isinstance(row, dict)
            and row.get("role") == "tool"
            and row.get("name")
            in ("goal_set", "goal_pause", "goal_resume", "goal_clear")
        ):
            content = row.get("content")
            if isinstance(content, str) and not content.startswith("error:"):
                return True
    return False


def _goal_stop_reason(status: Any) -> str | None:
    """The honest exit reason for a goal state that vetoes continuation."""
    if not isinstance(status, dict):
        return None
    if status.get("prime_status") == "paused":
        return "goal_paused"
    if status.get("prime_status") == "completed":
        return "goal_completed"
    if status.get("budget_exhausted"):
        return "goal_budget_exhausted"
    if status.get("stale"):
        return "goal_stale"
    return None


def _terminal_driver_stop(
    hooks: Any,
    agent: Agent,
    usage: dict[str, int] | None,
    turn_exit_reason: str | None,
    run_id: str | None,
) -> dict | None:
    """Charge terminal usage to the driver without running its gate.

    The driver sees ``completed: False`` under its existing incomplete-result
    semantics: counters move for paid work, no completion gate runs, and no
    continuation is proposed. Returns the stop verdict to record, or ``None``
    when no run exists to stop. A stopped driver's counters never move; an
    explicit tool stop reports its stable marker.
    """
    auto = evaluate_autonomous(
        hooks,
        agent,
        {"completed": False, "turn_exit_reason": turn_exit_reason, "usage": usage},
        turn_id=run_id,
    )
    auto_verdict = auto["verdict"] if isinstance(auto["verdict"], dict) else None
    if auto["explicit_stop"]:
        return {"action": "stop", "reason": "autonomous_stop"}
    if auto_verdict is not None and auto_verdict.get("action") == "stop":
        return auto_verdict
    return None


def _prime_text_boundary(
    agent: Agent,
    hooks: Any,
    verdict: FinalResponseVerdict,
    *,
    finish_reason: str,
    interrupted: bool,
    failed: bool,
    pending_usages: list,
    run_id: str | None,
    api_call_count: int,
    max_iterations: int,
    budget_remaining: int,
    messages: list,
    turn_begin: int,
    goal_ever_active: bool,
    goal_startup_degraded: bool = False,
) -> dict:
    """Evaluate one logical-turn boundary for goal/autonomous continuation.

    Accounting and continuation permission are separate. Every successful
    model call's usage is charged exactly once to the real goal and driver
    first, including terminal boundaries; only then is continuation
    considered. Returns ``{"aggregate", "report", "autonomous_stop", "rows",
    "turn_exit_reason", "goal_ever_active"}``. ``rows`` is ``None`` when the
    turn ends (yielding to a precedence stop) and a list of user-role
    continuation rows when the same turn continues. Either applicable stop
    wins over any other family's continuation request; any degraded control
    hook (including a failed startup read) stops implicit calls for this
    public run while the normal response stays available. A goal/driver
    limit, pause, clear, stale, gate, refusal, or unfinished finish keeps
    the final response but carries the real stop in turn_exit_reason, so it
    can never read as a completed text-response success. No bound is
    refilled here; the caller stays inside the existing cumulative cap and
    caller budget.
    """
    aggregate = sum_usages(pending_usages)
    charged = accounting_usage(pending_usages)
    goal = evaluate_goal(hooks, agent, charged, turn_id=run_id)
    report = goal["report"]
    if (
        not goal.get("degraded")
        and isinstance(goal.get("status"), dict)
        and goal["status"].get("prime_status") == "active"
    ):
        goal_ever_active = True
    if not goal_ever_active and _goal_lifecycle_seen(messages, turn_begin):
        goal_ever_active = True
    autonomous_stop: dict | None = None
    breakdown = {
        "aggregate": aggregate,
        "report": report,
        "autonomous_stop": None,
        "rows": None,
        "turn_exit_reason": verdict.turn_exit_reason,
        "goal_ever_active": goal_ever_active,
    }
    # Authoritative goal stops are read before the driver is consulted, so a
    # paused/completed/exhausted/stale/cleared ongoing goal never lets a
    # completion gate run. The driver is still charged under its existing
    # incomplete-result semantics (counters move, no gate runs).
    goal_reason = _goal_stop_reason(goal["status"])
    if goal_reason is None and (
        isinstance(goal.get("status"), dict)
        and goal["status"].get("prime_status") == "cleared"
        and goal_ever_active
    ):
        # A real clear during ongoing goal work cancels the other family's
        # continuation for this run. Never-set absence (no work observed)
        # applies no such veto, so independent autonomy still runs.
        goal_reason = "goal_cleared"
    # Terminal accounting: the outer cap, caller budget, interrupt, failure,
    # unfinished finish, or an approval/policy refusal in this run's own
    # failed tool rows. The final response is preserved, but the exit reason
    # names the real stop so genuinely unfinished or refused controlled work
    # never reads as a completed text-response success.
    holder = hooks.autonomous_holder
    controlled = (
        goal_ever_active
        or goal_reason is not None
        or bool(goal["prompt"])
        or (
            holder is not None
            and (holder.get("driver") is not None or holder.get("stop_requested"))
        )
    )
    # Registered-but-idle families do not relabel an ordinary completed answer
    # merely because it consumed the caller's final allowed model call.
    cap_reason = (
        _cap_reason(api_call_count, max_iterations, budget_remaining)
        if controlled
        else None
    )
    finished_text = finish_reason in ("stop", "end_turn", "stop_sequence")
    refusal_reason = _refusal_reason(messages, turn_begin)
    terminal = (
        cap_reason is not None
        or interrupted
        or failed
        or not finished_text
        or refusal_reason is not None
    )
    boundary_reason: str | None
    if cap_reason is not None:
        boundary_reason = cap_reason
    elif goal_reason is not None:
        boundary_reason = goal_reason
    elif refusal_reason is not None:
        boundary_reason = refusal_reason
    elif not finished_text:
        boundary_reason = f"incomplete_response(finish_reason={finish_reason})"
    else:
        boundary_reason = verdict.turn_exit_reason
    turn_result = {
        "completed": not terminal and goal_reason is None,
        "turn_exit_reason": boundary_reason,
        "usage": charged,
    }
    auto = evaluate_autonomous(hooks, agent, turn_result, turn_id=run_id)
    auto_verdict = auto["verdict"] if isinstance(auto["verdict"], dict) else None
    if auto["explicit_stop"] or (
        auto_verdict is not None and auto_verdict.get("action") == "stop"
    ):
        if auto_verdict is not None:
            autonomous_stop = auto_verdict
        else:
            autonomous_stop = {"action": "stop", "reason": "autonomous_stop"}
        breakdown["autonomous_stop"] = autonomous_stop
    if cap_reason is not None:
        # The loop's own bound stands; the driver's terminal stop above is
        # still recorded honestly on the result.
        breakdown["turn_exit_reason"] = cap_reason
        return breakdown
    if goal_reason is not None:
        # An authoritative goal stop wins over any driver continuation or
        # stop; the driver's terminal accounting above is still recorded.
        breakdown["turn_exit_reason"] = goal_reason
        return breakdown
    if terminal:
        # Refusal, unfinished finish, interrupt, or failure: the honest
        # boundary reason stands; the driver's terminal stop above is still
        # recorded honestly on the result.
        breakdown["turn_exit_reason"] = boundary_reason
        return breakdown
    if autonomous_stop is not None:
        # An explicit tool stop or a driver limit/gate stop wins even with an
        # active goal. Stopped outcomes stay sticky and honest on the result:
        # the final response is preserved but the exit reason names the stop.
        breakdown["turn_exit_reason"] = (
            f"autonomous_stop({autonomous_stop.get('reason')})"
        )
        return breakdown
    # A degraded control hook stops implicit calls for this public run. The
    # normal response stays available and the redacted degradation was
    # already emitted; neither family's continuation may spend past an
    # unreadable budget on this run.
    if goal.get("degraded") or auto.get("degraded") or goal_startup_degraded:
        return breakdown
    rows: list = []
    if goal["prompt"]:
        rows.append({"role": "user", "content": goal["prompt"]})
    if (
        auto["present"]
        and not auto["degraded"]
        and auto_verdict is not None
        and auto_verdict.get("action") == "continue"
        and auto_verdict.get("prompt")
    ):
        rows.append({"role": "user", "content": auto_verdict["prompt"]})
    if not rows:
        return breakdown
    breakdown["rows"] = rows
    return breakdown


def _open_substrate(
    agent: Agent, user_message: Any, system_message: str | None
) -> str | None:
    """Open the substrate session; prepend its brief block. Never raises."""
    substrate = getattr(agent, "substrate", None)
    if substrate is None:
        return system_message
    try:
        substrate.open()
        block = substrate.brief_block()
    except Exception:
        return system_message
    if block:
        system_message = f"{block}\n\n{system_message}" if system_message else block
    with contextlib.suppress(Exception):
        substrate.on_prompt(user_message)
    return system_message


def _close_substrate_turn(agent: Agent, result: dict) -> None:
    """Report the turn-end note. Never raises."""
    substrate = getattr(agent, "substrate", None)
    if substrate is None:
        return
    try:
        reason = result.get("turn_exit_reason") if isinstance(result, dict) else None
        substrate.on_turn_end(reason)
    except Exception:
        pass


def _install_system_prompt(
    agent: Agent, messages: list, system_message: str | None
) -> None:
    """Build the system prompt once. A history that already starts with one is reused."""
    if (
        messages
        and isinstance(messages[0], dict)
        and messages[0].get("role") == "system"
    ):
        content = messages[0].get("content")
        if isinstance(content, str) and content:
            agent._cached_system_prompt = content
            return
    prompt = build_system_prompt(agent, system_message)
    row = {"role": "system", "content": prompt}
    if not messages:
        messages.append(row)
    else:
        messages.insert(0, row)


def _trace_model_call(agent: Agent, started: float) -> None:
    """Record one model span. No tracer, no-op."""
    tracer = getattr(agent, "tracer", None)
    if tracer is None:
        return
    elapsed_ms = round((time.monotonic() - started) * 1000.0, 3)
    fields: dict[str, Any] = {"model": type(agent.model).__name__}
    usage = getattr(agent.model, "last_usage", None)
    if isinstance(usage, dict) and usage:
        counters = {
            key: value
            for key, value in usage.items()
            if isinstance(value, int) and not isinstance(value, bool)
        }
        if counters:
            fields["usage"] = counters
    tracer.span(
        "model",
        type(agent.model).__name__,
        fields,
        duration_ms=max(0.0, elapsed_ms),
    )


def _begin_journal(agent: Agent) -> str | None:
    """Open the journal run. None when the agent journals nothing."""
    journal = getattr(agent, "journal", None)
    if journal is None:
        return None
    run_id = getattr(agent, "run_id", None)
    if not run_id:
        run_id = uuid.uuid4().hex
        agent.run_id = run_id
    journal.begin_run(run_id)
    return run_id


def _journal_new_rows(
    agent: Agent, run_id: str | None, messages: list, since: int
) -> None:
    """Persist rows appended at ``messages[since:]``. No journal, no-op."""
    journal = getattr(agent, "journal", None)
    if journal is None or run_id is None:
        return
    for row in messages[since:]:
        journal.append(run_id, dict(row) if isinstance(row, dict) else {"row": row})


def _finish_journal(agent: Agent, run_id: str | None, result: dict) -> None:
    """Close the journal run with the result's reason and response."""
    journal = getattr(agent, "journal", None)
    if journal is None or run_id is None:
        return
    response = result.get("final_response", "")
    journal.finish_run(
        run_id, str(result.get("turn_exit_reason", "stopped")), str(response)
    )


def _run_extension_hooks(agent: Agent, messages: list) -> dict | None:
    """Run registered extension hooks; None when none stop the turn."""
    extensions = getattr(agent, "extensions", None)
    if extensions is None:
        return None
    return extensions.run_before_model(messages, agent.tools)


def _tool_calls(message: dict) -> list:
    calls = message.get("tool_calls")
    return calls if isinstance(calls, list) and calls else []


def _emit_new_rows(agent: Agent, messages: list, since: int) -> None:
    """Emit one ``message`` event per row appended at ``messages[since:]``."""
    for row in messages[since:]:
        role = row.get("role") if isinstance(row, dict) else None
        emit(agent, "message", role=role)


def _tool_content(row: Any) -> str:
    if isinstance(row, dict) and row.get("role") == "tool":
        content = row.get("content", "")
        return content if isinstance(content, str) else str(content)
    return ""


def _fold_queued_steer(agent: Agent) -> None:
    """Fold harness-queued steer into the legacy slot for the tool round."""
    if getattr(agent, "_steer_queue", None):
        agent.pending_steer = drain_steer(agent)


def _report_leftover_steer(agent: Agent) -> None:
    """Move undelivered queued steer onto the legacy slot for the finalizer."""
    leftover = take_leftover_steer(agent)
    if leftover:
        queued = "\n".join(part for part in leftover if part.strip())
        legacy = agent.pending_steer
        if legacy:
            queued = f"{queued}\n{legacy}" if queued else str(legacy)
        agent.pending_steer = queued or None


# ---------------------------------------------------------------------------
# Clean-room agent-core contract (three-agent port, Wave 5, matrix A1/D1/D3).
#
# Original code written for Omega Prime from the *pattern* of a handle-driven
# agent core: callers submit prompts to a queue, steer a live run, pause and
# resume it, and finish it explicitly, while an event stream reports what the
# run did. No third-party source code was copied or adapted line-by-line.
# The Hermes-derived turn loop above remains the execution engine; a
# ``RunHandle`` drives any prompt-runner callable (including one wrapping
# ``run_conversation``) through this contract. Swapping the loop's internals
# onto the handle is deliberately *not* claimed here: the contract, its
# semantics and its tests are what this wave lands.
# ---------------------------------------------------------------------------


class RunState(StrEnum):
    """Lifecycle of one run. ``FINISHED`` and ``FAILED`` are terminal."""

    IDLE = "idle"
    RUNNING = "running"
    PAUSED = "paused"
    FINISHED = "finished"
    FAILED = "failed"


class PromptStatus(StrEnum):
    QUEUED = "queued"
    ACTIVE = "active"
    DONE = "done"
    CANCELLED = "cancelled"
    FAILED = "failed"


@dataclass
class PromptItem:
    """One unit of work in a :class:`PromptQueue`.

    ``kind`` is ``"prompt"`` for a new turn of work or ``"steer"`` for a
    mid-run correction. Steer items are delivered ahead of queued prompts.
    """

    text: str
    kind: str = "prompt"
    item_id: str = field(default_factory=lambda: uuid.uuid4().hex[:12])
    status: PromptStatus = PromptStatus.QUEUED
    result: Any = None
    error: str | None = None
    submitted_at: float = field(default_factory=time.time)
    # Unprivileged by default: a bare PromptItem carries no authenticated
    # channel identity, so it must never silently claim operator origin.
    origin: str = "untrusted"


class PromptQueue:
    """FIFO prompt queue with steer priority.

    Semantics: prompts are delivered in submission order; a steer item is
    delivered next, ahead of every still-queued prompt, because a correction
    is worthless after the work it corrects. Cancelling is total: every
    queued item is marked cancelled, active items are untouched.
    """

    def __init__(
        self,
        *,
        max_consecutive_steers: int = 3,
        allowed_steer_origins: Any = ("operator", "host"),
        steer_token: str | None = None,
    ) -> None:
        if (
            isinstance(max_consecutive_steers, bool)
            or not isinstance(max_consecutive_steers, int)
            or max_consecutive_steers < 1
        ):
            raise ValueError("max_consecutive_steers must be a positive int")
        if isinstance(allowed_steer_origins, (str, bytes)):
            raise ValueError("allowed_steer_origins must be an iterable, not a string")
        try:
            _steer_origins = list(allowed_steer_origins)
        except TypeError:
            raise ValueError("allowed_steer_origins must be an iterable") from None
        if any(not isinstance(o, str) or not o for o in _steer_origins):
            raise ValueError("allowed_steer_origins entries must be non-empty strings")
        self.allowed_steer_origins = frozenset(_steer_origins)
        # Steer priority is credential-bound, not origin-string-bound: a
        # caller-supplied origin label alone never suffices. The host
        # configures (or adopts the generated) token for its trusted
        # steer channel; submitters must present it. Auto-generated when
        # omitted so protection is never silently off.
        if steer_token is None:
            steer_token = secrets.token_hex(24)
        if not isinstance(steer_token, str) or len(steer_token) < 16:
            raise ValueError("steer_token must be a string of at least 16 characters")
        self._steer_token = steer_token
        # Entries snapshot every field at enqueue (kind/text/item_id/status/
        # result/error/submitted_at/origin); the wrapper avoids keying by
        # id(item)/item_id, which can be reused or mutated, and snapshots
        # stop a holder rewriting the queued payload or status. Queue
        # decisions (pop/cancel/pending) read the snapshot, never the live
        # item a caller may have mutated after submission.
        self._items: deque[
            tuple[PromptItem, str, str, str, PromptStatus, Any, Any, float, str]
        ] = deque()
        self.max_consecutive_steers = max_consecutive_steers
        self._consecutive_steers = 0
        # item_ids popped (active) but not yet terminal/requeued: a second
        # submission with the same id would be indistinguishable by event.
        self._active_ids: dict[str, PromptItem] = {}
        # Weak refs to every object ever enqueued: resubmitting the
        # same object after pop/cancel (with status/item_id reset by
        # the caller) is refused instead of silently re-entering.
        self._submitted_refs: list[weakref.ReferenceType] = []

    # The steer credential is deliberately not exposed through a public
    # property: anyone holding the queue/handle (runner, subscribers,
    # agent code) could otherwise read it and launder itself as the
    # trusted operator channel. The host provisions it out of band via
    # the constructor argument and hands it only to trusted submitters.

    def _steer_authorized(self, origin: Any, token: Any) -> bool:
        return (
            isinstance(origin, str)
            and origin in self.allowed_steer_origins
            and isinstance(token, str)
            and secrets.compare_digest(
                token.encode("utf-8", "surrogatepass"),
                self._steer_token.encode("utf-8", "surrogatepass"),
            )
        )

    def submit(
        self,
        text: str,
        *,
        kind: str = "prompt",
        origin: str | None = None,
        steer_token: str | None = None,
    ) -> PromptItem:
        if not isinstance(text, str) or not text.strip():
            raise ValueError("prompt text must be a non-empty string")
        if kind not in ("prompt", "steer"):
            raise ValueError(f"unknown prompt kind: {kind!r}")
        if origin is None:
            # Mirror RunHandle.submit_steer: an omitted label on a
            # steer submission means the credential-bound channel
            # label; the token remains the authorization, never the
            # label. Prompts default to "untrusted".
            if kind == "steer" and "operator" in self.allowed_steer_origins:
                origin = "operator"
            elif kind == "steer" and self.allowed_steer_origins:
                origin = sorted(self.allowed_steer_origins)[0]
            else:
                origin = "untrusted"
        if not isinstance(origin, str) or not origin:
            raise ValueError("origin must be a non-empty string")
        return self.submit_item(
            PromptItem(text=text, kind=kind, origin=origin), steer_token=steer_token
        )

    def submit_item(
        self,
        item: PromptItem,
        *,
        kind: str | None = None,
        origin: str | None = None,
        steer_token: str | None = None,
    ) -> PromptItem:
        """Validate and enqueue an existing item; steer priority applies."""
        if not isinstance(item, PromptItem):
            raise ValueError("item must be a PromptItem")
        effective_kind = item.kind if kind is None else kind
        if effective_kind not in ("prompt", "steer"):
            raise ValueError(f"unknown prompt kind: {effective_kind!r}")
        if not isinstance(item.text, str) or not item.text.strip():
            raise ValueError("prompt text must be a non-empty string")
        if item.status is not PromptStatus.QUEUED:
            raise ValueError(f"cannot queue item with status {item.status!r}")
        if any(existing is item for existing, *_snap in self._items):
            raise ValueError("item is already queued")
        self._submitted_refs = [r for r in self._submitted_refs if r() is not None]
        if any(r() is item for r in self._submitted_refs):
            raise ValueError("item was already submitted")
        if not isinstance(item.item_id, str) or not item.item_id:
            raise ValueError("item_id must be a non-empty string")
        if any(snap_id == item.item_id for _e, _k, _t, snap_id, *_rest in self._items):
            raise ValueError(f"duplicate item_id: {item.item_id!r}")
        active_existing = self._active_ids.get(item.item_id)
        if active_existing is not None and active_existing.status not in (
            PromptStatus.DONE,
            PromptStatus.FAILED,
            PromptStatus.CANCELLED,
        ):
            raise ValueError(f"duplicate item_id: {item.item_id!r}")
        effective_origin = item.origin if origin is None else origin
        if not isinstance(effective_origin, str) or not effective_origin:
            raise ValueError("origin must be a non-empty string")
        if effective_kind == "steer" and not self._steer_authorized(
            effective_origin, steer_token
        ):
            raise PermissionError(
                f"steer origin {effective_origin!r} may not steer this run"
            )
        # Never mutate the caller's item: effective kind/origin live
        # only in the queue snapshot until pop restores them.
        self._submitted_refs.append(weakref.ref(item))
        self._enqueue(item, effective_kind, effective_origin)
        return item

    def _insert_after_steer_prefix(self, entry: Any) -> None:
        pos = 0
        for _existing, existing_kind, *_snap in self._items:
            if existing_kind == "steer":
                pos += 1
            else:
                break
        if pos == 0:
            self._items.appendleft(entry)
        elif pos >= len(self._items):
            self._items.append(entry)
        else:
            self._items.rotate(-pos)
            self._items.appendleft(entry)
            self._items.rotate(pos)

    def _pop_at(self, index: int) -> Any:
        if index == 0:
            return self._items.popleft()
        self._items.rotate(-index)
        entry = self._items.popleft()
        self._items.rotate(index)
        return entry

    def _enqueue(
        self, item: PromptItem, kind: str | None = None, origin: str | None = None
    ) -> None:
        # Snapshot every field on the wrapper: callers can mutate the live
        # item (including nested result objects) after submitting;
        # ordering, execution and cancellation keep the queued values.
        effective_kind = item.kind if kind is None else kind
        effective_origin = item.origin if origin is None else origin
        entry = (
            item,
            effective_kind,
            item.text,
            item.item_id,
            item.status,
            copy.deepcopy(item.result),
            copy.deepcopy(item.error),
            item.submitted_at,
            effective_origin,
        )
        if effective_kind == "steer":
            # Steer jumps the queue but stays behind earlier steer items.
            self._insert_after_steer_prefix(entry)
        else:
            self._items.append(entry)

    def _requeue(
        self,
        item: PromptItem,
        kind: str,
        text: str,
        item_id: str,
        *,
        status: PromptStatus,
        result: Any,
        error: str | None,
        submitted_at: float,
        origin: str,
    ) -> None:
        """Put a popped item back, honouring steer priority for new steers.

        A requeued prompt goes behind any steer items queued while it was
        out (e.g. submitted during its ``prompt_started`` emit) but ahead
        of queued prompts; a requeued steer returns to the front, ahead of
        later-submitted steers.

        The entry is built only from the explicit snapshot fields passed
        by the caller (the values _pop_next restored), never from the
        live item, which a ``prompt_started`` subscriber may have mutated
        after the pop; the live item is restored from the same fields so
        the two cannot diverge.
        """
        item.kind = kind
        item.text = text
        item.item_id = item_id
        item.status = status
        item.result = copy.deepcopy(result)
        item.error = copy.deepcopy(error)
        item.submitted_at = submitted_at
        item.origin = origin
        # Undo the pop's consecutive-steer count: a re-pop after a
        # pause-during-prompt_started requeue is the same delivery.
        if kind == "steer":
            self._consecutive_steers = max(0, self._consecutive_steers - 1)
        self._active_ids.pop(item_id, None)
        entry = (
            item,
            kind,
            text,
            item_id,
            status,
            copy.deepcopy(result),
            copy.deepcopy(error),
            submitted_at,
            origin,
        )
        if kind == "steer":
            self._items.appendleft(entry)
            return
        self._insert_after_steer_prefix(entry)

    def _pop_next(self) -> tuple[PromptItem, str, str, str] | None:
        """Pop the next item, restoring its full queued snapshot.

        Decisions read the snapshot, never the live item: a caller who
        mutated status/result/error/submitted_at after submission cannot
        make the queue silently discard the item. Steer priority is
        bounded: after ``max_consecutive_steers`` steers in a row a queued
        prompt is delivered next, so a steer loop cannot starve prompts.
        """
        if not self._items:
            return None
        entry = self._items[0]
        if (
            entry[1] == "steer"
            and self._consecutive_steers >= self.max_consecutive_steers
        ):
            prompt_idx = next(
                (i for i, e in enumerate(self._items) if e[1] != "steer"), None
            )
            if prompt_idx is not None:
                entry = self._pop_at(prompt_idx)
            else:
                entry = self._items.popleft()
        else:
            entry = self._items.popleft()
        item, kind, text, item_id, _status, result, error, submitted_at, origin = entry
        item.kind = kind
        item.text = text
        item.item_id = item_id
        item.result = copy.deepcopy(result)
        item.error = copy.deepcopy(error)
        item.submitted_at = submitted_at
        item.origin = origin
        item.status = PromptStatus.ACTIVE
        self._active_ids[item_id] = item
        if kind == "steer":
            self._consecutive_steers += 1
        else:
            self._consecutive_steers = 0
        return item, kind, text, item_id

    def next(self) -> PromptItem | None:
        """Pop the next queued item and mark it active, or return None."""
        popped = self._pop_next()
        return popped[0] if popped is not None else None

    def cancel_all(self, reason: str = "cancelled") -> int:
        # Every entry still in the deque was queued (snapshot status);
        # count/mark each regardless of live mutations by holders.
        count = 0
        for (
            item,
            kind,
            text,
            item_id,
            snap_status,
            snap_result,
            _err,
            submitted_at,
            origin,
        ) in list(self._items):
            if snap_status is PromptStatus.QUEUED:
                item.kind = kind
                item.text = text
                item.item_id = item_id
                item.result = copy.deepcopy(snap_result)
                item.submitted_at = submitted_at
                item.origin = origin
                item.status = PromptStatus.CANCELLED
                item.error = reason
                count += 1
        self._items.clear()
        self._consecutive_steers = 0
        return count

    @property
    def pending(self) -> list[PromptItem]:
        return [
            i
            for i, _k, _t, _id, snap_status, *_rest in self._items
            if snap_status is PromptStatus.QUEUED
        ]

    def __len__(self) -> int:
        return len(self.pending)


@dataclass
class AgentEvent:
    """One entry on a run's event stream (matrix D3 pattern, clean-room)."""

    kind: str
    run_id: str
    detail: dict[str, Any] = field(default_factory=dict)
    at: float = field(default_factory=time.time)


@dataclass
class StreamDelta:
    """An incremental piece of streamed model output."""

    text: str
    index: int = 0
    final: bool = False


class RunHandle:
    """The handle a host holds to drive one agent run.

    ``runner`` is the execution callable ``runner(item) -> result``; when it
    is omitted the handle is a pure contract object (queue + lifecycle +
    events) and :meth:`run_next` raises until a runner is attached. This is
    the seam the existing conversation loop, or any other engine, plugs into.

    Lifecycle: ``submit``/``submit_text`` queue work from any state except a
    terminal one; ``pause`` parks delivery; ``resume`` un-parks and, when a
    runner is attached, drains the queue; ``finish`` is terminal and
    idempotent — queued work is cancelled, never silently dropped.
    """

    def __init__(
        self,
        runner: Any = None,
        *,
        run_id: str | None = None,
        allowed_steer_origins: Any = ("operator", "host"),
        max_consecutive_steers: int = 3,
        steer_token: str | None = None,
    ) -> None:
        if isinstance(allowed_steer_origins, (str, bytes)):
            raise ValueError("allowed_steer_origins must be an iterable, not a string")
        try:
            origins = list(allowed_steer_origins)
        except TypeError:
            raise ValueError("allowed_steer_origins must be an iterable") from None
        if any(not isinstance(o, str) or not o for o in origins):
            raise ValueError("allowed_steer_origins entries must be non-empty strings")
        self.allowed_steer_origins = frozenset(origins)
        self.run_id = run_id or uuid.uuid4().hex[:12]
        self.runner = runner
        self.queue = PromptQueue(
            max_consecutive_steers=max_consecutive_steers,
            allowed_steer_origins=self.allowed_steer_origins,
            steer_token=steer_token,
        )
        self.state = RunState.IDLE
        self.events: list[AgentEvent] = []
        self.finish_reason: str | None = None
        self._listeners: list[Any] = []
        # Items whose prompt_started was emitted but which have not yet
        # reached a terminal event (e.g. paused during the emit and
        # requeued); such an item must not emit prompt_started again.
        # Keyed by id(item) -> weakref: identity is verified through the
        # ref, and the entry vanishes when the item dies, so a reused
        # CPython address can never suppress a new item's start event
        # (the PromptQueue snapshot design avoids bare id() keys too).
        self._started_ids: set[int] = set()
        self._started_refs: dict[int, Any] = {}
        # Popped item whose prompt_started emit is in flight (not yet handed
        # to the runner); finish() during that emit must cancel/count it.
        self._started_item: PromptItem | None = None
        self._started_item_id: str = ""
        # Item currently inside the runner (finish() during the runner
        # must cancel it and emit prompt_cancelled before run_finished).
        self._active_item: PromptItem | None = None
        self._active_item_id: str = ""

    def _was_started(self, item: PromptItem) -> bool:
        ref = self._started_refs.get(id(item))
        if ref is None:
            return False
        if ref() is item:
            return True
        # Dead ref or a different (new) object at a reused address.
        if ref() is None:
            self._started_refs.pop(id(item), None)
            self._started_ids.discard(id(item))
        return False

    def _mark_started(self, item: PromptItem) -> None:
        key = id(item)

        def _cleanup(_ref: Any, _key: int = key) -> None:
            self._started_refs.pop(_key, None)
            self._started_ids.discard(_key)

        self._started_refs[key] = weakref.ref(item, _cleanup)
        self._started_ids.add(key)

    # -- events ---------------------------------------------------------
    def _emit(self, kind: str, **detail: Any) -> AgentEvent:
        event = AgentEvent(kind=kind, run_id=self.run_id, detail=detail)
        self.events.append(event)
        for listener in list(self._listeners):
            with contextlib.suppress(Exception):
                listener(event)
        return event

    def subscribe(self, listener: Any) -> None:
        self._listeners.append(listener)

    # -- submission -----------------------------------------------------
    def _check_open(self) -> None:
        if self.state in (RunState.FINISHED, RunState.FAILED):
            raise RuntimeError(
                f"run {self.run_id} is {self.state.value}; cannot submit"
            )

    def submit(
        self,
        item: PromptItem | str,
        *,
        kind: str | None = None,
        origin: str | None = None,
        steer_token: str | None = None,
    ) -> PromptItem:
        self._check_open()
        # Validation-before-authorization ordering lives in the queue
        # (text/kind/origin errors raise ValueError before any steer
        # credential check); do not re-check authorization here first,
        # or a bad token becomes an oracle distinguishing invalid
        # input from merely unauthorized input.
        _effective_kind = (
            (item.kind if kind is None else kind)
            if isinstance(item, PromptItem)
            else ("prompt" if kind is None else kind)
        )
        if isinstance(item, PromptItem):
            prompt = self.queue.submit_item(
                item, kind=kind, origin=origin, steer_token=steer_token
            )
        else:
            prompt = self.queue.submit(
                item,
                kind="prompt" if kind is None else kind,
                origin="untrusted" if origin is None else origin,
                steer_token=steer_token,
            )
        self._emit("prompt_queued", item_id=prompt.item_id, prompt_kind=_effective_kind)
        return prompt

    def submit_text(self, text: str) -> PromptItem:
        return self.submit(text, kind="prompt")

    def submit_steer(
        self,
        text: str,
        *,
        origin: str | None = None,
        source: str | None = None,
        steer_token: str | None = None,
    ) -> PromptItem:
        # The origin/source label alone never authorizes steer: a valid
        # credential for this run's steer channel is always required.
        # With no label supplied, the credential-bound channel label is
        # used; claiming "operator" without the token is refused.
        effective = source if source is not None else origin
        if effective is None:
            if "operator" in self.allowed_steer_origins:
                effective = "operator"
            elif self.allowed_steer_origins:
                effective = sorted(self.allowed_steer_origins)[0]
            else:
                effective = "untrusted"
        # No authorization pre-check here either: submit() validates
        # text/kind/origin in the queue before the credential check.
        return self.submit(
            text, kind="steer", origin=effective, steer_token=steer_token
        )

    # -- lifecycle ------------------------------------------------------
    def pause(self) -> None:
        if self.state in (RunState.IDLE, RunState.RUNNING):
            self.state = RunState.PAUSED
            self._emit("run_paused")

    def resume(self) -> list[PromptItem]:
        """Un-park the run; with a runner attached, drain the queue."""
        if self.state in (RunState.FINISHED, RunState.FAILED):
            raise RuntimeError(
                f"run {self.run_id} is {self.state.value}; cannot resume"
            )
        # Apply the PAUSED transition even when called re-entrantly from
        # inside the runner/subscriber: an explicit pause()+resume() pair
        # there must leave the run unparked so the outer drain continues.
        # Only nested draining is suppressed while _executing, since the
        # outer run_next/drain frame owns execution. A RUNNING state with
        # no frame executing (between manual run_next() calls) drains.
        was_paused = self.state is RunState.PAUSED
        if was_paused:
            self.state = RunState.IDLE
            self._emit("run_resumed")
        if getattr(self, "_executing", False):
            return []
        if self.runner is None:
            return []
        if not was_paused:
            # A resume that drains is a resume regardless of prior state:
            # emit consistently so consumers can distinguish it from a
            # fresh drain() call.
            self._emit("run_resumed")
        return self.drain()

    def finish(self, reason: str = "completed") -> bool:
        """Terminate the run. Returns False when already terminal."""
        if self.state in (RunState.FINISHED, RunState.FAILED):
            return False
        # Items that emitted prompt_started but were requeued when a
        # subscriber paused during that emit: snapshot them (with their
        # queued ids) before cancel_all, so finish() can still give each
        # its terminal prompt_cancelled before run_finished.
        started_queued = [
            (entry_item, entry_id)
            for entry_item, _k, _t, entry_id, snap_status, *_rest in list(
                self.queue._items
            )
            if snap_status is PromptStatus.QUEUED and self._was_started(entry_item)
        ]
        cancelled = self.queue.cancel_all(reason=f"run finished: {reason}")
        self.state = RunState.FINISHED
        self.finish_reason = reason
        started = self._started_item
        if started is not None and started.status is PromptStatus.ACTIVE:
            # Popped by run_next but not yet run (finish() inside the
            # prompt_started emit): cancel_all missed it, so count it here
            # and give its prompt_started a terminal event before
            # run_finished.
            started.status = PromptStatus.CANCELLED
            started.error = f"run finished: {reason}"
            cancelled += 1
            self._started_item = None
            self._started_ids.discard(id(started))
            self._emit(
                "prompt_cancelled",
                item_id=self._started_item_id or started.item_id,
                error=started.error,
            )
        active = self._active_item
        if active is not None and active.status is PromptStatus.ACTIVE:
            # finish() from inside the runner: cancel the active item and
            # emit its terminal event before run_finished, so run_next
            # cannot later emit prompt_done after run_finished.
            active.status = PromptStatus.CANCELLED
            active.error = f"run finished: {reason}"
            cancelled += 1
            self._started_ids.discard(id(active))
            self._emit(
                "prompt_cancelled",
                item_id=self._active_item_id or active.item_id,
                error=active.error,
            )
        for requeued_item, queued_id in started_queued:
            if requeued_item is started or requeued_item is active:
                continue
            if not self._was_started(requeued_item):
                continue
            self._started_ids.discard(id(requeued_item))
            self._emit(
                "prompt_cancelled",
                item_id=queued_id,
                error=requeued_item.error or f"run finished: {reason}",
            )
        # Terminal: no popped item may linger in _active_ids (started,
        # active-in-runner, or popped via queue.next()); a long-lived
        # handle must not retain every completed PromptItem forever.
        self.queue._active_ids.clear()
        self._emit("run_finished", reason=reason, cancelled=cancelled)
        return True

    # -- execution ------------------------------------------------------
    def run_next(self) -> PromptItem | None:
        if self.runner is None:
            raise RuntimeError("no runner attached to this RunHandle")
        if getattr(self, "_executing", False):
            return None
        if self.state in (RunState.FINISHED, RunState.FAILED, RunState.PAUSED):
            return None
        popped = self.queue._pop_next()
        if popped is None:
            if self.state is RunState.RUNNING:
                self.state = RunState.IDLE
            return None
        item, popped_kind, popped_text, popped_id = popped
        snap_result, snap_error = copy.deepcopy(item.result), copy.deepcopy(item.error)
        snap_submitted_at, snap_origin = item.submitted_at, item.origin
        self.state = RunState.RUNNING
        # Set the re-entrancy guard before prompt_started and keep it set
        # through prompt_done/prompt_failed: a subscriber calling
        # run_next()/drain() during those emits must not pop later items
        # ahead of this item's runner.
        self._executing = True
        try:
            self._started_item = item
            self._started_item_id = popped_id
            if not self._was_started(item):
                self._mark_started(item)
                self._emit("prompt_started", item_id=popped_id, prompt_kind=popped_kind)
            # A subscriber may pause()/finish() during prompt_started;
            # honour that before the runner runs. Paused work is requeued
            # behind any steer submitted during the emit (steer-ahead
            # semantics) and ahead of queued prompts; work on a terminal
            # run is cancelled, never run.
            if self.state is RunState.PAUSED:
                self._started_item = None
                item.text = popped_text
                item.item_id = popped_id
                item.kind = popped_kind
                item.result = snap_result
                item.error = snap_error
                item.submitted_at = snap_submitted_at
                item.origin = snap_origin
                item.status = PromptStatus.QUEUED
                self.queue._requeue(
                    item,
                    popped_kind,
                    popped_text,
                    popped_id,
                    status=PromptStatus.QUEUED,
                    result=snap_result,
                    error=snap_error,
                    submitted_at=snap_submitted_at,
                    origin=snap_origin,
                )
                return None
            if self.state in (RunState.FINISHED, RunState.FAILED):
                self._started_item = None
                item.text = popped_text
                item.item_id = popped_id
                item.kind = popped_kind
                item.result = snap_result
                item.submitted_at = snap_submitted_at
                item.origin = snap_origin
                if item.status is not PromptStatus.CANCELLED:
                    # finish() normally already cancelled+emitted this item;
                    # emit the terminal event only when it did not.
                    item.status = PromptStatus.CANCELLED
                    item.error = (
                        f"run finished: {self.finish_reason}"
                        if self.finish_reason
                        else "run finished before item ran"
                    )
                    self._emit("prompt_cancelled", item_id=popped_id, error=item.error)
                self._started_ids.discard(id(item))
                return None
            # Undo any mutation made during the prompt_started emit, then
            # hand the queued payload to the runner.
            self._started_item = None
            item.text = popped_text
            item.item_id = popped_id
            item.kind = popped_kind
            item.status = PromptStatus.ACTIVE
            # Hand the runner its own deepcopy: in-place mutation by a
            # prompt_started subscriber/runner must not alias (and so
            # forge) snap_result restored on cancelled paths.
            item.result = copy.deepcopy(snap_result)
            item.error = copy.deepcopy(snap_error)
            item.submitted_at = snap_submitted_at
            item.origin = snap_origin
            self._active_item = item
            self._active_item_id = popped_id
            try:
                runner_result = self.runner(item)
            except Exception as exc:  # runner failure fails item and run
                self._active_item = None
                if item.status is PromptStatus.CANCELLED:
                    item.result = snap_result
                    self._started_ids.discard(id(item))
                    return item
                item.status = PromptStatus.FAILED
                item.error = f"{type(exc).__name__}: {exc}"
                # The runner may have paused/finished the run mid-call;
                # only fail the run itself when still running/idle (a
                # pause()+resume() pair inside the runner leaves IDLE
                # while _executing), and cancel any still-queued work
                # instead of stranding it QUEUED. A PAUSED run stays
                # paused for its operator to decide.
                if self.state in (RunState.RUNNING, RunState.IDLE):
                    self.queue.cancel_all(reason=f"run failed: {item.error}")
                    self.state = RunState.FAILED
                self._started_ids.discard(id(item))
                self._emit("prompt_failed", item_id=popped_id, error=item.error)
                return item
            self._active_item = None
            if item.status is PromptStatus.CANCELLED:
                # finish() during the runner already emitted
                # prompt_cancelled before run_finished; no prompt_done,
                # and the late runner result must not land on the item.
                item.result = snap_result
                self._started_ids.discard(id(item))
                return item
            item.result = runner_result
            item.status = PromptStatus.DONE
            # A completed item always reports prompt_done, even when the
            # runner paused/finished mid-call; only the IDLE transition
            # is re-checked (after _emit, so a subscriber pause()/finish()
            # is not overwritten).
            self._started_ids.discard(id(item))
            self._emit("prompt_done", item_id=popped_id)
            if self.state is RunState.RUNNING and len(self.queue) == 0:
                self.state = RunState.IDLE
            return item
        finally:
            # Terminal paths (done/failed/cancelled-by-finish) release
            # the _active_ids entry _pop_next created; the paused
            # requeue already removed it, and a still-ACTIVE item
            # (e.g. BaseException unwinding) stays tracked.
            if (
                self.queue._active_ids.get(popped_id) is item
                and item.status is not PromptStatus.ACTIVE
            ):
                self.queue._active_ids.pop(popped_id, None)
            self._executing = False

    def drain(self) -> list[PromptItem]:
        if getattr(self, "_executing", False):
            return []
        done: list[PromptItem] = []
        while True:
            item = self.run_next()
            if item is None:
                return done
            if item.status is PromptStatus.CANCELLED:
                # Cancelled-by-finish() during the runner: not done work.
                return done
            done.append(item)
            if item.status is PromptStatus.FAILED:
                return done


__all__ = [
    "Agent",
    "AgentEvent",
    "PromptItem",
    "PromptQueue",
    "PromptStatus",
    "RunHandle",
    "RunState",
    "StreamDelta",
    "run_conversation",
]
