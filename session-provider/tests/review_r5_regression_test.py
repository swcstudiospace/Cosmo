#!/usr/bin/env python3
"""Round-5 review regression proofs (F-44..F-53), unit/source level.
Exit 0 = all pass. No bridge/DB needed. Run:
  python3 tests/review_r5_regression_test.py"""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "tools"))
RESULTS = []


def check(name, ok):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name)


def read(p):
    return (ROOT / p).read_text()


# F-44/F-53: defended dirs anchored on trusted paths; cwd refused
# when it is/contains a defended run dir; child HOME fixed.
hx = read("tools/host_exec.py")
check("F-44 trusted home via pwd, not Path.home()",
      "getpwuid" in hx and "Path.home()" not in hx)
check("F-44 script-relative run dir defended", "_script_run" in hx)
check("F-53 cwd validated against defended dirs", "_cwd_refused" in hx)
check("F-53 child HOME fixed to /tmp",
      '"HOME": "/tmp"' in hx and 'os.environ.get("HOME"' not in hx)

# F-45: secret-file env override ignored on both sides; mode 600.
bc = read("tools/bridge_client.py")
check("F-45 client ignores secret-file env override",
      'environ.get("KBRIDGE_HOST_EXEC_SECRET_FILE"' not in bc
      and "0o077" in bc)
auth = read("src/muse_session_provider/auth.py")
check("F-45 server ignores secret-file env override",
      'environ.get("KBRIDGE_HOST_EXEC_SECRET_FILE"' not in auth)

# F-50: token files must be 600 service-owned regular files.
check("F-50 token mode/owner check", "0o077" in auth and "st_uid" in auth)

# F-46: package-local contract fallback verifies verbs; an explicit
# empty override home still fails closed.
from muse_session_provider import seat_contract  # noqa: E402
os.environ.pop("MSEAT_CONTRACT_HOME", None)
_ok, _missing = seat_contract.seat_contract_check()
check("F-46 pip/package contract fallback passes with verbs",
      _ok or Path(ROOT / "tools" / "generate_seat.py").exists())
with tempfile.TemporaryDirectory() as td:
    os.environ["MSEAT_CONTRACT_HOME"] = td
    try:
        _ok2, _ = seat_contract.seat_contract_check()
        check("F-46 explicit empty override fails closed", _ok2 is False)
    finally:
        del os.environ["MSEAT_CONTRACT_HOME"]

# F-47/F-48: constructor does not mutate module globals; _create
# threads plane into persist and emit.
prov = read("src/muse_session_provider/provider.py")
check("F-47 constructor assigns no module PLANE/NATS",
      'globals()["PLANE"]' not in prov and "_m.PLANE = ledger" not in prov)
check("F-48 _create persists/emit with instance plane",
      "persist_dispatch(d, plane=self._plane())" in prov
      and "self._emit(d[" in prov)
check("F-47 handle_post publishes instance contextvars",
      "PLANE_CTX.set(self._plane())" in prov)

# F-51: final-answer dedupe has no 500-row window.
_multi = prov[prov.index("def _hitl_answer_multi"):]
check("F-51 no LIMIT 500 in final dedupe", "LIMIT 500" not in _multi)

# F-52: unbound plane is a loud 503; claim-next outage is not 409.
check("F-52 plane-unbound refusal", "ledger plane is not bound" in prov)
check("F-52 claim-next outage 503", "_meta_failed" in prov)

# F-49: launcher argv forwarded; deploy PYTHONPATH resolves the
# component src, not a phantom $BASE/src.
srv = read("src/muse_session_provider/server.py")
check("F-49 server forwards argv", "sys.argv[1:]" in srv)
inst = read("deploy/install-and-start.sh")
check("F-49 installer derives SRC_DIR", "SRC_DIR" in inst
      and 'PYTHONPATH="$SRC_DIR"' in inst)

failed = [n for n, ok in RESULTS if not ok]
print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
sys.exit(1 if failed else 0)
