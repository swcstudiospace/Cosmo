# Phases and Continuums Specialisation Models — Cosmo Logic Upgrade, W3 (lane B)

Status: MODELS (staged programme records), same standing as W2's
STATES-MODEL.md. Grounding: `../CENSUS.md` §6 and §8 (Cosmo HEAD
`700f9a46`). Per the commission's constraint, the descriptive content
below **reproduces the implemented transition table exactly before
extending it**; every extension is marked novel.

---

## Part 1 — PHASES: evidence-holding regions with crossings

### 1.1 The implemented table, reproduced exactly (CENSUS §6)

Source of record: `kernel/core/phase/src/lib.rt`
(`step(state, event, origin, evidence)`), agreed by the host path
`CosmoHost.Continuum.Machine` delegating to the Rust twin via
`CosmoHost.Native.phase_step/4` ("the single source of truth").
Phases: `proposed, active, gated, held, landed`. Events (nine):
`ACTIVATE, GATE, GATE_APPROVE, GATE_REJECT, HOLD, BLOCK, RESUME,
REPROPOSE, LAND`.

| From | Event | To | Origin after | Notes |
|---|---|---|---|
| proposed | ACTIVATE | active | NoOrigin | all other events refused |
| active | GATE | gated | NoOrigin | |
| active | LAND | landed | NoOrigin | **only if `evidence == true`, else refused** |
| active | HOLD \| BLOCK | held | FromActive | |
| gated | GATE_APPROVE | active | NoOrigin | |
| gated | GATE_REJECT \| HOLD \| BLOCK | held | FromGated | |
| held | RESUME | gated if origin = FromGated; active if origin = FromActive \| NoOrigin | NoOrigin | returns to recorded origin |
| held | REPROPOSE | proposed | NoOrigin | the only backward edge |
| landed | *(any)* | — | — | **all refused; terminal** |
| *(any)* | *(any other pairing)* | — | — | refused; a refused step changes neither state nor origin |

The Rattle contracts on `step` (verbatim ensures, CENSUS §6):
`unchanged { result.accepted ≡ false → (result.state ≡ state) × (result.origin ≡ origin) }`;
`terminal { state ≡ types.Landed → result.accepted ≡ false }`;
`landing { result.accepted ≡ true → result.state ≡ types.Landed → (state ≡ types.Active) × (evidence ≡ true) }`.

Host-side record-layer additions (not extra transitions, CENSUS §6):
history records `{from, to, event, at, origin?, note?}`; `GATE` stores
`gateQuestion`, `LAND` stores `evidenceRef`, HOLD/BLOCK/GATE_REJECT
store `holdReason`/`holdOrigin`; a hold from gated keeps the gate
question (RESUME returns to the gate), a GATE_REJECT hold clears it.
The Driver adds layer-2 LAND discipline: the evidence ref must resolve
in the ledger before the event is sent. Classification: **LIVE**.

### 1.2 The specialisation (novel unless marked)

The table above is complete and closed: this model adds **no phase and
no event**, and any future proposal to do so is a kernel change, not a
specialisation. What the specialisation adds is a *reading* of the
phases that the implemented record already supports:

- A **Phase** (specialisation sense) is an **evidence-holding region**:
  each phase holds the artefacts its entry required and its residence
  produced — `proposed` holds the written-down work; `active` holds
  work in progress; `gated` holds a *named question* (`gateQuestion`,
  cited); `held` holds a *reason and the phase it came from*
  (`holdReason`/`holdOrigin`, cited); `landed` holds *evidence*
  (`evidenceRef` resolving in the ledger, cited). The holding is not a
  metaphor imposed on the machine: every one of those fields exists in
  the implemented record layer (§1.1). *Cited as fields; the region
  reading is the specialisation's framing — marked as framing, not as a
  mechanism.*
- A **crossing** is an accepted transition, recorded in
  `continuum_transitions` with its history record (cited, live). A
  *refused* event is also information — the machine guarantees it
  changes nothing (the `unchanged` ensure, cited) — but refusals are
  **not recorded** by the host today. *Novel:* recording refusals as
  first-class crossing-attempts (a receipt, not a transition) so a
  region's boundary pressure is visible. Until built, refusal visibility
  is limited to the caller's own result value.
- **Region invariants** the model names for later checking: `gated`
  always holds a question (an empty `gateQuestion` in `gated` is a
  defect); `held` always holds a reason and an origin; `landed` always
  holds a resolvable `evidenceRef` (this one is already enforced —
  layer-2 LAND discipline + the `landing` ensure, cited); no region is
  entered except by its table crossings (enforced by the machine,
  cited).

Elements: cited 5 (the table, the ensures, the record fields, the
layer-2 LAND discipline, refusal-changes-nothing) · novel 1
(refusal recording) · framing-only 1 (the region reading itself —
recorded honestly as framing: it organises existing fields, it is not
a mechanism and must never be cited as one).

---

## Part 2 — CONTINUUMS: records with branch/confluence and first-class read-back

### 2.1 What exists (cited)

- The continuum record: `continuum_graphs` (one graph per continuum),
  `continuum_transitions` (one row per accepted transition, seq-keyed),
  `continuum_receipts` (the evidence/outcome chain), `continuum_snapshots`
  (XState-shaped persisted machine snapshots for restore/replay) —
  CENSUS §8. **LIVE** (at census: graphs 122, receipts 3,188, snapshots
  359, transitions 1,147).
- The Driver's §6 order per transition: evidence precheck → node
  process → ledger → flow → snapshot (CENSUS §8). Flow publishes after
  ledger insert, ack-required, per-node in-seq retry, no dead-letter
  (CENSUS §8). **LIVE.**
- The Reconciler continuously proves ledger == flow == machine history
  (`all_ok=true`, CENSUS §8). **LIVE.**
- Read-back exists in pieces: snapshots are rebuilt into Node processes
  on restore (CENSUS §8); the sense-layer reads the ledger
  independently (vitals digest). Neither is a *continuum-level*
  read-back API.

### 2.2 The specialisation (novel unless marked)

A **Continuum** (specialisation sense) is its record, read as a whole:

- **The record is the continuum.** The graph row, its transitions in
  seq order, its receipts and its snapshots *are* the continuum; the
  live Node processes are a projection of the record (they are rebuilt
  from snapshots, cited). This inverts the usual reading (processes
  primary, log secondary) and matches how the Reconciler already
  treats the three legs as equals to be proved identical. *Framing —
  grounded in cited machinery, marked as framing.*
- **Branch.** A continuum branches when work forks: the implemented
  form today is a *new graph* (a new continuum) or a `REPROPOSE` edge
  within one record (the table's only backward edge, cited). *Novel:*
  a named branch relation between graphs — a child graph recording the
  parent graph + seq position it forked from (the States model's
  position binding, W2 §2, applied between graphs). No such relation
  exists in the schema today (no parent field is censused in
  `continuum_graphs`); inventing one silently would falsify the census,
  so it is specified here as W4/W5 work, not described as present.
- **Confluence.** Two branches confluent when their records can be
  read as one history without contradiction: same subject, positions
  comparable, no two accepted transitions at the same position with
  different outcomes. *Novel as a defined predicate;* its checking
  machinery is the Reconciler's (cited) extended across graphs — the
  Reconciler today proves consistency *within* a continuum's three
  legs, not *across* branch-related graphs. A merge of code branches
  (a PR landing) is the estate's practical confluence event, but this
  model does not equate a git merge with record confluence; the
  predicate above is the definition, and git merges are evidence
  toward it, not the thing itself.
- **First-class read-back.** *Novel:* a read-back surface that, given a
  graph key (and optionally a seq position), returns the record as the
  continuum: phases per node at that position, the transitions and
  receipts that produced them, and the States (W2) taken there — with
  every element resolving to ledger rows. The pieces exist (Ledger
  queries, snapshots, the sense-layer's independent reads, all cited);
  the composed surface does not. W2's State read-back (§4 of the States
  model) is the per-node instance of this surface.

### 2.3 Delta and counts

Delta: Continuums adds *relations between records* (branch, confluence)
and a *composed read-back* over machinery that today is read piecemeal.
It adds no table, no event, no phase. Elements: cited 4 (the four
record tables, the Driver order + Flow discipline, the Reconciler
invariant, snapshot restore) · novel 3 (branch relation, confluence
predicate + cross-graph checking, composed read-back surface) ·
framing-only 1 (record-as-continuum reading). W7's census re-run will
classify each as it then stands; none is claimed built by this model.
