#!/usr/bin/env python3
"""Integration proofs for the bridge XML streaming hooks (2026-12-22).

Runs against the bridge named by KBRIDGE_URL (default the live
bridge; the pre-deploy proof points it at a scratch instance):

  (a) a dispatched prompt reaches the seat as an XML structure —
      the intent event's prompt_xml parses with a real XML parser
      and its <raw> is byte-identical to the submitted prompt; the
      generated seat session carries the same prompt_xml;
  (b) a seat's session.event streams back carrying the bridge's
      `xml` envelope, which parses and types the payload's values;
      steering and HITL answers ride the same hook (text_xml /
      answer_xml, raw verbatim);
  (c) fail-closed: a prompt containing an XML-1.0-illegal character
      is refused at the hook and creates no dispatch; an illegal
      steering text appends no event; an illegal HITL answer is
      refused and the question stays OPEN until a clean answer lands.

Exit 0 = all pass. Token values are never printed.
"""
import json
import os
import subprocess
import sys
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from bridge_client import call  # noqa: E402

RESULTS = []
SEAT_ID = "seat-xml-test"


def check(name, ok, evidence=""):
    RESULTS.append((name, bool(ok)))
    print(("PASS" if ok else "FAIL"), name,
          ("— " + str(evidence)[:200]) if evidence else "")
    return bool(ok)


def dispatch(prompt, title="xml-streaming-test"):
    return call("POST", "/dispatch", role="kanbanos", body={
        "contract_version": "1.0.0", "plugin_id": "muse-session-provider",
        "correlation_id": "corr-" + uuid.uuid4().hex[:12],
        "idempotency_key": "idem-" + uuid.uuid4().hex[:12],
        "tool": "session.dispatch",
        "arguments": {"prompt": prompt, "tier": "ember", "title": title}})


def events(dispatch_id):
    _, obj = call("GET", f"/dispatch/{dispatch_id}/events?limit=500",
                  role="seat")
    return obj["events"]


PROMPT_A = ("Restructure <this> & that — line one\n"
            "line two with ]]> inside and a <tag attr=\"v\"> & symbols ✓\n"
            "third line: do the thing")


def main():
    # (a) inbound hook on the dispatch prompt -------------------------
    s, d = dispatch(PROMPT_A)
    if not check("(a) dispatch accepted", s == 202, json.dumps(d)[:160]):
        return finish()
    did = d["dispatch_id"]
    evs = events(did)
    intent = next(e for e in evs if e["class"] == "dispatch.intent")
    check("(a) intent prose field unchanged (contract 1.x)",
          intent["payload"]["prompt"] == PROMPT_A)
    pxml = intent["payload"].get("prompt_xml", "")
    try:
        root = ET.fromstring(pxml)
        parsed = True
    except ET.ParseError:
        parsed = False
    check("(a) prompt_xml parses with a real XML parser", parsed)
    if parsed:
        check("(a) root carries kind + dispatch metadata as attributes",
              root.tag == "prompt" and root.get("kind") == "dispatch"
              and root.get("dispatch_id") == did
              and root.get("tier") == "ember")
        check("(a) <raw> is byte-identical to the submitted prompt",
              root.find("raw").text == PROMPT_A)
        check("(a) intent/constraints/acceptance sections present",
              root.find("intent") is not None
              and len(root.find("constraints")) >= 3
              and len(root.find("acceptance")) >= 2)

    gen = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "generate_seat.py"),
         "--dispatch", did], capture_output=True, text=True,
        env=dict(os.environ))
    ok = gen.returncode == 0
    seat_xml = ""
    if ok:
        out = json.loads(gen.stdout.strip().splitlines()[-1])
        seat_text = Path(out["path"]).read_text()
        try:
            block = json.loads(seat_text.split("<seat_dispatch>", 1)[1]
                               .split("</seat_dispatch>", 1)[0])
            seat_xml = block.get("prompt_xml", "")
        except (IndexError, ValueError):
            seat_xml = ""
    check("(a) generated seat session carries prompt_xml as its content",
          ok and seat_xml == pxml and seat_xml != "",
          (gen.stdout or gen.stderr)[:160])

    # (b) outbound envelope + the other prompt entry points -----------
    s, c = call("POST", f"/dispatch/{did}/claim", role="seat",
                body={"seat_id": SEAT_ID})
    check("(b) seat claims the dispatch", s == 200, json.dumps(c)[:120])
    probe = {"note": "xml envelope probe ✓", "count": 3, "ok": True,
             "nested": {"a": [1, "two", None]}}
    s, _r = call("POST", f"/dispatch/{did}/events", role="seat",
                 body={"seat_id": SEAT_ID, "class": "session.event",
                       "payload": probe})
    check("(b) seat posts session.event", s == 201)
    evs = events(did)
    sev = next(e for e in evs if e["class"] == "session.event")
    try:
        eroot = ET.fromstring(sev["payload"].get("xml", ""))
        eparsed = True
    except ET.ParseError:
        eparsed = False
    check("(b) streamed payload carries a parsing `xml` envelope", eparsed)
    if eparsed:
        fields = {f.get("name"): f for f in eroot.findall("field")}
        check("(b) envelope root matches the event (class/seq/author)",
              eroot.tag == "event"
              and eroot.get("class") == "session.event"
              and eroot.get("seq") == str(sev["seq"])
              and eroot.get("author") == SEAT_ID)
        check("(b) envelope types the prose + values mechanically",
              fields["note"].text == "xml envelope probe ✓"
              and fields["count"].text == "3"
              and fields["ok"].text == "true"
              and fields["nested"].get("type") == "object")

    steer_text = "Follow up: check the <second> phase & report back"
    s, _r = call("POST", f"/dispatch/{did}/steer", role="operator",
                 body={"text": steer_text})
    check("(b) operator steers the session", s == 201)
    evs = events(did)
    stev = next(e for e in evs if e["class"] == "steering.intent")
    try:
        sroot = ET.fromstring(stev["payload"].get("text_xml", ""))
        check("(b) steering prompt restructured (text_xml, raw verbatim)",
              sroot.get("kind") == "steering"
              and sroot.find("raw").text == steer_text)
    except ET.ParseError:
        check("(b) steering prompt restructured (text_xml, raw verbatim)",
              False, "text_xml did not parse")

    question = "Proceed with phase <two>?"
    s, h = call("POST", f"/dispatch/{did}/hitl", role="seat",
                body={"seat_id": SEAT_ID, "question": question})
    hitl_id = h.get("hitl_id", "")
    check("(b) seat raises a HITL question", s == 201 and bool(hitl_id),
          json.dumps(h)[:160])
    answer = "Yes — proceed & don't stop"
    s, _r = call("POST", f"/dispatch/{did}/hitl/{hitl_id}/answer",
                 role="operator", body={"answer": answer})
    check("(b) operator answers", s == 200)
    evs = events(did)
    aev = next(e for e in evs if e["class"] == "hitl.answer")
    try:
        aroot = ET.fromstring(aev["payload"].get("answer_xml", ""))
        check("(b) HITL answer restructured (answer_xml, raw + question)",
              aroot.get("kind") == "hitl-answer"
              and aroot.find("raw").text == answer
              and aroot.find("meta/question").text == question)
    except ET.ParseError:
        check("(b) HITL answer restructured (answer_xml, raw + question)",
              False, "answer_xml did not parse")

    # (c) fail-closed at the hook --------------------------------------
    _, sync_before = call("GET", "/sync", role="operator")
    n_before = len(sync_before["dispatches"])
    s, bad = dispatch("bad \x00 prompt")
    check("(c) XML-illegal prompt refused at the hook (no 202)",
          s == 400 and bad.get("error_code") == "UPSTREAM_ERROR"
          and "XML structuring hook" in bad.get("detail", ""),
          json.dumps(bad)[:200])
    _, sync_after = call("GET", "/sync", role="operator")
    check("(c) the refusal created no dispatch",
          len(sync_after["dispatches"]) == n_before)

    n_evs = len(events(did))
    s, bad = call("POST", f"/dispatch/{did}/steer", role="operator",
                  body={"text": "bad \x0b steer"})
    check("(c) XML-illegal steering refused at the hook",
          s == 400 and "XML structuring hook" in bad.get("detail", ""),
          json.dumps(bad)[:160])
    check("(c) the refused steer appended no event",
          len(events(did)) == n_evs)

    s, h2 = call("POST", f"/dispatch/{did}/hitl", role="seat",
                 body={"seat_id": SEAT_ID, "question": "Second question?"})
    hitl2 = h2.get("hitl_id", "")
    s, bad = call("POST", f"/dispatch/{did}/hitl/{hitl2}/answer",
                  role="operator", body={"answer": "bad \x00 answer"})
    check("(c) XML-illegal HITL answer refused at the hook",
          s == 400 and "XML structuring hook" in bad.get("detail", ""),
          json.dumps(bad)[:160])
    s, rec = call("GET", f"/dispatch/{did}", role="kanbanos")
    open_ids = [o["hitl_id"] for o in rec.get("open_hitl", [])]
    check("(c) the refused answer left the question OPEN",
          hitl2 in open_ids, f"open={open_ids}")
    s, _r = call("POST", f"/dispatch/{did}/hitl/{hitl2}/answer",
                 role="operator", body={"answer": "clean answer"})
    check("(c) a clean answer then lands on the same question", s == 200)

    s, _r = call("POST", f"/dispatch/{did}/complete", role="seat",
                 body={"seat_id": SEAT_ID, "outcome": "completed",
                       "summary": "xml streaming integration test complete"})
    s, rec = call("GET", f"/dispatch/{did}", role="kanbanos")
    check("test dispatch completed cleanly",
          s == 200 and rec["status"] == "COMPLETED",
          f"status={rec.get('status')}")
    return finish()


def finish():
    failed = [n for n, ok in RESULTS if not ok]
    print(json.dumps({"passed": len(RESULTS) - len(failed),
                      "total": len(RESULTS),
                      "all_pass": not failed}))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
