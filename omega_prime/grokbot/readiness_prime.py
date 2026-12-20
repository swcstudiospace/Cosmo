# SPDX-License-Identifier: AGPL-3.0-only
"""Optional Prime local lifecycles for isolated readiness (Phase 75-07).

Scenario module owned by Native75Prime. Called by the readiness core only
when ``--include-prime`` is requested, with the enabled (ON) main probe:
the core first proves genuine OFF absence/refusal, then writes the five
enabled fixture flags into the owned disposable config and constructs the
main ON runtime. This module validates that actual ON state through
``config.load_config``/``prime_enabled`` plus the offered roster names, then
exercises every Prime family with real local effects or records a named
per-capability block. No ambient-OFF assumption is repeated here.

Shared types come only from ``local_validation`` (``ReadinessProbe``). All
other imports are production modules resolved inside the fresh product
child. No caller-env reads or mutations, no per-call RPC, no invented
registry definitions, no fake gates.
"""

from __future__ import annotations

import time
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:  # pragma: no cover - typing only, never a runtime import
    from omega_prime.grokbot.local_validation import ReadinessProbe

# Unique markers keep this scenario's disposable state disjoint from any
# other writer in the same child.
_MARK = "readiness75-prime"


def run(probe: ReadinessProbe) -> None:
    """Exercise the full optional Prime slice against the ON main probe."""
    _flag_truth(probe)
    _harness_lifecycle(probe)
    _goals_lifecycle(probe)
    _messaging_lifecycle(probe)
    _heartbeat_lifecycle(probe)
    _autonomous_lifecycle(probe)


def _prime_tool_names() -> tuple[str, ...]:
    """The canonical 19 rostered Prime tool names from their source tuples."""
    from omega_prime.tools.agent_message import MESSAGING_TOOL_NAMES
    from omega_prime.tools.autonomous import AUTONOMOUS_TOOL_NAMES
    from omega_prime.tools.goals import GOAL_TOOL_NAMES
    from omega_prime.tools.harness import HARNESS_TOOL_NAMES
    from omega_prime.tools.heartbeat import HEARTBEAT_TOOL_NAMES

    return (
        *HARNESS_TOOL_NAMES,
        *GOAL_TOOL_NAMES,
        *HEARTBEAT_TOOL_NAMES,
        *AUTONOMOUS_TOOL_NAMES,
        *MESSAGING_TOOL_NAMES,
    )


def _result(probe: ReadinessProbe, name: str, arguments: dict[str, Any]) -> Any:
    """Call through the real emulator and return the inner result payload."""
    envelope = probe.call(name, arguments)
    probe.check(
        envelope.get("status") == "ok",
        f"{name} returned a successful envelope",
    )
    return envelope.get("result")


def _direct(
    probe: ReadinessProbe, name: str, arguments: dict[str, Any]
) -> dict[str, Any]:
    """Deliberate negative dispatch through the real emulator, unraised."""
    return probe.emulator.execute_tool(name, dict(arguments))


def _expect_refusal(
    probe: ReadinessProbe,
    check_name: str,
    tool: str,
    arguments: dict[str, Any],
    markers: tuple[str, ...],
) -> str:
    """Frozen negative protocol: refusal AND no-effect validation, control-only.

    Uses the real ``probe.emulator.execute_tool`` directly (never ``call``,
    which raises on invocation errors), asserts an error envelope naming the
    expected gap, rejects authorization text as an eligible local failure
    (Core supplies targeted grants, so approvals are never the gap), and
    records control-only ``tools=()``. Returns the refusal text.
    """
    outcome = _direct(probe, tool, arguments)
    probe.check(
        outcome.get("status") == "error",
        f"{tool} refuses the deliberate negative case",
    )
    text = str(outcome.get("error") or outcome.get("result") or outcome)
    # The complete refusal reaches the shared full-input redaction+strong gate
    # via record/blocked/_failed_check BEFORE any flatten/clip. Never clip raw
    # text here: a low-entropy prefix window would pass the gate while the full
    # candidate trips it (T-75-04-03).
    probe.check(
        "approval required" not in text and "policy forbids" not in text,
        f"{tool} refusal is the genuine gap, not authorization: {text}",
    )
    probe.check(
        any(marker in text for marker in markers),
        f"{tool} refusal names the expected gap: {text}",
    )
    probe.record(check_name, (), f"{tool} refused as expected: {text}")
    return text


def _flag_truth(probe: ReadinessProbe) -> None:
    """Validate actual enabled config state and offered roster names.

    Control-only: no tool is dispatched here; the lifecycles below provide
    the exercised evidence. ``config.load_config`` reads the child process
    environment independently, so this observes the genuine fixture ON
    state the core constructed, never an env-mapping fake gate.
    """
    from omega_prime.config import PRIME_FAMILIES, load_config, prime_enabled

    config = load_config(probe.emulator.root)
    for family in PRIME_FAMILIES:
        probe.check(
            prime_enabled(config, family) is True,
            f"prime family {family!r} is actually enabled in the fixture config",
        )
    names = _prime_tool_names()
    probe.check(len(names) == 19, "prime roster universe is the 19 canonical names")
    offered = set(probe.emulator.runtime.tool_names)
    missing = [name for name in names if name not in offered]
    probe.check(not missing, f"all 19 prime tools offered, missing={missing!r}")
    probe.record(
        "prime_enabled_config",
        (),
        "actual load_config shows all five families enabled and all 19 "
        "canonical prime tools offered; no tool dispatched yet",
    )


def _harness_lifecycle(probe: ReadinessProbe) -> None:
    """Upsert/get/list/refine/rollback/delete with fresh-store reads."""
    note_id = f"{_MARK}-note-1"
    refined_id = f"{_MARK}-refined-1"
    marker = f"{_MARK} memory marker alpha"
    body_v1 = f"original body carrying {marker}"

    entry = _result(
        probe,
        "harness_upsert",
        {"kind": "memory", "id": note_id, "title": "readiness note", "body": body_v1},
    )
    probe.check(entry.get("id") == note_id, "harness upsert returns the entry")
    probe.check(entry.get("body") == body_v1, "harness upsert stores the body")

    seen = _result(probe, "harness_get", {"kind": "memory", "id": note_id})
    probe.check(seen.get("body") == body_v1, "fresh harness_get reads the body back")

    listed = _result(probe, "harness_list", {"kind": "memory"})
    probe.check(
        any(row.get("id") == note_id for row in listed),
        "harness_list contains the upserted entry",
    )

    trajectory = f"turn transcript: the operator wrote down {marker} verbatim"
    refined = _result(
        probe,
        "harness_refine",
        {
            "trigger": "readiness refine check",
            "proposals": [
                {
                    "kind": "memory",
                    "id": refined_id,
                    "title": "refined note",
                    "body": f"refinement backed by {marker}",
                    "evidence": [marker],
                }
            ],
            "trajectory": trajectory,
        },
    )
    probe.check(
        len(refined.get("applied", [])) == 1, "refine applied the backed proposal"
    )
    probe.check(refined.get("rejected", []) == [], "refine rejected nothing")
    got_refined = _result(probe, "harness_get", {"kind": "memory", "id": refined_id})
    probe.check(
        marker in str(got_refined.get("body", "")),
        "fresh harness_get reads the refined entry",
    )

    rolled = _result(probe, "harness_rollback", {})
    probe.check(rolled.get("restored") is True, "rollback restored the snapshot")
    _expect_refusal(
        probe,
        "prime_harness_rollback_absence",
        "harness_get",
        {"kind": "memory", "id": refined_id},
        ("no memory entry", refined_id),
    )
    after_list = _result(probe, "harness_list", {"kind": "memory"})
    probe.check(
        all(row.get("id") != refined_id for row in after_list),
        "fresh list confirms the refined entry is actually absent",
    )
    kept = _result(probe, "harness_get", {"kind": "memory", "id": note_id})
    probe.check(kept.get("body") == body_v1, "original entry survives the rollback")

    deleted = _result(probe, "harness_delete", {"kind": "memory", "id": note_id})
    probe.check(deleted.get("deleted") is True, "harness delete removes the entry")
    _expect_refusal(
        probe,
        "prime_harness_delete_absence",
        "harness_get",
        {"kind": "memory", "id": note_id},
        ("no memory entry", note_id),
    )
    final_list = _result(probe, "harness_list", {"kind": "memory"})
    probe.check(
        all(row.get("id") != note_id for row in final_list),
        "fresh list confirms the deleted entry is actually absent",
    )
    probe.record(
        "prime_harness",
        (
            "harness_upsert",
            "harness_get",
            "harness_list",
            "harness_refine",
            "harness_rollback",
            "harness_delete",
        ),
        "real trajectory/proposals refine, snapshot rollback verified by fresh "
        "reads, delete cleanup leaves no residue",
    )


def _goals_lifecycle(probe: ReadinessProbe) -> None:
    """Set/pause/resume/status/clear with checked prime_status transitions.

    The real ``goal_status`` payload carries the transition in
    ``prime_status`` (``PrimeGoalStore.prime_status`` merges base
    ``objective``/``steps`` with the sidecar ``prime_status``), never a
    top-level ``status`` or ``steps_total`` key.
    """
    objective = f"{_MARK} objective: prove local goal transitions"
    started = _result(
        probe,
        "goal_set",
        {"objective": objective, "token_budget": 1000, "steps": ["draft", "verify"]},
    )
    probe.check(started.get("objective") == objective, "goal_set stores the objective")
    probe.check(
        started.get("prime_status") == "active", "goal_set returns active prime_status"
    )

    active = _result(probe, "goal_status", {})
    probe.check(
        active.get("prime_status") == "active", "fresh status is active after set"
    )
    probe.check(
        active.get("objective") == objective, "fresh status carries the objective"
    )
    probe.check(len(active.get("steps", [])) == 2, "fresh status carries both steps")
    probe.check(
        active.get("token_budget") == 1000, "fresh status carries the token budget"
    )

    paused = _result(probe, "goal_pause", {})
    probe.check(
        paused.get("prime_status") == "paused", "goal_pause transitions to paused"
    )
    probe.check(
        _result(probe, "goal_status", {}).get("prime_status") == "paused",
        "fresh status stays paused",
    )

    resumed = _result(probe, "goal_resume", {})
    probe.check(
        resumed.get("prime_status") == "active", "goal_resume transitions to active"
    )
    probe.check(
        _result(probe, "goal_status", {}).get("prime_status") == "active",
        "fresh status stays active",
    )

    cleared = _result(probe, "goal_clear", {})
    probe.check(
        cleared.get("prime_status") == "cleared", "goal_clear transitions to cleared"
    )
    empty = _result(probe, "goal_status", {})
    probe.check(empty.get("prime_status") == "cleared", "fresh status stays cleared")
    probe.check(not empty.get("objective"), "cleared goal carries no objective")
    probe.record(
        "prime_goals",
        ("goal_set", "goal_status", "goal_pause", "goal_resume", "goal_clear"),
        "set/active, pause/paused, resume/active, clear/cleared all verified "
        "through fresh goal_status prime_status reads",
    )


def _messaging_lifecycle(probe: ReadinessProbe) -> None:
    """Send to a real registry recipient, verify delivery, observe honestly.

    Delivery runs through the actual in-process ``SessionRegistry``
    singleton the rostered tools are bound to. This is labeled in-memory
    local delivery: it proves nothing about cross-process, bus, or durable
    messaging.
    """
    from omega_prime.tools import agent_message as _messaging_tools

    sessions = _messaging_tools._shared_registry()
    members_before = set(sessions.members())
    peer = f"{_MARK}-peer-1"
    sessions.register(peer)
    members = set(sessions.members())
    probe.check(peer in members, "peer session registers on the real shared registry")
    probe.check(
        members_before < members or peer in members_before,
        "registry membership reflects the actual registration",
    )

    body = f"{_MARK} hello peer"
    sent = _result(probe, "agent_message_send", {"recipient": peer, "body": body})
    delivered = sent.get("delivered")
    probe.check(
        isinstance(delivered, dict), "send returns the delivered message envelope"
    )
    probe.check(
        delivered.get("body") == body, "delivered envelope carries the real body"
    )
    probe.check(delivered.get("recipient") == peer, "delivered envelope names the peer")
    sender = delivered.get("sender")
    probe.check(
        isinstance(sender, str) and sender in set(sessions.members()),
        "delivered envelope names the real bound sender session",
    )

    inbox = sessions.observe(peer)
    probe.check(
        any(
            isinstance(row, dict)
            and row.get("body") == body
            and row.get("recipient") == peer
            and row.get("sender") == sender
            and row.get("id") == delivered.get("id")
            for row in inbox
        ),
        "peer's independently observed inbox holds the exact sent message",
    )

    own_inbox = _result(probe, "agent_observe", {})
    probe.check(
        isinstance(own_inbox, list), "agent_observe returns the own-session list"
    )
    probe.record(
        "prime_messaging",
        ("agent_message_send", "agent_observe"),
        "in-memory SessionRegistry delivery to a genuinely registered peer, "
        "verified by a real registry read; not cross-process/bus/durable",
    )


def _heartbeat_lifecycle(probe: ReadinessProbe) -> None:
    """Bound-runner delivery plus list/clear/stop/close on the real runtime."""
    from omega_prime.cron.heartbeat_runtime import HeartbeatRuntime

    registry = probe.emulator.registry
    runtime = registry.runtime_bindings.get("prime_heartbeat")
    probe.check(
        isinstance(runtime, HeartbeatRuntime),
        "heartbeat tools own a genuine HeartbeatRuntime binding",
    )
    install = str(probe.layout.install)
    probe.check(
        str(runtime.path).startswith(install),
        "heartbeat journal lives under the disposable install tree",
    )

    delivered: list[str] = []

    def _runner(prompt: str) -> dict[str, Any]:
        delivered.append(prompt)
        return {"ok": True, "echo": prompt}

    session = f"{_MARK}-beat"
    runtime.bind(session, _runner)
    probe.check(session in runtime.bindings, "named runner binding is observable")
    runtime.start()

    prompt = f"{_MARK} ping"
    try:
        scheduled = _result(
            probe,
            "heartbeat_set",
            {"session": session, "prompt": prompt, "interval_seconds": 3600},
        )
        job_id = scheduled.get("scheduled")
        probe.check(
            isinstance(job_id, str) and bool(job_id), "heartbeat_set returns a job id"
        )

        deadline = time.monotonic() + 20.0
        while prompt not in delivered and time.monotonic() < deadline:
            time.sleep(0.2)
        probe.check(
            prompt in delivered,
            "bound runner observed the scheduled beat (delivery, not scheduling)",
        )

        jobs = _result(probe, "heartbeat_list", {})
        probe.check(
            any(isinstance(row, dict) and row.get("id") == job_id for row in jobs),
            "heartbeat_list shows the scheduled job",
        )
        cleared = _result(probe, "heartbeat_clear", {"job_id": job_id})
        probe.check(
            cleared.get("cleared") is True
            or cleared.get("removed") is True
            or job_id
            not in {
                row.get("id")
                for row in _result(probe, "heartbeat_list", {})
                if isinstance(row, dict)
            },
            "heartbeat_clear removes the job",
        )
    finally:
        runtime.stop(wait=True)
        runtime.close()
    probe.check(
        session not in runtime.bindings,
        "close() drops the named binding",
    )
    probe.record(
        "prime_heartbeat",
        ("heartbeat_set", "heartbeat_list", "heartbeat_clear"),
        "delivery observed inside the bound runner topical callback; "
        "stop(wait=True)+close() dropped bindings",
    )


def _autonomous_lifecycle(probe: ReadinessProbe) -> None:
    """Controller state plus real driven turns with per-turn payloads."""
    from omega_prime.agent.autonomous import AutonomousDriver
    from omega_prime.prime.autonomous import AutonomousConnector

    started = _result(probe, "autonomous_start", {"max_turns": 2})
    probe.check(started.get("started") is True, "autonomous run actually starts")

    state = probe.emulator.registry.runtime_bindings.get("prime_autonomous")
    raw_driver = state.get("driver") if isinstance(state, dict) else None
    if not isinstance(raw_driver, AutonomousDriver):
        probe.check(False, "start installs the genuine driver seam")
        return
    driver = raw_driver
    probe.check(bool(driver.running) is True, "driver reports running after start")

    connector = AutonomousConnector(probe.emulator.root)
    first = connector.after_turn(
        driver, {"completed": True, "usage": {"total_tokens": 10}}
    )
    probe.check(first.get("action") == "continue", "first driven turn continues")
    probe.check(first.get("turns") == 1, "first verdict carries per-turn payload")
    second = connector.after_turn(
        driver, {"completed": True, "usage": {"total_tokens": 10}}
    )
    probe.check(second.get("action") == "stop", "second driven turn stops at budget")
    probe.check(
        second.get("reason") == "autonomous_max_turns",
        "stop reason names the exhausted turn budget honestly",
    )

    status = _result(probe, "autonomous_status", {})
    probe.check(status.get("turns") == 2, "status shows both driven turns")
    probe.check(
        status.get("stopped") == "autonomous_max_turns",
        "status carries the genuine stop reason",
    )
    stopped = _result(probe, "autonomous_stop", {})
    probe.check(stopped.get("stopped") is True, "autonomous stop closes the run")
    probe.record(
        "prime_autonomous",
        ("autonomous_start", "autonomous_status", "autonomous_stop"),
        "real controller plus two after_turn payloads (continue then "
        "max_turns stop); started/running alone never counted as work",
    )


class _RecordingStore:
    """Minimal duck-typed session roster for create_session persistence."""

    def __init__(self) -> None:
        self.rows: list[tuple[Any, Any, Any]] = []

    def create(self, *, session_id: Any, name: Any, prompt: Any) -> None:
        self.rows.append((session_id, name, prompt))


_NATIVE_MARKERS = (
    "extension",
    "not built",
    "omega_prime_prime",
    "ImportError",
    "No module named",
    "cannot load",
)


__all__ = ["run"]
