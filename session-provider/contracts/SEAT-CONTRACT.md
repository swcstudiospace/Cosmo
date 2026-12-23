# Seat Contract v1 — generated sessions for the Muse session provider

Status: normative from Wave 1 of the Session Provider enforcement
programme (Space task 73, parent goal_9b0ae48ee10f), 2026-12-22.
Supersedes the hand-briefed seat pattern (a coordinator writing a bespoke
brief per seat, e.g. the Leg B pickup of 2026-12-21).

## 1. The rule

A seat session is **generated, never briefed**. Its entire instruction
set is the output of `tools/generate_seat.py`, a deterministic function
of exactly three inputs:

1. **The dispatch** — the bridge dispatch record and its
   `dispatch.intent` payload, carried **verbatim** (the prompt enters
   the loop as given; prompt fidelity is the owner's standing rule).
   The intent payload also carries `prompt_xml` — the bridge's
   deterministic XML-tagged restructuring of the same prompt (bridge
   XML hook, 2026-12-22) — and the generator embeds it in the dispatch
   block beside the verbatim prompt. It derives from this input alone;
   no fourth input exists.
2. **The Bot's assembled logic** — embedded **verbatim**. Since
   Wave 2 of the Session Provider into the Omega-Prime repo programme
   (Q-1), the component carries a **pinned vendored copy** at
   `contracts/assembled-logic/OMEGA_PRIME.xml` (provenance + sha256 in
   `contracts/assembled-logic/PROVENANCE.md`, from the repo tag
   `python-build-final-2026-12-23`); the generator verifies the
   vendored file's sha256 against the pinned value and refuses on
   mismatch (fail-closed, PD-3). With `KSEAT_OMEGA_ROOT` set, the
   generator instead reads `omega_prime/prompts-assembled/
   OMEGA_PRIME.xml` from that root and runs `assemble-prompts.sh
   --check` first, as before. The generated session records the
   assembled file's sha256.
3. **This contract's protocol block** (§4) — fixed text, identical for
   every seat.

No other input exists. A coordinator, the main seat, or any other agent
**may not** add, edit, summarise, or annotate the generated text before
launching the seat, and may not seat a session by any other channel.
The generated file's sha256 is recorded on the dispatch (as a
`session.event` by the launcher before claim) and on the programme's
Space thread, so any deviation is detectable after the fact.

## 2. Generation

```
python3 tools/generate_seat.py --dispatch <dispatch_id>   # or --next
```

- `--next` peeks the oldest QUEUED dispatch **without claiming it** —
  generation never claims; claiming is the seat's own first act.
- Output: `run/seats/<dispatch_id>.seat.md` + the seat_id the session
  must use (`seat-<dispatch suffix>`), printed with the file's sha256.
- Determinism: same dispatch + same assembled logic ⇒ byte-identical
  output. The generator stamps no timestamps into the session text.

## 3. Launch discipline

The launcher (main seat or coordinator) spawns the seat session with
the generated file's contents as the session's complete instructions —
nothing before, nothing after. After dispatch, the launcher does not
interject: no steering, no supplementary messages, no mid-flight briefs.
The only sanctioned post-dispatch inputs to a running seat are the
bridge's own channels (steering intents and HITL answers arrive through
the bridge, from the host face or the operator — never from the
launcher's session).

## 4. Protocol block (embedded verbatim in every generated session)

--- BEGIN SEAT PROTOCOL (v1) ---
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
--- END SEAT PROTOCOL (v1) ---

## 5. Tool surface (Wave 2 — enforced, not advised)

| Surface | Mechanism |
|---|---|
| Bridge actions | `tools/seat.py` verbs only; bridge enforces principal separation server-side (seat principal: claim + claimant writes only; dispatch/steer/answer/cancel/conflict are refused to it) |
| Work execution | `tools/host_exec.py` wrapper only — every work command runs inside it |
| Event posting | `seat.py event` with classes session.event / job.stage (tool_call reserved to the execution path) |

## 6. Bus emission (Wave 3 — by construction)

`tools/host_exec.py` emits a `tool_call` event to the dispatch's bridge
event stream before and after every command it runs (started:
tool/argv digest; completed/failed: exit code + duration). The seat
cannot opt out and cannot forge the pair: the events are authored by
the wrapper through the seat principal's claimant write path, keyed to
the claimed dispatch. A work step with no tool_call pair on the stream
is, by definition, work that bypassed the execution path — a contract
breach, visible to any reader of the stream.

## 7. Acceptance (Wave 4)

A fresh real prompt is dispatched; a generated seat claims it with zero
launcher interjection after dispatch; the run produces tool_call events
on the bus and a complete automerge at 5/5.

## 8. Fulfilment clause (kanbanos-tools-wiring, 2026-12-22)

A dispatch accepted with `tool_surface: "kanbanos"` is recorded with
`fulfilment: "kanbanos-session"`. Such a dispatch **generates no Muse
seat**:

- It is never offered to a seat: the bridge refuses `claim` for it and
  excludes it from `claim-next`, for every seat principal, by
  construction (not by seat discipline).
- No seat file is generated for it. `tools/generate_seat.py` skips
  dispatches whose intent payload carries
  `fulfilment: "kanbanos-session"` (generator adoption rides with the
  bridge touch-point; until adopted, a seat generated for one fails at
  claim — visibly, by the same construction).
- The seat protocol (§4) does not apply to it. Its work is executed by
  a KanbanOS session through that session's own tool registry, driven
  by the session driver on the KanbanOS host; its `tool_call` events
  are authored `kanbanos-session` and originate only from the KanbanOS
  execution path (§6's rule, on the other surface).
- Its producer writes (events / hitl / complete) are accepted only
  from the `kanbanos` principal; the seat principal is refused, and a
  seat that encounters one in the queue treats it as out of scope.
- There is no fallback across surfaces: if no KanbanOS session driver
  fulfils it, the dispatch stays QUEUED — visible, unclaimed, and
  never re-offered to a seat.

Specification and scratch proof: the kanbanos-tools-wiring programme
record (`bridge-touch-point-spec.md`); the bridge change is additive
and adopts into the live bridge from that spec.
