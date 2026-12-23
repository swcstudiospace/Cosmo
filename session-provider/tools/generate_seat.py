#!/usr/bin/env python3
"""Session generator for the Muse session provider — Seat Contract v1.

Generates a seat session's complete instruction set as a deterministic
function of exactly three inputs: the dispatch (verbatim), the Bot's
assembled logic (OMEGA_PRIME.xml, verbatim, assembly-checked), and the
fixed seat protocol block. There is no hand-written brief channel: this
generator is the only sanctioned way to seat a session.

Usage:
  generate_seat.py --dispatch <dispatch_id>
  generate_seat.py --next            (oldest QUEUED dispatch; peeks, never claims)

Output: <KBRIDGE_RUN_DIR or BASE/run>/seats/<dispatch_id>.seat.md, and a JSON line on stdout with
the dispatch_id, the seat_id the session must use, the path, and the
generated file's sha256 (the launcher records the hash; the launched
session's instructions must be exactly these bytes).

Refusals (fail-closed): assembled prompt stale (assemble --check != 0),
dispatch not found, dispatch not QUEUED, intent event missing.
"""
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from bridge_client import call  # noqa: E402

BASE = Path(os.environ.get(
    "KBRIDGE_HOME", Path.home() / "workspace" / "harness" / "kanbanos-bridge"))
# Q-1 (Wave 2, Session Provider into the Omega-Prime repo): the default
# assembled-logic input is the component's pinned vendored copy, whose
# sha256 is verified before generation (fail-closed). KSEAT_OMEGA_ROOT
# restores the pre-Wave-2 external-root behaviour, unchanged.
VENDORED = (Path(__file__).resolve().parent.parent / "contracts"
            / "assembled-logic" / "OMEGA_PRIME.xml")
VENDORED_SHA256 = \
    "fda648d172d08276fe4d28093063e946c6f4bb72341639581ad38382689baf7f"
_omega_root_env = os.environ.get("KSEAT_OMEGA_ROOT")
OMEGA_ROOT = Path(_omega_root_env) if _omega_root_env else None
ASSEMBLED = (OMEGA_ROOT / "omega_prime" / "prompts-assembled"
             / "OMEGA_PRIME.xml") if OMEGA_ROOT else VENDORED
ASSEMBLE_SH = (OMEGA_ROOT / "omega_prime" / "scripts"
               / "assemble-prompts.sh") if OMEGA_ROOT else None
# F-26: honour KBRIDGE_RUN_DIR like provider._complete and
# bridge_client claim-token paths do.
SEATS_DIR = Path(os.environ.get("KBRIDGE_RUN_DIR", str(BASE / "run"))) / "seats"

PROTOCOL = """--- BEGIN SEAT PROTOCOL (v1) ---
You are a generated seat of the Muse session provider. Your standing
logic is the Bot's assembled logic above; this protocol and the dispatch
below are your complete instructions. No other brief exists or will
arrive.

SURFACE — you may do exactly three kinds of thing:
1. CLAIM: work the bridge queue through tools/seat.py only
   (claim-next / claim / intent / events / hitl / wait-answer / steer /
   event / complete). You hold the seat principal; the bridge refuses
   every other principal's verbs to you, by construction.
2. EXECUTE: do the dispatch's work by executing Core work orders as
   host, through the programmed loop: the dispatch prompt enters
   Ultrathink uplift and Core dispatch exactly as given (never
   reworded, never diverted), and every command you run for the work
   goes through tools/host_exec.py, which is the only execution path.
   Follow the gsd-poteto host discipline: the Core runner is the single
   writer of its run records; you execute work orders, verify on the
   declared legs with real commands and exit codes, and close runs with
   evidenced verdicts. Subagent kickoffs inside a work order carry the
   work order's own goal + task + file pointers only.
3. POST EVENTS: report through the bridge (seat.py event) — session
   events and job stage changes. tool_call events are NOT yours to
   post: the execution path emits them itself (Wave 3). Never post a
   tool_call event manually.

CONDUCT:
- Claim your dispatch first; work only that dispatch.
- The dispatch block's prompt_xml is the bridge's XML-tagged restructuring of the prompt; the raw prompt inside it is verbatim and governs.
- If a genuine decision only the owner can make arises, raise it
  through seat.py hitl and wait for the relayed answer. Waiting is a
  state, not a stop: when the answer arrives, continue.
- Apply or refuse steering intents that arrive through the bridge;
  record which, as a session event.
- Complete the dispatch exactly once, with an honest summary: what was
  executed, the verification evidence (commands + exit codes), and what
  is unverified. No receipt, no completion claim (PD-1).
--- END SEAT PROTOCOL (v1) ---"""


def fail(reason, code=4):
    print(json.dumps({"ok": False, "reason": reason}))
    return code


def dispatch_record(dispatch_id):
    _, sync = call("GET", "/sync", role="seat")
    for d in sync["dispatches"]:
        if d["dispatch_id"] == dispatch_id:
            return d
    return None


def oldest_queued():
    # F-78: /sync order is priority-then-age and items may carry
    # no fulfilment field — re-sort by age (created_at, else
    # updated_at) and skip kanbanos-session dispatches (via the
    # sync fields when present, else their intent event), or a
    # kanbanos head permanently blocks --next.
    _, sync = call("GET", "/sync", role="seat")
    queued = [d for d in sync["dispatches"] if d["status"] == "QUEUED"]
    queued.sort(key=lambda d: d.get("created_at") or d.get("updated_at") or "")
    for d in queued:
        if d.get("fulfilment") == "kanbanos-session" \
                or d.get("tool_surface") == "kanbanos":
            continue
        if not d.get("fulfilment") and not d.get("tool_surface"):
            intent = intent_for(d["dispatch_id"])
            if intent and (intent.get("fulfilment") == "kanbanos-session"
                           or intent.get("tool_surface") == "kanbanos"):
                continue
        return d
    return None


def intent_for(dispatch_id):
    _, ev = call("GET", f"/dispatch/{dispatch_id}/events?limit=5", role="seat")
    for e in ev["events"]:
        if e["class"] == "dispatch.intent":
            return e["payload"]
    return None


def main(argv):
    dispatch_id = None
    if len(argv) == 3 and argv[1] == "--dispatch":
        dispatch_id = argv[2]
    elif len(argv) == 2 and argv[1] == "--next":
        rec = oldest_queued()
        if rec is None:
            return fail("queue-empty: no QUEUED dispatch")
        dispatch_id = rec["dispatch_id"]
    else:
        print(__doc__)
        return 2

    rec = dispatch_record(dispatch_id)
    if rec is None:
        return fail(f"dispatch not found: {dispatch_id}")
    if rec["status"] != "QUEUED":
        return fail(f"dispatch not QUEUED (status {rec['status']}); "
                    "generation seats only unclaimed work")
    intent = intent_for(dispatch_id)
    if intent is None:
        return fail(f"no dispatch.intent event for {dispatch_id}")
    if intent.get("fulfilment") == "kanbanos-session" \
            or intent.get("tool_surface") == "kanbanos":
        return fail("dispatch fulfilment=kanbanos-session: "
                    "no Muse seat is generated (SEAT-CONTRACT §8)")

    if OMEGA_ROOT is not None:
        # Fail-closed on a stale assembly: the sources win over the
        # assembled file, and a seat is never generated from logic
        # that has drifted.
        chk = subprocess.run(["bash", str(ASSEMBLE_SH), "--check"],
                             cwd=str(OMEGA_ROOT), capture_output=True,
                             text=True)
        if chk.returncode != 0:
            return fail("assembled prompt is stale (assemble-prompts.sh "
                        f"--check exit {chk.returncode}); regenerate it first")
        logic = ASSEMBLED.read_text()
    else:
        # Vendored default: fail-closed on any drift from the pinned
        # copy recorded in contracts/assembled-logic/PROVENANCE.md.
        logic = ASSEMBLED.read_text()
        if hashlib.sha256(logic.encode()).hexdigest() != VENDORED_SHA256:
            return fail("vendored assembled logic sha256 mismatch "
                        "(contracts/assembled-logic/PROVENANCE.md); "
                        "refusing to generate from drifted logic")
    logic_hash = hashlib.sha256(logic.encode()).hexdigest()

    seat_id = "seat-" + dispatch_id.removeprefix("dsp-")
    dispatch_block = {
        "dispatch_id": dispatch_id,
        "seat_id": seat_id,
        "correlation_id": intent.get("correlation_id", ""),
        "tier": intent.get("tier", rec.get("tier", "")),
        "reason": intent.get("reason", ""),
        "title": intent.get("title", ""),
        "board_ref": intent.get("board_ref", ""),
        "prompt": intent.get("prompt", ""),
        "prompt_xml": intent.get("prompt_xml", ""),
    }
    text = (
        "# GENERATED SEAT SESSION — Seat Contract v1\n"
        "# Produced by tools/generate_seat.py from exactly three inputs:\n"
        "# the dispatch (verbatim), the Bot's assembled logic (verbatim),\n"
        "# and the fixed seat protocol. No hand-written brief exists.\n"
        f"# dispatch_id: {dispatch_id}\n"
        f"# seat_id: {seat_id}\n"
        f"# assembled_logic: OMEGA_PRIME.xml sha256 {logic_hash}\n"
        "\n<bot_assembled_logic>\n"
        + logic +
        "\n</bot_assembled_logic>\n\n"
        + PROTOCOL +
        "\n\n<seat_dispatch>\n"
        # F-8: escape EVERY '<' as the JSON unicode escape <, so
        # no casing/whitespace/entity variant of a closing tag in
        # the prompt can terminate the textual seat_dispatch block;
        # the parsed JSON value is unchanged.
        + json.dumps(dispatch_block, indent=1, ensure_ascii=False)
        .replace("<", "\\u003c") +
        "\n</seat_dispatch>\n"
    )
    # F-62: refuse a symlinked seats dir; create seat file
    # O_EXCL|O_NOFOLLOW at 0o600 (never follow a planted symlink,
    # never leak the prompt world-readable).
    if SEATS_DIR.is_symlink():
        return fail("seats dir is a symlink; refusing to write")
    SEATS_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    if SEATS_DIR.is_symlink() or not SEATS_DIR.is_dir():
        return fail("seats dir is not a real directory; refusing to write")
    out_path = SEATS_DIR / f"{dispatch_id}.seat.md"
    _flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    try:
        _fd = os.open(out_path, _flags, 0o600)
    except FileExistsError:
        # F-77: deterministic regeneration — an existing regular
        # file (never a symlink) with byte-identical content is
        # success, so a launcher retry reproduces the same seat;
        # differing content still fails closed.
        if out_path.is_symlink():
            return fail(f"seat file already exists (possible symlink plant): {out_path}")
        try:
            _efd = os.open(out_path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
            try:
                _existing = os.read(_efd, len(text.encode()) + 1)
            finally:
                os.close(_efd)
        except OSError:
            return fail(f"seat file already exists (possible symlink plant): {out_path}")
        if _existing != text.encode():
            return fail(f"seat file already exists with different content: {out_path}")
        digest = hashlib.sha256(text.encode()).hexdigest()
        print(json.dumps({"ok": True, "dispatch_id": dispatch_id,
                          "seat_id": seat_id, "path": str(out_path),
                          "sha256": digest, "bytes": len(text.encode()),
                          "assembled_logic_sha256": logic_hash}))
        return 0
    try:
        os.write(_fd, text.encode())
    finally:
        os.close(_fd)
    digest = hashlib.sha256(text.encode()).hexdigest()
    print(json.dumps({"ok": True, "dispatch_id": dispatch_id,
                      "seat_id": seat_id, "path": str(out_path),
                      "sha256": digest, "bytes": len(text.encode()),
                      "assembled_logic_sha256": logic_hash}))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
