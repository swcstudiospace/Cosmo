"""Wave 4: tools + skills expansion (contract §7, §9, C-09).

The invocation surface is wired to the full served roster discovered
through the service's own MCP discovery (with schema hashes), and to
the repo skill set as invocable entries — with the §7.4 category gate
exactly as Wave 3 left it. A fake MCP server stands in for the repo
server (its roster sample copies real served names and their real
categories); the repo-skill provider is also proven against the real
tree.
"""

import hashlib
import json
import sys
import textwrap
from pathlib import Path

import pytest

from omega_prime.interface import InterfaceService, RefusalError
from omega_prime.interface.canon import canonical_json
from omega_prime.interface.discovery import McpStdioDiscovery
from omega_prime.interface.events import InMemoryBus
from omega_prime.interface.executor import McpStdioExecutor
from omega_prime.interface.roster import RepoSkills
from omega_prime.interface.store import SqliteLedger

# Real served names, grouped by their real §7.4 category.
READ_CHECK = ["lead_brief", "lead_roster_status", "qua_gates_run",
              "qua_secret_scan", "infra_railway_status", "ult_status",
              "sys_index_query", "app_api_smoke", "mob_device_list",
              "web_preview_check", "cron_jobs_list", "omega_command",
              "durable_status"]
BLOCKED = {"write_file": "write", "edit_file": "write",
           "delegate_task": "write", "telegram_send": "send",
           "x_post": "send", "web_vercel_promote": "deploy",
           "infra_railway_redeploy": "deploy",
           "qua_receipt_approve": "claim/approval/process-control",
           "exec_job_start": "claim/approval/process-control",
           "qua_greptile_review": "greptile-refused"}
SAMPLE_ROSTER = READ_CHECK + list(BLOCKED)

FAKE_SERVER = textwrap.dedent("""
    import json, sys
    ROSTER = %r
    for line in sys.stdin:
        msg = json.loads(line)
        method = msg.get("method")
        if method == "initialize":
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"],
                              "result": {"protocolVersion": "2025-03-26"}}), flush=True)
        elif method == "tools/list":
            tools = [{"name": n, "description": "fake",
                      "inputSchema": {"type": "object"}} for n in ROSTER]
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"],
                              "result": {"tools": tools}}), flush=True)
        elif method == "tools/call":
            params = msg.get("params") or {}
            echo = json.dumps({"tool": params.get("name"),
                               "arguments": params.get("arguments") or {}})
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {
                "content": [{"type": "text", "text": echo}],
                "isError": False}}), flush=True)
""") % (SAMPLE_ROSTER,)


class Clock:
    def __init__(self):
        self.t = 1_700_000_000.0

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


@pytest.fixture()
def server(tmp_path):
    path = tmp_path / "fake_mcp.py"
    path.write_text(FAKE_SERVER)
    return [sys.executable, str(path)]


@pytest.fixture()
def skills_dir(tmp_path):
    root = tmp_path / "skills"
    for name, body in [("alpha-skill", "Alpha instructions."),
                       ("beta-skill", "Beta instructions.")]:
        d = root / name
        d.mkdir(parents=True)
        (d / "SKILL.md").write_text(
            f"---\nname: {name}\n---\n{body}\n", encoding="utf-8")
    return root


@pytest.fixture()
def svc(tmp_path, server, skills_dir):
    clock = Clock()
    skills = RepoSkills(skills_dir)
    s = InterfaceService(
        SqliteLedger(str(tmp_path / "ledger.db")), InMemoryBus(),
        tmp_path / "run", clock=clock,
        discovery=McpStdioDiscovery(command=server).list_tools,
        skills_provider=skills,
        tool_executor=McpStdioExecutor(command=server),
        skill_executor=skills.load)
    s._clock = clock
    return s


def dispatch(svc, **kw):
    args = {"prompt": "expand the surface", "idempotency_key": "w4-1", **kw}
    return svc.dispatch("operator", args)


RECEIPT_FIELDS = ("correlation_id", "caller", "dispatch_id", "outcome",
                  "duration_ms", "error_code", "detail")


def test_capability_covers_roster_with_categories_and_hashes(svc):
    cap = svc.capability()
    assert cap["tool_count"] == len(SAMPLE_ROSTER)
    assert cap["schemas_complete"] is True
    by_name = {t["name"]: t for t in cap["tools"]}
    for name in READ_CHECK:
        assert by_name[name]["category"] == "read/check"
        expected = hashlib.sha256(
            canonical_json({"type": "object"}).encode()).hexdigest()
        assert by_name[name]["schema_hash"] == expected
    for name, category in BLOCKED.items():
        assert by_name[name]["category"] == category
    assert cap["skills"] == ["alpha-skill", "beta-skill"]


def test_invocation_receipts_across_families(svc):
    d = dispatch(svc)
    for tool in READ_CHECK:
        out = svc.invoke_tool("claude-seat", d["dispatch_id"], tool,
                              {"q": tool})
        receipt = out["receipt"]
        assert receipt["outcome"] == "ok", tool
        assert receipt["tool"] == tool
        assert receipt["error_code"] is None
        for field in RECEIPT_FIELDS:
            assert field in receipt
        echoed = json.loads(out["result"]["content"][0]["text"])
        assert echoed == {"tool": tool, "arguments": {"q": tool}}
    receipts = svc.ledger.receipts()
    assert len([r for r in receipts if r.get("tool")]) == len(READ_CHECK)


def test_gate_refusals_recorded_for_blocked_categories(svc):
    d = dispatch(svc)
    before = len(svc.ledger.refusals())
    for tool, category in BLOCKED.items():
        out = svc.invoke_tool("claude-seat", d["dispatch_id"], tool,
                              executor=lambda t, a: {"should": "not run"})
        receipt = out["receipt"]
        assert receipt["outcome"] == "refused", tool
        assert receipt["error_code"] == "GATE_REFUSAL"
        if tool == "qua_greptile_review":
            assert "standing policy" in receipt["detail"]
        else:
            assert category in receipt["detail"]
        assert out["result"] is None
    refusals = svc.ledger.refusals()[before:]
    assert len(refusals) == len(BLOCKED)
    assert all(r["error_code"] == "GATE_REFUSAL" for r in refusals)


def test_unknown_tool_and_skill_refused(svc):
    d = dispatch(svc)
    out = svc.invoke_tool("claude-seat", d["dispatch_id"], "no_such_tool",
                          executor=lambda t, a: None)
    assert out["receipt"]["outcome"] == "refused"
    assert "served roster" in out["receipt"]["detail"]
    sk = svc.invoke_skill("claude-seat", d["dispatch_id"], "no-such-skill")
    assert sk["receipt"]["outcome"] == "refused"
    assert sk["receipt"]["error_code"] == "GATE_REFUSAL"
    assert any(r["route"] == "invoke-skill" for r in svc.ledger.refusals())


def test_skill_invocation_loads_instructions(svc, skills_dir):
    d = dispatch(svc)
    out = svc.invoke_skill("claude-seat", d["dispatch_id"], "alpha-skill",
                           via="omega_command")
    receipt = out["receipt"]
    assert receipt["outcome"] == "ok" and receipt["skill"] == "alpha-skill"
    for field in RECEIPT_FIELDS:
        assert field in receipt
    text = (skills_dir / "alpha-skill" / "SKILL.md").read_text()
    assert out["result"]["content"] == text
    assert out["result"]["sha256"] == hashlib.sha256(
        text.encode()).hexdigest()
    events = svc.ledger.events(d["dispatch_id"])
    invoked = next(e for e in events if e["class"] == "skill.invoked")
    assert invoked["via"] == "omega_command"


def test_fingerprint_refresh_on_roster_drift(tmp_path, skills_dir):
    clock = Clock()
    holder = {"tools": [{"name": n, "inputSchema": {"type": "object"}}
                        for n in ("lead_brief", "write_file")]}
    skills = RepoSkills(skills_dir)
    s = InterfaceService(
        SqliteLedger(str(tmp_path / "ledger.db")), InMemoryBus(),
        tmp_path / "run", clock=clock,
        discovery=lambda: holder["tools"], skills_provider=skills,
        skill_executor=skills.load)
    d = s.dispatch("operator", {"prompt": "drift", "idempotency_key": "d-1"})
    cap1 = s.capability()
    assert s.verify_fingerprint(cap1["fingerprint"])
    ok = s.invoke_tool("claude-seat", d["dispatch_id"], "lead_brief",
                       executor=lambda t, a: {"ran": t})
    assert ok["receipt"]["outcome"] == "ok"

    # Roster drifts: lead_brief leaves, ult_status arrives.
    holder["tools"] = [{"name": n, "inputSchema": {"type": "object"}}
                       for n in ("ult_status", "write_file")]
    cap2 = s.capability(force=True)
    assert cap2["fingerprint"] != cap1["fingerprint"]
    with pytest.raises(RefusalError) as e:
        s.verify_fingerprint(cap1["fingerprint"])
    assert e.value.code == "CAPABILITY_MISMATCH"
    gone = s.invoke_tool("claude-seat", d["dispatch_id"], "lead_brief",
                         executor=lambda t, a: {"ran": t})
    assert gone["receipt"]["outcome"] == "refused"
    new = s.invoke_tool("claude-seat", d["dispatch_id"], "ult_status",
                        executor=lambda t, a: {"ran": t})
    assert new["receipt"]["outcome"] == "ok"


def test_repo_skills_provider_matches_real_tree():
    skills = RepoSkills()
    names = skills.names()
    expected = sorted(p.parent.name
                      for p in Path(skills.root).glob("*/SKILL.md"))
    assert names == expected and len(names) == 37  # contract §7.2 census
    assert "python" in names and "verification-receipts" in names
    loaded = skills.load("python")
    assert loaded["content"].startswith("---")
    assert loaded["sha256"] == hashlib.sha256(
        loaded["content"].encode()).hexdigest()
    with pytest.raises(KeyError):
        skills.load("../python")
