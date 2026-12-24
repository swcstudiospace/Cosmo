#!/usr/bin/env python3
"""The `omp` principal, offline: the real ProviderService over fake
ledger and flow adapters. omp holds the client verbs under its own
token and caller identity, and none of the seat or operator verbs.

The lxml-backed prompt structuring is replaced (it is proven by
tests/xml_hook_unit_test.py and needs no principal).

Usage: python3 tests/omp_principal_test.py
Exit 0 = all pass.
"""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).parent.parent
HOME = Path(tempfile.mkdtemp(prefix="kb-omp-"))
RUN = HOME / "run"
RUN.mkdir()
(HOME / "logs").mkdir()
os.environ["KBRIDGE_HOME"] = str(HOME)
os.environ.pop("KBRIDGE_RUN_DIR", None)
os.environ.pop("MSEAT_CONTRACT_HOME", None)
(RUN / "omp-token").write_text("test-omp-token\n")
(RUN / "bridge-token").write_text("test-kanbanos-token\n")
sys.path.insert(0, str(ROOT / "src"))
import muse_session_provider as package  # noqa: E402
from muse_session_provider import auth, provider  # noqa: E402
from muse_session_provider.runtime import Refusal, now_iso  # noqa: E402
from muse_session_provider.store import CACHE  # noqa: E402

RESULTS = []


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name,
          ("— " + str(evidence)[:200]) if evidence else "")


class FakePlane:
    def query(self, sql, database=None):
        return None

    def rows(self, sql, database=None):
        if "FROM hitl WHERE hitl_id=" in sql:
            return [["OPEN", "proceed?", now_iso(), "[]", ""]]
        return []

    def ensure(self):
        return None


class FakeNats:
    def js_publish(self, subject, payload):
        return {"seq": 1}


class Handler:
    def __init__(self, token):
        self.headers = {"Authorization": "Bearer " + token}


def dispatch(svc, principal, **arguments):
    return svc.handle_post("/dispatch", principal, {
        "contract_version": "1.0.0", "tool": "session.dispatch",
        "arguments": {"prompt": "do the thing", **arguments}})


def refused(svc, path, principal, body):
    try:
        svc.handle_post(path, principal, body)
    except Refusal as e:
        return e.code == "GATE_REFUSAL"
    return False


def main():
    package.bind_host(plane=FakePlane(), nats=FakeNats(),
                      replay_events=lambda did, from_seq: 0)
    provider.structure_prompt = lambda kind, raw, meta, **kw: "<prompt/>"
    provider.canonical_prompt_hash = lambda xml: "0" * 64
    svc = provider.ProviderService()

    check("run/omp-token resolves to principal omp",
          auth.principal_for(Handler("test-omp-token")) == "omp")

    status, obj = dispatch(svc, "omp")
    did = obj["dispatch_id"]
    check("omp can dispatch; recorded as caller omp",
          status == 202 and CACHE[did]["caller"] == "omp", obj)
    status, _ = svc.handle_post(f"/dispatch/{did}/steer", "omp",
                                {"text": "hold"})
    check("omp can steer", status == 201)
    status, _ = svc.handle_post(
        f"/dispatch/{did}/hitl/hitl-000000000000/answer", "omp",
        {"answer": "yes"})
    check("omp can answer HITL", status == 200)
    status, _ = svc.handle_post(f"/dispatch/{did}/replay", "omp", {})
    check("omp can replay", status == 200)

    seat = {"seat_id": "seat-x", "class": "session.event", "payload": {},
            "question": "q", "summary": "s"}
    for path in (f"/dispatch/{did}/claim", "/dispatch/claim-next",
                 f"/dispatch/{did}/release", f"/dispatch/{did}/events",
                 f"/dispatch/{did}/hitl", f"/dispatch/{did}/complete"):
        check(f"omp refused seat route {path.replace(did, '<id>')}",
              refused(svc, path, "omp", seat))
    for path in ("/sync/conflict", "/flow/pause", "/flow/resume"):
        check(f"omp refused operator route {path}",
              refused(svc, path, "omp",
                      {"dispatch_id": did, "detail": "x"}))

    status, obj = svc.handle_post(f"/dispatch/{did}/cancel", "omp", {})
    check("omp can cancel",
          status == 200 and CACHE[did]["status"] == "CANCELLED", obj)

    _, obj = dispatch(svc, "omp", tool_surface="kanbanos")
    check("kanbanos-session fulfilment rule applies to omp dispatches too",
          CACHE[obj["dispatch_id"]]["fulfilment"] == "kanbanos-session")

    scopes = {}
    svc._send_json = lambda code, body: scopes.update(body)
    svc._scopes()
    check("scopes lists omp with exactly the kanbanos client scope",
          scopes["principals"].get("omp")
          == scopes["principals"]["kanbanos"])

    (RUN / "omp-token").unlink()
    check("omp is revoked alone by removing its token file",
          auth.principal_for(Handler("test-omp-token")) is None
          and auth.principal_for(Handler("test-kanbanos-token"))
          == "kanbanos")

    failed = [n for n, ok in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
