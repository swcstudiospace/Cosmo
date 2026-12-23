"""Regression tests for the lead_brief / lead_doctor recall timeout fix.

Design §4.3 (omega-prime-harness-continuum): the substrate server's
``memory_search`` can take ~183 s while the bridge subprocess timeout
was 150 s, so ``brief()``/``doctor()`` — the only lead reads that call
``memory_recall()`` — blocked past any sane caller budget. The fix
bounds the desk-read bridge client (``OMEGA_DESK_READ_TIMEOUT``,
default 25 s, applied in ``mcp_server``) and gives ``recall_memory``
an overall deadline: a leg that exhausts the budget is marked
``unreachable`` and recall returns with the legs that answered.

No network and no real helper: the bridge runner fake simulates the
real subprocess transport, including ``subprocess.run`` timing out at
the client's per-call timeout.
"""

from __future__ import annotations

import json
import time

from omega_prime.mcp_server import _desk_read_timeout
from omega_prime.memory.backends import resolve_memory_backends
from omega_prime.memory.recall import recall_memory
from omega_prime.memory.store import MemoryStore
from omega_prime.substrate.bridge import (
    SubstrateBridgeClient,
    SubstrateHindsightRecall,
)
from omega_prime.tools.lead import LeadClient, LeadContext


def _result(payload):
    text = payload if isinstance(payload, str) else json.dumps(payload)
    return {"content": [{"type": "text", "text": text}], "isError": False}


class TimedRunner:
    """Fake bridge ``run=``: per-tool delays, honouring the call timeout.

    A tool whose delay exceeds the timeout the client passes in behaves
    exactly like ``subprocess.run(..., timeout=...)`` expiring: the
    call returns a transport failure after ``timeout`` seconds, not
    after the full delay.
    """

    def __init__(self, delays, payloads):
        self.delays = delays
        self.payloads = payloads
        self.timeouts = {}

    def __call__(self, argv, timeout):
        name = argv[argv.index("--name") + 1]
        self.timeouts[name] = timeout
        delay = self.delays.get(name, 0.0)
        if delay > timeout:
            time.sleep(timeout)
            return {"exit_code": 127, "stdout": "", "stderr": "timed out"}
        time.sleep(delay)
        return {
            "exit_code": 0,
            "stdout": json.dumps(_result(self.payloads[name])),
            "stderr": "",
        }


def _bridge_backends(tmp_path, client):
    store = MemoryStore(tmp_path / "memory")
    return resolve_memory_backends(
        local_store=store,
        substrate=client,
        hindsight=SubstrateHindsightRecall(client),
        scope="default",
        environ={},
    )


def _bridge_client(tmp_path, runner, *, timeout):
    helper = tmp_path / "substrate-mcp.py"
    helper.write_text("# fake helper\n", encoding="utf-8")
    return SubstrateBridgeClient(helper, run=runner, timeout=timeout)


def test_brief_returns_inside_budget_with_slow_substrate_leg(tmp_path):
    # memory_search would take 60 s server-side; the desk-read bound is
    # 0.3 s. The hindsight leg (memory_recall over the same bridge) is
    # fast, so brief degrades to it instead of blocking.
    runner = TimedRunner(
        delays={"memory_search": 60.0, "memory_recall": 0.0},
        payloads={
            "memory_recall": {
                "results": [{"text": "mediated fact", "bank": "sub-claude-code"}]
            }
        },
    )
    client = _bridge_client(tmp_path, runner, timeout=0.3)
    backends = _bridge_backends(tmp_path, client)
    lead = LeadClient(
        LeadContext(
            root=tmp_path,
            memory=backends.local_store,
            memory_backends=backends,
        )
    )

    started = time.monotonic()
    brief = lead.brief()
    elapsed = time.monotonic() - started

    assert elapsed < 5.0
    assert runner.timeouts["memory_search"] == 0.3
    recall = brief["recall"]
    assert recall["backends"]["substrate"]["state"] == "unreachable"
    assert recall["backends"]["substrate"]["attempted"] is True
    assert recall["backends"]["hindsight"] == {
        "state": "answered",
        "attempted": True,
    }
    assert [hit["content"] for hit in recall["results"]] == ["mediated fact"]


def test_slow_but_under_bound_substrate_leg_still_answers(tmp_path):
    runner = TimedRunner(
        delays={"memory_search": 0.2, "memory_recall": 0.0},
        payloads={
            "memory_search": {"entries": [{"text": "slow substrate fact"}]},
            "memory_recall": {"results": []},
        },
    )
    client = _bridge_client(tmp_path, runner, timeout=2.0)
    backends = _bridge_backends(tmp_path, client)

    started = time.monotonic()
    result = recall_memory(backends, "slow", scope="default", repo=None, limit=5)
    elapsed = time.monotonic() - started

    assert 0.2 <= elapsed < 2.0
    assert result["backends"]["substrate"] == {
        "state": "answered",
        "attempted": True,
    }
    assert [hit["content"] for hit in result["results"]] == ["slow substrate fact"]


class _SleepingSubstrate:
    """Duck-typed substrate leg that ignores any transport timeout."""

    def __init__(self, delay):
        self.delay = delay

    def memory_search(self, query, scope, limit, *, repo=None):
        time.sleep(self.delay)
        return [{"text": "too late fact"}]


def test_recall_deadline_marks_slow_leg_unreachable_and_returns(tmp_path):
    store = MemoryStore(tmp_path / "memory")
    backends = resolve_memory_backends(
        local_store=store,
        substrate=_SleepingSubstrate(2.0),
        scope="default",
        environ={},
    )

    started = time.monotonic()
    result = recall_memory(
        backends, "fact", scope="default", repo=None, limit=5, deadline=0.25
    )
    elapsed = time.monotonic() - started

    assert elapsed < 1.5
    assert result["backends"]["substrate"]["state"] == "unreachable"
    assert result["backends"]["substrate"]["attempted"] is True
    assert "deadline" in result["backends"]["substrate"]["error"]
    assert result["results"] == []


def test_desk_read_timeout_configuration(tmp_path):
    # mcp_server's env parsing: default 25 s, float override, junk and
    # non-positive values fall back to the default.
    assert _desk_read_timeout({}) == 25.0
    assert _desk_read_timeout({"OMEGA_DESK_READ_TIMEOUT": "7.5"}) == 7.5
    assert _desk_read_timeout({"OMEGA_DESK_READ_TIMEOUT": "junk"}) == 25.0
    assert _desk_read_timeout({"OMEGA_DESK_READ_TIMEOUT": "-1"}) == 25.0

    # from_env threads the timeout through; without one the bridge
    # keeps its 150 s default for non-desk callers.
    helper = tmp_path / "substrate-mcp.py"
    helper.write_text("# fake helper\n", encoding="utf-8")
    env = {"SUBSTRATE_BRIDGE_HELPER": str(helper)}
    assert SubstrateBridgeClient.from_env(env, timeout=25.0).timeout == 25.0
    assert SubstrateBridgeClient.from_env(env).timeout == 150.0
