# Omega Prime Interface Contract v1

- **Contract version:** 1.0.0 (this document is the normative spec; within
  1.x, changes are additive only — no field, event class, or state is
  removed or redefined).
- **Status:** Wave 2 deliverable of the Omega Prime Interface programme
  (Space task 76). The service that implements this contract is Wave 3;
  the agent-loop production caller is Wave 5. Nothing in this document
  claims the service exists yet.
- **Shape:** mirrors the proven patterns of the KanbanOS bridge contract
  (Dual-Harness CONTRACT.md v1 + bridge SEAT-CONTRACT.md v1, census
  `w1-census-gap-map.md` §A), native to Omega Prime: Omega Prime is the
  dispatched party, its own tool roster and skills are the execution
  surface, and its agent loop (`omega_prime/agent/conversation_loop.py`)
  is the executed engine.
- **Provider:** Muse is the session provider (Provider-in-Reverse).
  The interface dispatches work; Muse seats provide the sessions in
  which Omega Prime's loop, tools and skills run. The interface itself
  holds no model credential and makes no model call.

## 1. Principles (non-negotiable)

1. **Asynchronous store-and-forward only.** Work enters as a dispatch,
   is recorded before it is executed, and is driven to exactly one
   terminal state. There is no synchronous dispatch surface; a caller
   that needs a result polls state or subscribes to events.
2. **Single writer.** The interface service is the sole writer of
   interface-owned record classes (dispatches, interface events, HITL
   records, receipts). Consumers never write them.
3. **Fail closed.** Unknown principal, drifted capability fingerprint,
   unreachable ledger, engaged kill switch, or a blocked tool category
   all refuse with a named refusal (`GATE_REFUSAL` and friends, §10) —
   never a silent fallback, and **never a fallback across tool
   surfaces**: a dispatch bound to the Omega Prime surface executes
   through Omega Prime's registry or fails on the record.
4. **Receipts are mandatory.** Every invocation produces a receipt
   (§7.3). No receipt, no completion claim.
5. **Baseline is conformance, never scope.** Capabilities that already
   exist (the MCP tool host, the roster, the slash gateway, the
   eventstream catalog, the session store) are listed in §12 as
   baseline conformance. They are not new work and are never counted
   as such.

## 2. Principals

| Principal | Who | May |
| --- | --- | --- |
| `operator` | Ove (owner) | dispatch, steer, answer HITL, cancel, read all |
| `claude-seat` | a generated Muse seat executing a dispatch | claim, heartbeat, append events, raise HITL, complete/fail |
| `omega-prime` | the interface service itself | write interface records, publish events, serve capability discovery |
| `consumer` | a read-only subscriber (Space/console, other agents) | read state, subscribe to events, replay |

Authentication is by per-principal bearer token held in the service's
run directory (mode 600, values never in chat, logs, or records) — the
bridge's token discipline. Local process access remains the outer gate
for the MCP tool host, unchanged.

## 3. Dispatch lifecycle

### 3.1 States

```
QUEUED → CLAIMED → RUNNING → COMPLETED
                    │  └────→ FAILED
                    ├───────→ WAITING_HITL → RUNNING (on answer)
                    └───────→ CANCELLED (operator, from any non-terminal state)
```

- **Exactly-once terminal:** a dispatch reaches exactly one of
  COMPLETED / FAILED / CANCELLED. Terminal transitions are final.
- **First-claim-wins:** one seat claims a dispatch; competing claims
  are refused. A seat may release its claim (`seat.released`), returning
  the dispatch to QUEUED with its full structured context.
- **Heartbeat:** a claimed dispatch whose seat stops heartbeating past
  the lease is returned to QUEUED by the service and the lapse is an
  event, not a silent state.

### 3.2 Dispatch record (minimum fields)

`dispatch_id` (`dsp-<12 hex>`), `contract_version`, `principal`,
`correlation_id`, `idempotency_key`, `tool_surface: "omega-prime"`,
`arguments.prompt` (verbatim, never rewritten), optional
`arguments.tool_allowlist` / `tool_denylist`, `tier` (provider roster
name; escalation tiers require a `reason`), `status`, `stage`,
`created_at`, `updated_at`, `schema_version`.

A duplicate `idempotency_key` returns the original dispatch with
`duplicate_suppressed: true` and creates nothing.

### 3.3 Bounds at acceptance

Dispatch acceptance enforces §10's bounds (in-flight cap, hourly cap,
kill switch, per-principal ceilings) and refuses with a named refusal
rather than queueing past them.

## 4. Event taxonomy (over JetStream)

Flow is pub/sub; the ledger is Databend. Events are **published** to
JetStream subjects and **recorded** in the ledger — never written
synchronously into a consumer's path.

### 4.1 Subjects

Stream `OMEGA_PRIME_INTERFACE`, filter `op.>`:

| Subject | Carries |
| --- | --- |
| `op.event.<dispatch_id>` | every event of one dispatch, in seq order |
| `op.dispatch.state` | dispatch state transitions (projection feed) |
| `op.link.state` / `op.link.heartbeat` | link/consumer health |
| `op.dead.<dispatch_id>` | dead-lettered messages for a dispatch |

Delivery: durable pull consumer, explicit ack **after** the consumer
has the frame, bounded redelivery, then dead-letter (§4.3 of the
bridge's proven pattern). Dedupe key is `(dispatch_id, seq)`.

### 4.2 Event classes

Envelope (every event): `class`, `dispatch_id`, `seq`, `author`,
`ts`, `correlation_id`, plus a mechanically-typed payload. Classes:

| Class | Meaning |
| --- | --- |
| `dispatch.intent` | dispatch accepted; carries the verbatim prompt and its structured (XML-tagged) form |
| `job.stage` | lifecycle stage change (queued/claimed/running/terminal) |
| `session.event` | a session-level occurrence inside execution |
| `tool_call` | one tool invocation's lifecycle (started/finished, name, receipt ref) |
| `skill.invoked` | one skill invocation (name, via-surface, receipt ref) |
| `steering.intent` | an operator steering text for the dispatch |
| `hitl.question` / `hitl.answer` / `hitl.expired` | the HITL relay (§5) |
| `seat.released` | a seat released its claim |
| `health.changed` | service health/degraded-mode change |
| `invocation.receipt` | the §7.3 receipt, published at terminal and per-invoke |

### 4.3 Relation to the in-repo eventstream catalog

`omega_prime/eventstream/taxonomy.py` is an immutable catalog of
SDLC-shaped event types (PR, CI, job, sandbox, task…). It is **not**
replaced by this taxonomy: interface events are a separate namespace
(`op.*` subjects, classes above). Where an interface occurrence is
also an SDLC fact (e.g. a job the loop runs), the service MAY emit the
corresponding catalog event through the existing eventstream outbox as
a projection; the interface event remains the record of the dispatch.

## 5. HITL relay

- A seat (or the loop, via its clarify path) raises a question as a
  `hitl.question` event with a `hitl_id`; the dispatch moves to
  WAITING_HITL. The question is asked of the owner **as a HITL card**
  in the chat surface — the interface never treats prose as an answer.
- The owner's answer returns as `hitl.answer` (verbatim answer carried
  in the structured form) and the dispatch returns to RUNNING.
- A question open past its threshold is flagged stale and re-notified
  once per threshold crossing; past its expiry it closes as
  `hitl.expired`. **No answer is a non-answer:** the dispatch stays
  parked on the record — the interface never invents a default answer
  for a question the contract marks blocking.
- Re-raising identical question text on a dispatch with that question
  open returns the existing `hitl_id` (dedupe).

## 6. Steering

Steering is a `steering.intent` event **pulled** by the executing seat
at turn boundaries. It is never pushed into a running turn, and a
steer is applied verbatim — the service does not summarise, merge, or
re-order steers.

## 7. Tool & skill invocation surface

### 7.1 Tools

A dispatch executes tools **only** through Omega Prime's own tool
registry (the registry the MCP host serves, §13), in-process, under
the dispatch's `tool_allowlist` / `tool_denylist`. The allow/deny lists
are declared at dispatch creation and **re-declared at session resume**
— a resume that omits them is refused, never silently widened.

### 7.2 Skills

Skills are invoked by name through the same surface: repo skills under
`omega_prime/skills/` (37 entries at census) and, for generated slash
commands, through `omega_command` (`/omega-<skill>`). A skill
invocation is an event (`skill.invoked`) with its own receipt; a skill
is instructions the executing seat follows, not a separate executor.

### 7.3 Invocation receipt (mandatory shape)

`correlation_id`, `caller` (principal), `dispatch_id`, `tool` or
`skill` name, `outcome` (`ok` / `refused` / `error`), `duration_ms`,
`error_code` (null on ok), `detail`. Receipts are ledger rows and are
published as `invocation.receipt` events at terminal transitions.

### 7.4 Tool categories and the approval gate

Every served tool belongs to exactly one category. Categories decide
what the interface will execute, and the gate is the contract's, not
the caller's:

| Category | v1 disposition |
| --- | --- |
| read / check (local reads, lead reads, system reads, infra/app status, quality checks, Ultrathink status, scheduler/fleet status) | **allowed** (this is the connector allowlist's reviewed set, §13) |
| write / edit (file writes, patches) | **blocked** pending the owner's per-category approval |
| send (messaging, posting, email) | **blocked** pending the owner's per-category approval |
| deploy | **blocked** pending the owner's per-category approval |
| claim / approval / process-control | **blocked** pending the owner's per-category approval |
| `qua_greptile_review` | **refused** — Greptile is skipped by the owner's standing policy; not an approval category |

The contract **specifies** this gate; it does not open it. A blocked
category invocation is refused with `GATE_REFUSAL` and recorded in the
refusals ledger. Opening a category requires the owner's explicit
per-category approval, recorded as a contract amendment — a dispatch,
a seat, and this document's editors cannot open it unilaterally.

## 8. Session lifecycle & the seat contract

### 8.1 Session states

`created → active → (waiting_hitl) → closed`, with `session_id`
recorded on the dispatch. A session is created per dispatch (or
resumed by id with §7.1's re-declared lists); closing a session at a
terminal dispatch state is mandatory.

### 8.2 Seat generation (deterministic)

A seat session for a dispatch is **generated, never briefed**: its
content is exactly (a) the dispatch's verbatim prompt, (b) Omega
Prime's assembled logic verbatim (`prompts-assembled/OMEGA_PRIME.xml`,
the assembled prompt is the seat's law; if it drifts from
`prompts/` sources, the sources win and the assemble check is the
arbiter), and (c) a fixed protocol block naming this contract's verbs
and bounds. The launcher adds nothing and interjects never.

### 8.3 The loop as the executed engine

Inside the seat, execution is Omega Prime's own agent loop:
`OmegaPrimeAgent.run` → `run_conversation`, calling the registry's
tools and the session's skills. Wave 5 wires the production caller;
this contract requires that when it lands, the caller is the interface
service acting under §8.2 — no other production caller is conformant.

## 9. Capability discovery

- The service serves a capability document: the served tool list with
  per-tool name + input-schema hash, the skill list, the contract
  version, and the bounds manifest (§10).
- **Fingerprint:** `sha256-canon-v1` over the canonical (sorted,
  canonical-JSON) capability document. **TTL 900 s.** A consumer whose
  fingerprint has drifted or expired must refuse and re-discover —
  the bridge's proven pattern.
- The counts in the capability document are produced by the single
  counting method of §13. No other count is conformant.

## 10. Bounds, kill switch, refusals

### 10.1 Bounds (defaults; the manifest carries the live values)

- Max **3** dispatches in flight; max **10** accepted per hour.
- Per-principal write ceilings and payload byte ceilings, each with a
  named refusal when exceeded.
- Escalation tiers require a `reason`, else `GATE_REFUSAL`.

### 10.2 Kill switch

A pause flag file in the service's run directory
(`INTERFACE.PAUSED`) halts dispatch acceptance and draining
immediately; acceptance while engaged refuses with `GATE_REFUSAL`
("interface kill switch engaged"). The switch's state is in the
health document.

### 10.3 Refusal vocabulary

`GATE_REFUSAL` (gate, category, kill switch, bounds), 
`VERSION_MISMATCH` (contract version outside 1.x additive range),
`CAPABILITY_MISMATCH` (fingerprint drift), `PAYLOAD_TOO_LARGE`,
`HITL_EXPIRED`, `UPSTREAM_ERROR`. Every refusal is recorded in a
refusals ledger with principal, route, and reason.

## 11. Health & degraded modes

Health document: `status` (READY / DEGRADED / DOWN), contract version,
plane reachability (ledger / stream booleans), link state, queue
depth, in-flight count, flow state, kill-switch state, oldest open
HITL age. Declared degraded mode: **plane unreachable → durable
writes fail closed** (dispatch acceptance refuses; nothing is
acknowledged that was not recorded).

## 12. Conformance list

An implementation is conformant when every item below is evidenced by
a command + exit code or an artefact that exists. Baseline items are
conformance of existing capabilities — **not new scope**.

**Baseline (existing, conformance only):**

- B-01 MCP tool host serves the registry over stdio (count per §13).
- B-02 Roster contract file exists and parses
  (`omega_prime/contracts/tool-rosters/omega-prime.yaml`).
- B-03 `omega_command` slash gateway live (62 commands).
- B-04 Agent loop code real (`conversation_loop.py`, `runtime.py`).
- B-05 Eventstream catalog + outbox present (separate namespace, §4.3).
- B-06 Session store present (`omega_prime/session/`).

**New (this programme's scope — the census gap, §C of the census):**

- C-01 Dispatch lifecycle §3 implemented with exactly-once terminal
  semantics and idempotency. (gap 1)
- C-02 Production caller for the loop exists and is the interface
  service under §8.3. (gap 2)
- C-03 Seat generation §8.2 deterministic; generated seats only.
  (gap 3)
- C-04 HITL relay §5 wired to the loop's clarify path. (gap 4)
- C-05 Steering §6 reaches a running session. (gap 5)
- C-06 Interface event taxonomy §4 published over JetStream with
  ack-after-send delivery and dead-lettering. (gap 6)
- C-07 Capability discovery §9 with fingerprint + TTL. (gap 7)
- C-08 Bounds + kill switch + blocked-surface manifest §10 enforced
  server-side. (gap 8)
- C-09 Tool/skill invocation through the interface carries §7.3
  receipts. (gap 9)
- C-10 A control surface (Space/console) can dispatch, steer, and
  answer HITL through the interface — decided here: **yes, as a
  `consumer`/`operator` client of this contract**, not by reaching
  into the service. (gap 10)

## 13. The one counting method (normative)

Tool counts in this programme are produced **only** as follows, under
a named configuration profile:

> **Served count** = the number of unique tool names returned by the
> repo MCP server's `tools/list`, reached through the connector
> helper (`omega-mcp.py list-tools`), under the **default profile**
> (no Prime capability families enabled, helper-provided env).

Reconciled numbers, measured 2026-12-23 against `main` at `861e2bf7`:

| Figure | Value | Source / method |
| --- | --- | --- |
| Served (default profile) | **141** | helper `list-tools`, exit 0; 141 entries, all unique |
| Roster contract | **171** | `tools:` list in `omega-prime.yaml`, parsed; 171 unique names |
| Roster − served | **30** | exactly the gated families not registered under the default profile: `agent_*`, `autonomous_*`, `goal_*`, `harness_*`, `heartbeat_*`, `tempest_*` |
| Connector allowlist | **74** | the `ALLOWED_TOOLS` set literal in the helper, counted from source; all 74 are served names |
| Slash commands | 62 | connector doc / `/omega-help` (unchanged at census) |

**Retired figures:** the connector doc's "190 roster / 130 served /
62 allowlisted" (verified 2026-12-15) has no source in the current
tree — no artefact in the repo produces 190 or 130, and the doc's own
prose ("68 tools in total") already disagreed with its 62. They are
stale and must not be quoted. The roster count is configuration-
dependent by construction (gated families register only when
enabled), which is exactly why the served count under a named profile
— not the roster — is the canonical figure.

**Known defect (recorded, not hidden):** the helper's `list-tools`
serialisation drops `inputSchema`, so §9's per-tool schema hashes
cannot be produced through the helper today. Wave 3 must either fix
the helper serialisation or read schemas from the server directly;
until then, capability fingerprints cover names only and must say so.

## 14. Open items for later waves (not blockers for v1)

- O-1: §9 schema-hash production (helper defect, §13) — Wave 3.
- O-2: Whether interface events also project SDLC catalog events
  (§4.3) by default or on request — Wave 3 design decision, recorded
  either way.
- O-3: The full pytest suite did not complete inside the gate's own
  600 s bound at census (exit 127, no verdict). Wave 3/WZ must
  confront this baseline defect (suite splitting or a longer gate
  bound is a repo decision); no wave may claim a suite verdict that
  does not exist.
