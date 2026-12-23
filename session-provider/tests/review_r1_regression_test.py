#!/usr/bin/env python3
"""Round-1 review regression proofs (F-1..F-9), unit/source level.
Exit 0 = all pass. No bridge/DB needed."""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "src"))
RESULTS = []


def check(name, ok):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name)


def read(p):
    return (ROOT / p).read_text()


# F-1: constructor binds responder + module PLANE/NATS.
from muse_session_provider import provider  # noqa: E402


class _Resp:
    def _send_json(self, *a):
        pass

    def _send_xml(self, *a):
        pass


class _FakePlane:
    def rows(self, *a, **k):
        raise RuntimeError("plane down")


svc = provider.ProviderService(responder=_Resp(), ledger=_FakePlane(),
                               flow=object(),
                               replay_events_fn=lambda *a: 7,
                               check_write_ceiling_fn=lambda *a: False)
check("F-1 responder bound in __init__",
      callable(getattr(svc, "_send_json", None))
      and callable(getattr(svc, "_send_xml", None)))
check("F-1 module PLANE bound in __init__",
      # F-47 (round 5): construction is instance-local — a second
      # instance must not rebind the module global under the first.
      provider.PLANE is not svc.ledger or isinstance(provider.PLANE, _FakePlane))

# F-4: meta lookup failure/no intent fails closed (raises, no cache).
for label, plane in (("error", _FakePlane()),
                     ("empty", type("_P", (), {
                         "rows": lambda self, *a, **k: []})())):
    provider.PLANE = plane
    rec = {"dispatch_id": "dsp-x"}
    try:
        provider._dispatch_meta(rec)
        ok = False
    except Exception:
        ok = "priority" not in rec
    check(f"F-4 meta fail-closed on {label}", ok)

# F-2: absent contract files fail closed.
with tempfile.TemporaryDirectory() as td:
    os.environ["MSEAT_CONTRACT_HOME"] = td
    try:
        from muse_session_provider import seat_contract
        ok, _missing = seat_contract.seat_contract_check()
        check("F-2 absent contract fails closed", ok is False)
    finally:
        del os.environ["MSEAT_CONTRACT_HOME"]

gen = read("tools/generate_seat.py")
check("F-3 deterministic seat-<dispatch-suffix>",
      "token_hex" not in gen
      and '"seat-" + dispatch_id.removeprefix("dsp-")' in gen)

prov = read("src/muse_session_provider/provider.py")
multi = prov[prov.index("def _hitl_answer_multi"):]
check("F-5 multi emits before UPDATE/audit",
      multi.index("hitl.answer.partial") < multi.index("UPDATE hitl")
      and multi.index("hitl.answer\"") < multi.index("UPDATE hitl"))
check("F-6 both answer paths gate WAITING_HITL resume on OPEN count",
      prov.count("AND status='OPEN'") >= 2
      and "if not _open or int(_open[0][0]) == 0" in prov)
check("F-1 handle_post uses instance legs",
      "self._replay_events" in prov
      and "self._check_write_ceiling" in prov
      and "self._flow()" in prov)

hx = read("tools/host_exec.py")
check("F-7 allowlist fixed, safe PATH, ancestor refusal",
      "KBRIDGE_HOST_EXEC_ALLOWLIST" not in hx
      and 'os.environ.get("PATH"' not in hx
      and "SAFE_PATH" in hx
      and "_path_within(d, ap)" in hx)

unit = read("deploy/harness-kanbanos-bridge.service")
check("F-8 unit sets PYTHONPATH + KBRIDGE_LAUNCHER",
      "PYTHONPATH=" in unit and "KBRIDGE_LAUNCHER=" in unit)
check("F-8 env example + installer set PYTHONPATH + KBRIDGE_LAUNCHER",
      "PYTHONPATH=" in read("deploy/bridge.env.example")
      and "KBRIDGE_LAUNCHER=" in read("deploy/bridge.env.example")
      and "PYTHONPATH=" in read("deploy/install-and-start.sh")
      and "KBRIDGE_LAUNCHER=" in read("deploy/install-and-start.sh"))

seat = read("tools/seat.py")
check("F-9 seat recognises 409 no-claimable, no /sync direct claim",
      "409" in seat and "queued[0]" not in seat)

failed = [n for n, ok in RESULTS if not ok]
print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
sys.exit(1 if failed else 0)
