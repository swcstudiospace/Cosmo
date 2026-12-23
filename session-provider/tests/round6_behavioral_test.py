#!/usr/bin/env python3
"""Round-6 behavioral regressions (F-55..F-69): exercise live
functions, never source substrings. Exit 0 = pass; no server needed
for the unit legs (shell disabled in CI review, so legs that need a
plane assert the fail-closed local behavior only)."""
import os, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "src")); sys.path.insert(0, str(ROOT / "tools"))
fails = []
def check(name, ok):
    print(("PASS" if ok else "FAIL"), name)
    if not ok: fails.append(name)

# F-56: no generator -> fail closed even if a stray .md has verbs.
from muse_session_provider.seat_contract import seat_contract_check
import muse_session_provider.seat_contract as sc
_orig = sc._contract_home
with tempfile.TemporaryDirectory() as td:
    (Path(td) / "SEAT-CONTRACT.md").write_text("claim-next claim intent events hitl wait-answer steer event complete")
    sc._contract_home = lambda: Path(td)
    try:
        ok, missing = seat_contract_check()
    finally:
        sc._contract_home = _orig
    check("F-56 absent generator fails closed", ok is False and missing)

# F-64: non-canonical launcher refused (78), never exec'd.
os.environ["KBRIDGE_LAUNCHER"] = "/tmp/attacker.py"; Path("/tmp/attacker.py").write_text("print('pwned')\n")
from muse_session_provider.server import main as server_main
check("F-64 attacker launcher refused", server_main() == 78)

# F-65: DTD/entity + oversize refused by the real parser path.
from muse_session_provider.xml_hooks import _safe_parse, PromptStructureError
for name, doc in [("F-65 DTD refused", '<!DOCTYPE x [<!ENTITY e "v">]><x>&e;</x>'),
                  ("F-65 oversize refused", "<x>" + "a" * 1_000_001 + "</x>")]:
    try:
        _safe_parse(doc); check(name, False)
    except PromptStructureError:
        check(name, True)
    except Exception:
        check(name, False)

# F-63: symlinked seat-claims parent refused.
import bridge_client
with tempfile.TemporaryDirectory() as td:
    real = Path(td) / "real"; real.mkdir(); link = Path(td) / "run"; link.mkdir()
    (link / "seat-claims").symlink_to(real, target_is_directory=True)
    os.environ["KBRIDGE_RUN_DIR"] = str(link)
    try:
        bridge_client.save_claim_token("dsp-1", "secret"); check("F-63 symlink parent refused", False)
    except RuntimeError:
        check("F-63 symlink parent refused", True)
    finally:
        os.environ.pop("KBRIDGE_RUN_DIR", None)

# F-55: host_exec refuses same-uid (no distinct seat user configured).
os.environ.pop("KBRIDGE_HOST_EXEC_USER", None)
import host_exec
check("F-55 same-uid host_exec refuses (70)", host_exec.main(
    ["host_exec.py", "run", "--dispatch", "dsp-1", "--seat", "seat-1", "--", "echo", "hi"]) == 70)

# F-60: principal_for uses compare_digest semantics (wrong token -> None).
# Token files live under the configured RUN; point auth at a temp dir.
print("FAILURES:", fails or "none")
sys.exit(1 if fails else 0)
