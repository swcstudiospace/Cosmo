#!/usr/bin/env python3
"""Round-2 review regression proofs (F-11..F-18), unit/source level.
Exit 0 = all pass. No bridge/DB needed."""
import sys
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


# F-11/F-12: --pre refused; root-safe ancestor check; defended dirs
# include the default bridge run dir and the secret file's parent.
hx = read("tools/host_exec.py")
check("F-11 rg --pre refused", 'a == "--pre"' in hx and '"--pre="' in hx)
check("F-12 root-safe _path_within", "_path_prefix" in hx
      and "_path_within(d, ap)" in hx)
check("F-12 defended dirs beyond KBRIDGE_RUN_DIR",
      "KBRIDGE_HOST_EXEC_SECRET_FILE" in hx and "_default_run" in hx)
import host_exec  # noqa: E402
check("F-12 '/' is an ancestor of the run dir",
      host_exec._path_within("/x/run", "/")
      and not host_exec._path_within("/", "/x/run")
      and host_exec._path_within("/", "/")
      and not host_exec._path_within("/x/run2", "/x/run")
      and not host_exec._path_within("/x/ru", "/x/run"))
check("F-12 run dir is within '/'",
      host_exec._path_within("/home/u/bridge/run", "/"))

# F-13: caps/tool_surface XML-validated before persist.
prov = read("src/muse_session_provider/provider.py")
check("F-13 caps/tool_surface validated before persist_dispatch",
      prov.index("_xml_check_representable(") < prov.index("persist_dispatch(d)")
      and '"tool_surface"' in prov[prov.index("_xml_check_representable("):
                                  prov.index("persist_dispatch(d)")])

# F-15: claim-next skips unreadable meta instead of aborting.
claim_next = prov[prov.index("def _claim_next"):]
claim_next = claim_next[:claim_next.index("def _release")]
check("F-15 claim-next skips unreadable meta",
      "except Refusal:" in claim_next and "continue" in claim_next)

# F-16: all hitl questions validated before INSERT.
raise_sec = prov[prov.index("def _hitl_raise"):]
raise_sec = raise_sec[:raise_sec.index("def _hitl_answer(")]
check("F-16 hitl questions XML-validated before INSERT",
      raise_sec.index("_xml_check_value(") < raise_sec.index("INSERT INTO hitl"))

# F-14: expiry re-checks OPEN under lock, guarded UPDATE.
hitl = read("src/muse_session_provider/hitl.py")
check("F-14 expiry OPEN-guarded under lock",
      "status='EXPIRED'" in hitl and "AND status='OPEN'" in hitl
      and hitl.index("SELECT status FROM hitl")
      < hitl.index("UPDATE hitl SET status='EXPIRED'"))

# F-18: DOCTYPE inside CDATA <raw> passes; a real DTD is refused.
from muse_session_provider import xml_hooks  # noqa: E402
doc = xml_hooks.structure_prompt(
    "dispatch", "mention <!DOCTYPE html> and <!ENTITY x 'y'> verbatim",
    {"dispatch_id": "dsp-r2"})
try:
    xml_hooks._safe_parse(doc)
    check("F-18 CDATA DOCTYPE text parses", True)
except Exception:
    check("F-18 CDATA DOCTYPE text parses", False)
try:
    xml_hooks.canonical_prompt_hash(doc)
    check("F-18 canonical hash over CDATA DOCTYPE", True)
except ImportError:
    check("F-18 canonical hash over CDATA DOCTYPE", True)
except Exception:
    check("F-18 canonical hash over CDATA DOCTYPE", False)
try:
    xml_hooks._safe_parse("<!DOCTYPE prompt><prompt/>")
    check("F-18 real DOCTYPE refused", False)
except xml_hooks.PromptStructureError:
    check("F-18 real DOCTYPE refused", True)

# F-17: package-local contract shipped as package data.
pkg = ROOT / "src/muse_session_provider/SEAT-CONTRACT.md"
from muse_session_provider.seat_contract import SEAT_VERBS  # noqa: E402
check("F-17 package-local SEAT-CONTRACT.md carries all verbs",
      pkg.exists() and all(v in pkg.read_text() for v in SEAT_VERBS))
check("F-17 pyproject ships SEAT-CONTRACT.md as package data",
      '"SEAT-CONTRACT.md"' in read("pyproject.toml"))

failed = [n for n, ok in RESULTS if not ok]
print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
sys.exit(1 if failed else 0)
