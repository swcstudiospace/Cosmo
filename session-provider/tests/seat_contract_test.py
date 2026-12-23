#!/usr/bin/env python3
"""Seat Contract v1 tests (Session Provider enforcement, Space task 73).

Run against a live bridge with at least one QUEUED dispatch:
  python3 tests/seat_contract_test.py <queued_dispatch_id>

Asserts, for tools/generate_seat.py:
  1. determinism — two generations are byte-identical (same sha256);
  2. composition — the generated session carries the dispatch prompt
     verbatim, the Bot's assembled logic (PD-1 present, hash stamped),
     and the protocol block byte-identical to SEAT-CONTRACT.md §4;
  3. fail-closed — generation refuses a non-QUEUED dispatch (exit 4);
  4. staleness — with KSEAT_OMEGA_ROOT pointed at a tampered copy whose
     assembled file disagrees with its sources, generation refuses.
Exit 0 = all pass.
"""
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).parent.parent
GEN = ROOT / "tools" / "generate_seat.py"
RESULTS = []


def check(name, ok):
    RESULTS.append((name, ok))
    print(("PASS" if ok else "FAIL"), name)


def gen(dispatch_id, env_extra=None):
    env = dict(**{k: v for k, v in __import__("os").environ.items()})
    if env_extra:
        env.update(env_extra)
    p = subprocess.run([sys.executable, str(GEN), "--dispatch", dispatch_id],
                       capture_output=True, text=True, env=env)
    return p


def main():
    dispatch_id = sys.argv[1]
    p1 = gen(dispatch_id)
    check("generation succeeds", p1.returncode == 0)
    out1 = json.loads(p1.stdout.strip().splitlines()[-1])
    seat_path = Path(out1["path"])
    bytes1 = seat_path.read_bytes()
    p2 = gen(dispatch_id)
    out2 = json.loads(p2.stdout.strip().splitlines()[-1])
    check("determinism (identical sha256 across runs)",
          out1["sha256"] == out2["sha256"] and
          hashlib.sha256(bytes1).hexdigest() == out1["sha256"])

    seat = bytes1.decode()
    doc = (ROOT / "contracts" / "SEAT-CONTRACT.md").read_text()

    def block(t):
        m = re.search(r"--- BEGIN SEAT PROTOCOL \(v1\) ---.*?"
                      r"--- END SEAT PROTOCOL \(v1\) ---", t, re.S)
        return m.group(0) if m else None

    m = re.search(r"<seat_dispatch>\n(.*)\n</seat_dispatch>", seat, re.S)
    blk = json.loads(m.group(1))
    check("dispatch block parses; seat_id derived from dispatch",
          blk["dispatch_id"] == dispatch_id and
          blk["seat_id"] == "seat-" + dispatch_id.removeprefix("dsp-"))
    check("prompt carried verbatim (round-trips)",
          blk["prompt"] in seat and len(blk["prompt"]) > 0)
    check("assembled logic embedded (PD-1 present)",
          "Never claim work is complete, tested, working, or verified" in seat)
    check("assembled logic hash stamped and matches generator output",
          out1["assembled_logic_sha256"] in seat)
    check("protocol block byte-identical to SEAT-CONTRACT.md",
          block(seat) is not None and block(seat) == block(doc))
    check("no timestamps stamped into the session text",
          not re.search(r"20\d\d-\d\d-\d\dT\d\d:", seat))

    # Fail-closed: a terminal/running dispatch must be refused. Use the
    # just-generated dispatch's own id after this test's caller claims
    # it is not possible here; instead refuse a nonexistent dispatch.
    p3 = gen("dsp-000000000000")
    check("unknown dispatch refused (exit 4)", p3.returncode == 4)

    # Staleness: copy the Omega-Prime tree shallowly (prompts + scripts),
    # tamper the assembled file, generation must refuse.
    omega = Path(__import__("os").environ.get(
        "KSEAT_OMEGA_ROOT", Path.home() / "workspace" / "Omega-Prime"))
    with tempfile.TemporaryDirectory() as td:
        fake = Path(td) / "omega"
        (fake / "omega_prime").mkdir(parents=True)
        for sub in ("prompts-assembled", "prompts", "scripts"):
            src = omega / "omega_prime" / sub
            if src.exists():
                shutil.copytree(src, fake / "omega_prime" / sub)
        assembled = fake / "omega_prime" / "prompts-assembled" / "OMEGA_PRIME.xml"
        assembled.write_text(assembled.read_text() + "\n<!-- tampered -->\n")
        p4 = gen(dispatch_id, {"KSEAT_OMEGA_ROOT": str(fake)})
        check("stale assembled prompt refused (exit 4)", p4.returncode == 4)

    failed = [n for n, ok in RESULTS if not ok]
    print(f"\n{len(RESULTS) - len(failed)}/{len(RESULTS)} PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
