#!/usr/bin/env python3
"""Round-3 review regression proofs (F-20..F-31). Exit 0 = all pass.
No bridge/DB needed. Not run in the fixing session (shell disabled);
run: python3 tests/review_r3_regression_test.py"""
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


prov = read("src/muse_session_provider/provider.py")

# F-20: dispatch_id escaped in _dispatch_fulfilment; load_cache
# refuses malformed ids.
ful = prov[prov.index("def _dispatch_fulfilment"):]
ful = ful[:ful.index("def in_flight_count")]
check("F-20 fulfilment escapes dispatch_id",
      "sql_escape(d[\"dispatch_id\"])" in ful)
check("F-20 load_cache validates IDs",
      "ID_RE.match" in read("src/muse_session_provider/store.py"))

# F-21: instance legs, not module globals, on provider/scopes/meta.
check("F-21 _provider uses self._link()",
      "self._link().endpoint()" in prov)
check("F-21 _scopes uses self._plane()",
      "self._plane().rows(" in prov[prov.index("def _scopes"):prov.index("def _provider")])
check("F-21 helpers take plane=",
      "def _dispatch_meta(d, plane=None)" in prov
      and "def session_context(dispatch_id, plane=None)" in prov
      and "plane=self._plane()" in prov)

# F-22: seat.claimed emitted before the CLAIMED transition; a
# failed emit leaves the record QUEUED and retryable.
from muse_session_provider import provider  # noqa: E402
_issue = prov[prov.index("def _issue_claim"):]
_issue = _issue[:_issue.index("def session_context")]
check("F-22 seat.claimed before transition",
      _issue.index("emit_event") < _issue.index("transition("))
_orig_emit = provider.emit_event


def _boom(*a, **k):
    raise RuntimeError("emit down")


provider.emit_event = _boom
_rec = {"dispatch_id": "dsp-r3", "status": "QUEUED", "version": 1}
try:
    provider._issue_claim(_rec, "seat-1")
    _ok = False
except RuntimeError:
    _ok = _rec["status"] == "QUEUED" and not _rec.get("claimed_by")
finally:
    provider.emit_event = _orig_emit
check("F-22 failed seat.claimed leaves dispatch QUEUED", _ok)

# F-23: envelopes pre-validated + dedupe before any partial emit.
_multi = prov[prov.index("def _hitl_answer_multi"):]
_multi = _multi[:_multi.index("def _complete")]
check("F-23 envelopes validated before first emit",
      _multi.index("xml_event_envelope") < _multi.index("emit_event("))
check("F-23 partials deduped on retry", "_seen" in _multi)

# F-30 (part): transition emits before persist and rolls back.
_tr = prov[prov.index("def transition"):]
_tr = _tr[:_tr.index("class ProviderService")]
check("F-30 transition emits before persist, rolls back",
      _tr.index("emit_event") < _tr.index("persist_dispatch")
      and "d.clear()" in _tr)
_store = read("src/muse_session_provider/store.py")
check("F-30 persist INSERTs before DELETE",
      _store.index("dispatch_to_row(d)") < _store.index("DELETE FROM dispatches"))
check("F-30 load_cache keeps highest version",
      "highest version" in _store)

# F-24/F-25: O_EXCL tmp; token_for honours KBRIDGE_RUN_DIR.
bc = read("tools/bridge_client.py")
check("F-24 save_claim_token uses O_EXCL",
      "O_EXCL" in bc and "O_TRUNC" not in bc)
import bridge_client  # noqa: E402
with tempfile.TemporaryDirectory() as td:
    os.environ["KBRIDGE_RUN_DIR"] = td
    try:
        Path(td, "bridge-token").write_text("tok123\n")
        check("F-25 token_for uses KBRIDGE_RUN_DIR",
              bridge_client.token_for("kanbanos") == "tok123")
        _p = bridge_client.claim_token_path("dsp-r3")
        _p.parent.mkdir(parents=True, exist_ok=True)
        _victim = Path(td, "victim")
        _victim.write_text("safe")
        _tmp = _p.with_name(_p.name + f".tmp{os.getpid()}")
        _tmp.symlink_to(_victim)
        try:
            bridge_client.save_claim_token("dsp-r3", "secret")
            _ok = False
        except FileExistsError:
            _ok = _victim.read_text() == "safe"
        check("F-24 planted tmp symlink fails, target intact", _ok)
    finally:
        del os.environ["KBRIDGE_RUN_DIR"]

# F-26: generated seats honour KBRIDGE_RUN_DIR.
check("F-26 SEATS_DIR honours KBRIDGE_RUN_DIR",
      "KBRIDGE_RUN_DIR" in read("tools/generate_seat.py")
      and 'BASE / "run" / "seats"' not in read("tools/generate_seat.py"))

# F-27: CRLF/CR prompts survive structure_prompt byte-identically.
from muse_session_provider import xml_hooks  # noqa: E402
_raw = "line1\r\nline2\rline3\n"
_doc = xml_hooks.structure_prompt("dispatch", _raw, {"dispatch_id": "dsp-r3"})
check("F-27 CRLF prompt parse-back identical",
      xml_hooks._safe_parse(_doc).find("raw").text == _raw)

# F-28: markup-aware DTD scan (desync trick refused, CDATA text ok).
try:
    xml_hooks._safe_parse(
        '<!-- <![CDATA[ --><!DOCTYPE r><r><![CDATA[x]]></r>')
    check("F-28 desync-hidden DOCTYPE refused", False)
except xml_hooks.PromptStructureError:
    check("F-28 desync-hidden DOCTYPE refused", True)
try:
    xml_hooks._safe_parse("<r><![CDATA[<!DOCTYPE html>]]></r>")
    check("F-28 CDATA DOCTYPE text parses", True)
except Exception:
    check("F-28 CDATA DOCTYPE text parses", False)

# F-29: finished-event failure returns the command's exit code.
_hx = read("tools/host_exec.py")
_seg = _hx[_hx.index("WARNING finished event failed"):]
check("F-29 finished-event failure returns rc", "return rc" in _seg[:300])

# F-31: absent generator fails closed even with contract present.
from muse_session_provider import seat_contract  # noqa: E402
with tempfile.TemporaryDirectory() as td:
    Path(td, "contracts").mkdir()
    Path(td, "contracts", "SEAT-CONTRACT.md").write_text(
        " ".join(seat_contract.SEAT_VERBS))
    os.environ["MSEAT_CONTRACT_HOME"] = td
    try:
        _ok, _missing = seat_contract.seat_contract_check()
        check("F-31 missing generator fails closed",
              _ok is False and "generate_seat.py" in _missing)
    finally:
        del os.environ["MSEAT_CONTRACT_HOME"]

failed = [n for n, ok in RESULTS if not ok]
print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
sys.exit(1 if failed else 0)
