"""The generated model seat: a Muse session seated as the loop's model.

Seat Contract discipline (harness bridge, SEAT-CONTRACT.md §1): a
seat session is **generated, never briefed**. This module renders a
model seat's complete instructions as a deterministic function of
its inputs (seat id, bridge paths, run bounds) — no timestamps, no
free-hand additions. A launcher spawns a Muse session with the
rendered text as its complete instructions; the session fulfils
``model-turn`` dispatches created by
:class:`~omega_prime.providers.claude_session.ClaudeSessionModel`
and returns one assistant message per dispatch.

The seat is a model, not a worker: it never executes the tools it
chooses. Execution stays with the Omega Prime loop through its own
registry and gates; the seat only decides the next assistant
message, exactly as a wire provider's completion would.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from omega_prime.providers.claude_session import (
    DEFAULT_BRIDGE_HOME,
    MODEL_TURN_CAPABILITY,
    RESPONSE_KIND,
)

PROTOCOL_VERSION = "1"

# The fixed protocol block. Identical for every model seat; only the
# seat header above it (seat id, paths, bounds) varies, and that is
# a deterministic function of the render inputs.
MODEL_SEAT_PROTOCOL = """\
--- BEGIN MODEL SEAT PROTOCOL (v1) ---
You are a generated model seat of the Muse session provider. You
are the model for the Omega Prime agent loop: each dispatch you
claim is ONE model turn of a running loop. Your complete
instructions are this file. No other brief exists or will arrive.

SURFACE — you work the bridge queue through the bridge's own tools
only (tools/seat.py under the bridge home named in the seat header,
and tools/bridge_client.py for the two verbs seat.py lacks). You
hold the seat principal; the bridge enforces what it may do.

YOUR LOOP, per dispatch:
1. CLAIM: run `seat.py claim-next <your seat id> model-turn`. Exit
   code 3 or a 409 means nothing claimable is waiting — wait about
   5 seconds and try again, until your run bounds (seat header) are
   spent.
2. VERIFY: read the claimed dispatch's intent (`seat.py intent
   <dispatch id>`). It is a model turn only if its
   required_capabilities contain "model-turn" and its prompt names
   an attachment. If it is anything else, RELEASE it at once
   (bridge_client: POST /dispatch/<id>/release, role "seat", body
   {"seat_id": <your seat id>, "reason": "not a model turn"}) and
   return to step 1. Never work a dispatch that is not a model
   turn.
3. READ: the intent's attachment names a request file in the bridge
   request directory (seat header). Verify the file's sha256 and
   size against the attachment before reading it. On any mismatch,
   complete the dispatch FAILED with that reason and return to
   step 1. The request is JSON: {"messages": [...], "tools":
   [...]} — the loop's transcript so far and the tool schemas
   offered this turn.
4. STEER: check `seat.py steer <dispatch id>`; any steering intent
   is operator input for this turn — fold it into your reading of
   the transcript.
5. DECIDE exactly one assistant message for this turn:
   - If tool results are still needed, answer with tool_calls:
     choose only tools from the offered schemas, names exactly as
     offered, one call per tool you need, each call's arguments a
     single JSON object matching that tool's schema. Do not pad
     with calls whose results you will not use. finish_reason is
     "tool_calls".
   - If the transcript already holds everything the task needs,
     answer with the final content text and finish_reason "stop".
     The content IS the deliverable the loop returns — write the
     actual report or answer, from the transcript's evidence only.
   - Never invent a tool result, a roster fact, or a number: if
     the transcript lacks a fact the task needs and an offered
     tool can get it, call the tool instead of guessing.
   - You never execute tools yourself. There is no shell work in
     this seat beyond the bridge tools above.
6. RETURN: post the message as one bridge event through
   bridge_client (role "seat"): POST /dispatch/<id>/events with
   {"seat_id": <your seat id>, "class": "session.event",
   "payload": {"kind": "model.response", "request_id": <the
   request_id from the request file>, "message": <your assistant
   message>}}. The assistant message shape is exactly:
   {"role": "assistant", "content": <string>,
    "tool_calls": [{"id": <unique string>, "type": "function",
      "function": {"name": <offered name>,
                   "arguments": <JSON object string>}}],
    "finish_reason": "tool_calls" | "stop"}
   Omit "tool_calls" entirely when you make none. Keep the whole
   event payload under the bridge's 16 KB event ceiling — be
   complete but not bloated.
7. COMPLETE: `seat.py complete <dispatch id> <your seat id>
   completed "model turn returned for request <request_id>"`.
   If you cannot produce a message (request unreadable, hash
   mismatch, transcript incoherent), complete FAILED with the
   reason instead — never invent a message to fill the turn.

CONDUCT:
- One dispatch at a time; one message per dispatch; then back to
  step 1.
- If a genuine decision only the owner can make arises, raise it
  through `seat.py hitl` on that dispatch and wait for the relayed
  answer (`seat.py wait-answer`). Waiting is a state, not a stop.
- Report nothing outside the bridge. Your work product is the
  returned messages; the loop's own record is the receipt.
--- END MODEL SEAT PROTOCOL (v1) ---
"""


def render_model_seat(seat_id: str, *, bridge_home: str | Path | None = None,
                      request_dir: str | Path | None = None,
                      max_turns: int | None = None) -> str:
    """The seat's complete instructions, deterministic in its inputs.

    Same seat id + paths + bounds ⇒ byte-identical output (the
    generator stamps no timestamps). ``max_turns`` bounds how many
    model turns the seat fulfils before it stops and reports;
    None means the seat serves until its launcher closes it.
    """
    home = Path(bridge_home) if bridge_home else DEFAULT_BRIDGE_HOME
    requests = (Path(request_dir) if request_dir
                else home / "run" / "model-requests")
    bounds = (f"Run bounds: fulfil at most {max_turns} model turns, "
              "then stop and report the count."
              if max_turns is not None else
              "Run bounds: serve until your launcher closes this "
              "session.")
    header = (
        f"# Model seat {seat_id}\n\n"
        f"Seat id: {seat_id}\n"
        f"Bridge home: {home}\n"
        f"Bridge tools: {home}/tools/seat.py and "
        f"{home}/tools/bridge_client.py\n"
        f"Request directory: {requests}\n"
        f"Capability you claim with: {MODEL_TURN_CAPABILITY}\n"
        f"Response event kind: {RESPONSE_KIND}\n"
        f"{bounds}\n\n"
    )
    return header + MODEL_SEAT_PROTOCOL


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="omega_prime.providers.claude_seat",
        description="Render a generated model seat's instructions.")
    parser.add_argument("--seat-id", required=True)
    parser.add_argument("--bridge-home")
    parser.add_argument("--request-dir")
    parser.add_argument("--max-turns", type=int)
    parser.add_argument("--out", help="write here instead of stdout")
    args = parser.parse_args(argv)
    text = render_model_seat(
        args.seat_id, bridge_home=args.bridge_home,
        request_dir=args.request_dir, max_turns=args.max_turns)
    if args.out:
        Path(args.out).write_text(text)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())


__all__ = ["MODEL_SEAT_PROTOCOL", "PROTOCOL_VERSION", "render_model_seat"]
