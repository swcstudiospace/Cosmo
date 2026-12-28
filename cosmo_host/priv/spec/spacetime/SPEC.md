# Spacetime Kernel — Specification

**Spacetime Kernel spec version: 1.0.0** · Assembly implementation version
carried in every field: `assembly_version` (this specification's fields are
assembled by assembly version `"1.0.0"` unless a field states otherwise)
Home: `~/workspace/programmes/spacetime-continuum-kernel/kernel/`
Normative design source: `../.planning/phases/wave2-spacetime-design.md`
(W2). Concept labels are inherited from
`../.planning/phases/wave1-transfer-map.md` (W1) and are never upgraded:
MECHANICS concepts may become operations; MODEL concepts are disciplines;
METAPHOR concepts are vocabulary only.

## 1. Scope and relation to the Continuum Kernel

The Continuum Kernel (Continuum Kernel SPEC 1.0.0, phase machine 1.1.0)
answers: *what state is this node in, and what recorded transition moved it
there?* The Spacetime Kernel is the **peer context layer over** that kernel:
it answers *what context does this phase work from?* It is a layer over the
Continuum Kernel, **not a fork of it**:

- Spacetime adds **no state and no event** to the Continuum Kernel. The five
  states (`proposed`, `active`, `gated`, `held`, `landed`) and the nine
  events of Continuum Kernel SPEC 1.0.0 §2–§3 are untouched.
- Collapse is a **record about** a GATE or LAND transition, keyed to that
  transition's `seq`. It is never a tenth event.
- `Assemble` is read-only with respect to the kernel: it writes no
  transition, publishes no flow event, and mutates no node (invariant I1).
  Fields never appear on `continuum.machine.*`; there is no new flow stream
  and no new flow subject.
- The reconciler (history == ledger == flow) is the Continuum Kernel's
  proof. Spacetime consumes its report and changes nothing in it.
- Spacetime's additional LAND requirement (current + settled field, §6.4)
  is a **driver-layer rule for Spacetime-conformant hosts**. It does not
  amend the Continuum Kernel's LAND evidence guard (Continuum Kernel SPEC
  §4.1/§5), which continues to apply in full and unchanged.

Vocabulary discipline: "field", "superposition", "entanglement",
"collapse" and "attractor" are **vocabulary** (W1 X4, X1, X3, X1, X6).
Every operation in this specification is built only from W1 MECHANICS —
assembly (M1), ordering (M2), budget accounting (M3), pruning (M7),
snapshot/audit (M12), residue-as-decision-trace (M17) — plus baseline
Continuum Kernel machinery. MODEL concepts appear only as rules (D8: a
read names its reader/phase; D9: defer collapse; D10: budget for rot). No
Hilbert space, no CHSH quantity, no resonance formula, and no RSIF residue
taxonomy appears in this specification. M8 (resonance-scored retrieval)
and M9 (exponential strength decay) are MECHANICS deliberately **not**
used by core assembly (W2 §§3.5, 9.2); M13/M14 (attractor pin/scan) are
not used — the settled predicate (§8) is a reconciler-report check, not a
pin.

## 2. Core types

Language-neutral; the Rattle kernel in `src/` and the W4 Elixir twin
render these field-for-field. Enum values are normative strings, identical
in both implementations.

```
GraphId       = string                       // e.g. "data-mesh/<product>", or a plain phase-graph id
NodeId        = string                       // "<graph>/<node>"
Seq           = u64                          // per-node transition count (= history length)
Cut           = sorted list of (NodeId, Seq) // a ledger prefix: for each listed node, transitions [0, Seq)
CutHash       = "sha256:" ++ hex             // sha256 of the canonical serialisation of a Cut (§4)
Hash          = "sha256:" ++ hex             // sha256 of canonical bytes, "sha256:"-prefixed lowercase hex
ReceiptRef    = "ledger://receipts/<receipt_id>"   // the only LAND-resolving form
ArtefactRef   = { kind: "receipt" | "ledger_row" | "flow_event" | "artefact",
                  id: string,
                  hash: Hash }               // hash of the referenced content at the cut
ProvenanceRef = ArtefactRef                  // every field fact carries exactly one
```

A **cut** is a field's version basis. Cuts compare component-wise:
`cut₁ ≤ cut₂` iff every `(node, seq)` in `cut₁` has `seq₁ ≤ seq₂` for the
same node in `cut₂` (missing = 0). A cut is stored sorted by `NodeId`,
with at most one entry per node.

### 2.1 Components and the field

```
ComponentKind = "evidence" | "ledger" | "flow" | "skill" | "constraint"

FieldComponent = {
  component_id: string,           // deterministic: kind ++ "/" ++ key
  kind: ComponentKind,
  key: string,
  value_ref: ArtefactRef,         // the fact itself, by reference — fields carry refs, not copies
  provenance: ProvenanceRef,      // exactly one; provenance is total (I2)
  source_seq: Seq,                // seq of the source node at the cut (0 for non-node sources)
  superseded_by: ArtefactRef | null,  // null at assembly time; filled only in audit views
}

Reconciliation = "reconciled" | "divergent" | "unknown"
ReconciliationDetail = { history: u64, ledger: u64, flow: u64 }

DecisionTraceEntry = {
  entry_kind: "admitted" | "evicted" | "not_admitted" | "designated",
  component_id: string,
  reason: string,
}

FieldStatus = "provisional" | "gate_collapsed" | "land_collapsed" | "frozen"

Field = {
  assembly_id: Hash,              // §4: hash of the canonical serialisation (§4.2)
  graph_id: GraphId,
  node_id: NodeId,                // the reader (D8: every read names its phase)
  cut: Cut,
  cut_hash: CutHash,
  assembly_version: string,       // semver of the Spacetime assembly implementation
  params_hash: Hash,              // hash of the canonical serialisation of AssemblyParams (§5.2)
  components: [FieldComponent],   // in the fixed order of §5.3
  reconciliation: Reconciliation,
  reconciliation_detail: ReconciliationDetail | null,
  decision_trace: [DecisionTraceEntry],   // M17, §9
  status: FieldStatus,            // a derived view — see §2.2
}
```

Rules:

- **By reference, never by copy.** A component's payload lives where it
  already lives; the field carries its ref + hash.
- **Provenance is total.** Every component has exactly one `provenance`.
  An assembly that cannot name the provenance of a fact does not admit
  the fact. There is no "general knowledge" component.
- **The decision trace is part of the field** (M17 narrowed): what was
  considered and not admitted, and why, is recorded with the field.

### 2.2 Field status is a derived view

A field artefact is insert-only and byte-stable (I6, I8), so `status` is
**not** stored mutable state and is **not** an input to `assembly_id`
(§4.2). It is derived from the record:

- `provisional` — no collapse row cites this field's `assembly_id`;
- `gate_collapsed` — a `kind: "gate"` collapse row cites it and no
  `kind: "land"` collapse row does;
- `land_collapsed` — a `kind: "land"` collapse row cites it (the moment
  of the LAND, before the terminal reading applies);
- `frozen` — the terminal reading of a land-collapsed field: the node's
  state is `landed`, no event exits `landed`, and the field never changes
  again. `land_collapsed` and `frozen` name the same record at two
  moments of reading; implementations expose `frozen` for any field
  cited by a land collapse whose node is `landed`.

`frozen` is a *field* status, never a node state. There is no sixth
Continuum Kernel state.

### 2.3 Collapse record, marks, decay report

```
CollapseKind = "gate" | "land"

CollapseRecord = {
  collapse_id: string,            // deterministic: node_id ++ "@" ++ transition_seq ++ ":" ++ kind
  node_id: NodeId,
  graph_id: GraphId,
  kind: CollapseKind,
  assembly_id: Hash,              // THE assembly fixed by this collapse
  field_hash: Hash,               // = the collapsed field's assembly_id (same value, named for receipts)
  cut: Cut,                       // the collapsed field's cut
  transition_seq: Seq,            // seq of the kernel transition this collapse is keyed to
  question: string | null,        // for kind="gate": the GATE event's recorded question, verbatim
  evidence_ref: ReceiptRef | null, // for kind="land": the LAND event's evidenceRef, verbatim
  collapse_receipt_id: string,    // receipt row written per §6.2
}

ChangeKind = "repropose" | "receipt_superseded" | "constraint_changed"

Mark = {                          // a re-assembly mark (§7); insert-only
  node_id: NodeId,
  changed_provenance_ref: ProvenanceRef,
  change_kind: ChangeKind,
  detected_at_cut: Cut,
}

DecayVerdict = "current" | "stale" | "decayed"

DecayReport = {
  assembly_id: Hash,
  evaluated_at_cut: Cut,
  age_transitions: u64,                       // §3: Σ (current_seq − cut_seq) over cut nodes
  superseded_components: [string],            // component_ids, §3 cause 2 / §7.2
  unreconciled_inputs: bool,                  // reconciliation re-evaluates ≠ recorded status
  verdict: DecayVerdict,
}
```

## 3. Versioning and staleness (mechanical)

A field `F` is **assembled at** its cut. Let `current(F)` be the cut
obtained by re-reading, for every node in `F.cut`, that node's present
history length, at the moment of evaluation.

- `F` is **current** iff `current(F) == F.cut` **and** no component's
  `value_ref.hash` differs from the hash of the content it now resolves
  to **and** `F.reconciliation` still evaluates the same (§8).
- `F` is **stale** iff it is not current. Staleness is the disjunction of
  three mechanically checkable causes, and the staleness report names
  which fired:
  1. **Transition staleness** — some node in the cut has advanced:
     `age(F) = Σ over nodes in cut of (current_seq − cut_seq)`, the
     field's *age in transitions*. `age(F) > 0` ⇒ stale.
  2. **Supersession staleness** — some component's source has been
     superseded (§7.2).
  3. **Reconciliation staleness** — the prefix `F` was assembled from no
     longer evaluates to the reconciliation status recorded in `F`.
- An advance in an unrelated graph, or in a node of the same graph that
  is neither in the cut nor a coupling dependency (§7), does **not**
  stale the field.

## 4. Canonical serialisation and hashes

### 4.1 Canonical form

Canonical serialisation is UTF-8 JSON with:

- object keys sorted lexicographically (by Unicode code point);
- no whitespace anywhere; `,` and `:` separators only;
- arrays in their normative order (components in §5.3 order; a cut sorted
  by `NodeId`);
- numbers as unsigned decimal integers (all serialised numbers in this
  specification are `u64`);
- `null` for absent optional values; no optional-field omission variance;
- strings escaped only as: `"` → `\"`, `\` → `\\`, and control characters
  below U+0020 → `\u00xx` (lowercase hex); every other character is raw
  UTF-8.

`Hash` of a value is `"sha256:" ++ lowercase-hex(sha256(canonical bytes))`.

- `cut_hash` = Hash of the canonical serialisation of the `Cut` alone,
  where a cut serialises as an array of `[NodeId, Seq]` pairs, e.g.
  `[["g/n",1]]`.
- `params_hash` = Hash of the canonical serialisation of `AssemblyParams`
  (§5.2).
- `assembly_id` = Hash of the canonical serialisation of the field
  **excluding `assembly_id` and excluding `status`** (§2.2: status is a
  derived view; including it would make a field's identity change when it
  is collapsed, contradicting I3 and I6).

### 4.2 Test vector (normative, I10)

The design (W2 §15, I10) requires one test vector checked into both
implementations. The W2 design text states the vector's *form* (a fixed
cut + params + ledger fixture → a fixed `assembly_id`) but does not
itself publish concrete bytes; the vector below is authored in W3 in
exactly that form and is normative for the W4 Elixir twin from this
specification. Any conforming implementation must reproduce it
byte-for-byte.

Fixture: graph `"g"`, node `"g/n"`, cut `[["g/n",1]]`, params
`{"assembly_version":"1.0.0","component_priorities":{"constraint":60,"evidence":40,"flow":30,"ledger":50,"skill":20},"token_budget":4096}`,
and two mandatory components (the node's history, group `ledger`; its
task, group `constraint`), whose artefact hashes are the sha256 of their
ids (`sha256("continuum_transitions/g/n@1")` and `sha256("task:g/n")`).

```
cut canonical:        [["g/n",1]]
cut_hash:             sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57
params canonical:     {"assembly_version":"1.0.0","component_priorities":{"constraint":60,"evidence":40,"flow":30,"ledger":50,"skill":20},"token_budget":4096}
params_hash:          sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5
field canonical:      {"assembly_version":"1.0.0","components":[{"component_id":"ledger/g/n/history","key":"g/n","kind":"ledger","provenance":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"},"source_seq":1,"superseded_by":null,"value_ref":{"hash":"sha256:eb09360b525035d88ab9f044784e82fc94347b5af73a509de7c4707a6b618079","id":"continuum_transitions/g/n@1","kind":"ledger_row"}},{"component_id":"constraint/task","key":"task","kind":"constraint","provenance":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"},"source_seq":0,"superseded_by":null,"value_ref":{"hash":"sha256:f4dc35d02d9c2d26f202e7460d125e2e816b0b7a90e9f1e40921bba48f1c6d12","id":"task:g/n","kind":"artefact"}}],"cut":[["g/n",1]],"cut_hash":"sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57","decision_trace":[],"graph_id":"g","node_id":"g/n","params_hash":"sha256:07df840a1326ddd60b04d945d0ffc3e901d64c7fedb165e02221ecfe47123ea5","reconciliation":"reconciled","reconciliation_detail":{"flow":1,"history":1,"ledger":1}}
assembly_id:          sha256:863d9c685953ee3f037dc2f4c97db556fc5ba89d85ff551c0fbbb16f63f6f9eb
```

The field's `status` at assembly is `provisional` and, per §4.1, is not
part of the hashed serialisation.

## 5. The assembly function A

### 5.1 Signature

```
Assemble(node_id: NodeId, cut: Cut, params: AssemblyParams) -> Field | AssemblyRefusal
```

In the Rattle kernel the ledger/flow facts at the cut are supplied
explicitly as a `RecordView` (the candidate components readable at the
cut, each with its token estimate, mandatory flag, and superseded-at-cut
flag, plus the reconciler's report at the cut), so the operation's full
signature there is `assemble(view, cut, params)`. The `RecordView` is an
input, never an ambient read: `Assemble` performs no live external reads.

`Assemble` is **read-only** (I1). Its only permitted durable output is
the optional caching of its own output as an assembly artefact (§6.1),
which is insert-only and is not part of the kernel's history/ledger/flow
triple.

### 5.2 Parameters (all pinned, all hashed)

```
AssemblyParams = {
  token_budget: u64,                          // M3: numeric budget for the assembled field
  component_priorities: map kind -> weight,   // M7: eviction order under budget pressure
  assembly_version: string,
}
```

Anything that can change the output must be in `params` or in the cut.
There are no ambient inputs: no wall clock (age is measured in
transitions, §3), no randomness, no live external reads.

### 5.3 The five component groups, in fixed order (M2)

Assembly is an ordered pipeline; the component sequence is part of the
assembly record and reordering is a different assembly. The order is
fixed for every graph and every node:

| # | Group (`kind`) | Contents |
|---|---|---|
| a | `evidence` | One component per landed predecessor of the node: its LAND `evidenceRef`, plus any receipt the predecessor's history cites that the node's own record names as an input. For mesh graphs, certifier receipts; for currents graphs, checkpoint receipts (§10). |
| b | `ledger` | The node's own transition history (as a ref to the history prefix at the cut), the node's snapshot row at the cut, the graph registry entry, and the M17 decision traces of the node's prior assemblies if any exist. |
| c | `flow` | The node's position in the event flow: count of the node's transitions present on the flow at the cut, any flow events for the node's graph with seq beyond the ledger cut (pending/unreconciled flow facts, admitted only flagged as such — via the field's recorded reconciliation status), and the node's subscriptions/announcements state where the graph registry records it. |
| d | `skill` | One component per applicable skill artefact, each pinned by path + hash. A skill whose current hash differs from the hash recorded at the cut is a *different* component (and, post-cut, a supersession — §7). |
| e | `constraint` | The node's recorded task; the open gate question if the node is `gated` or held-from-`gated`; the hold reason + origin if `held`; the graph's `evidence_policy` and any graph policy rows; and the kernel guards that bind this node, cited as Continuum Kernel SPEC section refs with the SPEC version. |

Within a group, components sort by `component_id` (lexicographic).
`component_id = kind ++ "/" ++ key` — never a timestamp or a counter, so
ids are reproducible.

**Admission and budget (M3, M7).** Assembly proceeds group by group in
the order above. Mandatory components — the node's own history and
snapshot (b), its task and any open gate question / hold reason (e) —
are admitted unconditionally; a field without them is not a field.
Remaining components are admitted in group order while the running token
estimate fits `params.token_budget`; on overflow, eviction removes
lowest-`component_priorities`-weight first, deterministically, ties
broken by `component_id` (the Rattle kernel evicts, among equal weights,
the lexicographically largest `component_id` first, and never evicts a
mandatory component or a component whose weight is not lower than the
incoming component's weight when the incoming component is the one that
does not fit — in that case the incoming component is not admitted).
Every eviction and every non-admission is written into the field's
`decision_trace` (§9). An assembly that cannot fit its mandatory
components inside the budget is an `AssemblyRefusal` with reason
`budget_below_mandatory` — a named refusal, never a silently truncated
field. A candidate whose provenance does not resolve at the cut, or that
was already superseded at the cut, is not admitted (trace-recorded as
`not_admitted`).

### 5.4 Admissibility and candidate sets

An assembly is **admissible** iff: (i) it was produced by `Assemble` at a
stated cut with stated params; (ii) provenance is total (§2.1); (iii) all
mandatory components are present; (iv) the budget check passed; (v) no
component was, *at the cut*, already superseded; (vi) its reconciliation
status is recorded (any of the three values — admissibility does not
require `reconciled`; settlement is a stronger property, §8).

The set of admissible assemblies of a node at a cut is the node's
**candidate set**. Candidate sets arise because different cuts, different
params, or different pinned skill versions legitimately produce
different fields for the same node — D9 as a discipline: the candidate
set is carried explicitly, never silently collapsed to whichever
assembly happened to run first.

### 5.5 Determinism claim — precise statement and limits

**Claim.** For fixed `(node_id, cut, params)` and a fixed
`assembly_version`, `Assemble` returns a byte-identical canonical field
serialisation, and therefore the same `assembly_id`, on every run, on
every conforming implementation (Rattle kernel, Elixir twin).

**Limits.** (1) *Recorded facts only* — a fact that exists only outside
the record is either excluded or must first be written as a receipt /
recorded artefact; assembly never reaches outside the record to "check".
(2) *No generation inside A* — summarisation/compression (M5) and
key-value extraction (M6) are not performed by `Assemble`; their outputs
enter only as pre-existing receipted artefacts via group (a). (3) *No
similarity retrieval in core A* — resonance-scored retrieval (M8) is
excluded from core assembly; a future extension may add an M8-selected
component group only if the score function, threshold, and the full
scored candidate list are recorded in the decision trace and pinned in
`params`. (4) *Flow facts at a cut are as-observed* — determinism is
*replay from the recorded cut*, not *re-observation luck*.

### 5.6 Relation to the source model's c₁..c₆

The W1 source model is `C = A(c₁,…,c₆)`: c₁ Instructions, c₂ Knowledge,
c₃ Tools, c₄ Memory, c₅ State, c₆ Query. Spacetime's A keeps the shape —
a typed, ordered, budgeted, validated assembly function (M1+M2+M3) — and
re-grounds every component in ledger/flow facts: c₁ splits to (e)
`constraint` (recorded task) and (d) `skill` (procedural artefacts); c₂
narrows to (a) `evidence` (evidence-backed knowledge only; unreceipted
knowledge is inadmissible); c₃ becomes (d) `skill` (skill artefacts by
hash, not a tool-name list); c₄ becomes (b) `ledger` (the node's
transition history, snapshot, and prior decision traces — no
conversational memory, no on-the-fly summarisation; the cut *is* the
window, stated in transitions rather than turns); c₅ splits to (b)
`ledger` (durable state) and (c) `flow` (moving state) — the split the
reconciler's ledger/flow distinction requires; c₆ becomes (e)
`constraint` as the node's recorded task (a field must be replayable
after the requester has left). In one line: the source model assembles a
prompt for a model call; Spacetime assembles a provenance-complete
working set for a phase, from a ledger prefix, and every component must
resolve to a recorded fact.

## 6. Collapse

D9 (MODEL) is the discipline: a node's context stays provisional — a
candidate set of admissible assemblies — until an *observation* fixes
one. Spacetime's observations are the Continuum Kernel's own recorded
events. Collapse is a record about a kernel transition, written by the
Spacetime layer, keyed to that transition's seq.

### 6.1 The assembly artefact

`Assemble` is pure (§5.1); its output becomes durable only when recorded
as an **assembly artefact**: a row in `continuum_spacetime_assemblies`
(§11) carrying the full canonical `Field`, insert-only, keyed by
`assembly_id`. Recording an assembly is idempotent — the same
`assembly_id` is the same field, so a second record attempt is a no-op
that returns the existing row. Assemblies that are never collapsed may
remain unrecorded; an assembly that *is* collapsed, audited (M12), or
cited by another field's decision trace must be recorded.

### 6.2 The collapse record (storage)

Storage, two parts, both insert-only:

1. **A receipt** in `continuum_receipts` (baseline table): `tool:
   "spacetime.collapse"`, `outcome: "gate" | "land"`, `detail` citing
   `assembly_id`, `cut_hash`, `transition_seq`, and for land collapses
   the LAND `evidenceRef` it is bound to.
2. **A row** in `continuum_spacetime_collapses` (§11) carrying the full
   `CollapseRecord`. The receipt's `detail` cites the row id; the row
   cites the receipt id (`collapse_receipt_id`).

An assembly artefact (§6.1) for the collapsed field must exist or be
written in the same operation, so a collapse never points at a field
that exists nowhere.

### 6.3 Gate collapse

- **On `GATE` (active → gated):** after the kernel transition (Continuum
  Kernel SPEC §6 order, unchanged), the assembly that was the node's
  working field when the gate was raised — or, if several were
  admissible, the one the driver designates from the candidate set
  (designation is itself recorded in the decision trace) — is fixed by a
  `kind: "gate"` CollapseRecord keyed to the GATE transition's seq,
  carrying the gate `question` verbatim. The field's derived status
  becomes `gate_collapsed`. **Meaning:** the gate decision is a decision
  *about that field* — a specific, hash-identified context.
- **`GATE_APPROVE` / `GATE_REJECT`:** no new collapse. The verdict
  applies to the gate-collapsed assembly. If the field has gone stale
  since the gate collapse, the verdict still stands as a verdict on the
  collapsed field, but the node may not proceed to LAND on that field
  (§6.4); it must re-assemble and, if the gate question is implicated by
  the change, be re-gated by the ordinary kernel path.
- **`HOLD` / `BLOCK` from `gated`:** the collapse row is keyed to the
  GATE seq and is untouched by the hold. **`RESUME`** returns the node
  to `gated` with question *and* collapsed field intact (the staleness
  check applies at LAND time, not at resume time).
- **No collapse is ever written for `ACTIVATE`, `RESUME`, or
  `REPROPOSE` transitions.** A `REPROPOSE` supersedes the node's prior
  gate collapse in the audit view (the collapse row remains; supersession
  is a computed view, never an edit — §7.2, I8).

### 6.4 Land collapse — the terminal measurement, stated exactly

A `LAND` transition collapses:

1. **The node's candidate set to exactly one assembly** — the assembly
   whose `assembly_id` is named in the `kind: "land"` CollapseRecord
   written in the same driver operation as the LAND, keyed to the LAND
   transition's seq, and bound to the LAND's `evidenceRef` (recorded
   verbatim in the record).
2. **At the LAND's cut** — the collapsed field's cut must include the
   LAND transition itself as the node's final seq, and the field must be
   **current** (§3) and **settled** (§8) at that cut. A
   Spacetime-conformant driver refuses to drive a LAND whose designated
   field is stale or divergent: a named refusal in the run record, never
   a mirrored transition (a Spacetime-layer driver rule; it does not
   amend the kernel's LAND guard, §1).
3. **Permanently, for that node.** The collapsed field's derived status
   becomes `frozen`. Since no event exits `landed`, no later assembly,
   supersession, or coupling change can alter it (§7.3).

LAND does **not** collapse: other nodes' candidate sets; any open gate
question on other nodes; the graph's reconciliation status as a whole;
and any ambiguity *inside* the evidence.

Order of operations for a Spacetime-conformant LAND (extending, not
changing, Continuum Kernel SPEC §6): (1) assemble/refresh the field at
the pre-LAND cut and verify current + settled; (2) write the assembly
artefact if absent; (3) resolve the evidenceRef per the kernel driver
rule; (4) run the kernel driver sequence (actor → ledger → flow →
snapshot); (5) write the collapse receipt + collapse row keyed to the
resulting LAND seq, citing the evidenceRef. If step (4) refuses, no
collapse is written.

## 7. Coupled context

Vocabulary: "entanglement" (X3) is the metaphor. The mechanics are a
derived relation over provenance.

### 7.1 The coupling relation (mechanical)

Two nodes are **coupled** at a cut iff their fields at that cut share at
least one `ProvenanceRef` identity — the same receipt id, the same skill
artefact hash, the same policy/constraint artefact, or the same ledger
row — **or** one is a predecessor of the other in the graph (its evidence
appears in the other's group (a)). Provenance identity is the pair
`(kind, id)` together with the artefact `hash` (the Rattle kernel
compares full `ArtefactRef` equality). Formally:

```
Shares(F₁, F₂)   = { p ∈ ProvenanceRefs(F₁) ∩ ProvenanceRefs(F₂) }
Coupled(n₁, n₂)  ⇔ Shares(F_{n₁}, F_{n₂}) ≠ ∅  ∨  n₁ ∈ Predecessors(n₂) ∨ n₂ ∈ Predecessors(n₁)
Dependents(p)    = { n | p ∈ ProvenanceRefs(F_n) at n's current recorded field }
```

`Dependents(p)` is the propagation index: given a changed fact `p`, the
dependent set is computable by scanning recorded assembly artefacts'
component lists for `p`. An index table, if built, is a cache of this
scan, reproducible from the artefacts (§11).

### 7.2 Change and supersession

A coupled fact **changes** in exactly three mechanically definable ways:

1. **Predecessor REPROPOSE** — a predecessor node's history gains a
   `REPROPOSE` (or any subsequent transition) after the dependent's cut:
   transition staleness (§3 cause 1) over the coupling edge
   (`change_kind: "repropose"`).
2. **Receipt supersession** — receipts are append-only and are never
   edited; a receipt is *superseded* when a later receipt exists whose
   `detail` names the earlier receipt id in a `supersedes` field, or
   when a receipt-writing tool issues a correcting receipt under the
   estate's existing receipt conventions (`change_kind:
   "receipt_superseded"`). The supersession relation is itself ledger
   data, discoverable by scan.
3. **Shared constraint / skill change** — a skill artefact's hash at its
   recorded path differs from the hash pinned in the field, or a graph
   policy row is added (policies are insert-only; a "change" is a new
   row for the same policy name with a later seq) (`change_kind:
   "constraint_changed"`).

### 7.3 Re-opening — and the landed-final boundary, stated precisely

When a coupled fact changes, every node in `Dependents(p)` whose field
is recorded is **marked for re-assembly**: a mark is an insert-only row
in `continuum_spacetime_marks` (§11) citing `(node_id, changed
provenance ref, change kind, detected_at_cut)`. Marking is a Spacetime
artefact operation only. "Re-opens" means exactly this, and nothing more:

- The dependent node's previously gate-collapsed or current field is
  henceforth **stale** (§3), so it cannot be landed on (§6.4(2)) until a
  fresh assembly at a current cut replaces it as the designated field.
- **No kernel state changes.** Re-opening sends no event, moves no node,
  clears no gate question, and lifts no hold.
- **Landed nodes are never re-opened, marked, or altered.** Coupling
  propagation is defined over non-landed dependents only:
  `Dependents(p)` for propagation purposes = `{ n ∈ Dependents(p) |
  state(n) ≠ landed }`. A landed node's field is `frozen` (§6.4(3)). If
  a fact inside a landed node's frozen field is later superseded, that
  is an **audit finding** — it changes nothing about the node, its field,
  or its LAND. Corrections to landed work are new nodes, per the
  Continuum Kernel.

## 8. The settled predicate (reconciliation as the settling condition)

Vocabulary: "attractor" (X6) names "the configuration the system settles
into". The mechanics are the Continuum Kernel's reconciler plus one
predicate:

**Definition (settled field).** A field `F` is **settled** iff it was
assembled from a **reconciled prefix**: for every node in `F.cut`, the
three counts agree at the cut —

```
history_count(node) == ledger_count(node) == flow_count(node)   for all (node, seq) ∈ F.cut
```

as reported by the kernel reconciler over exactly that prefix.

- Every field carries its reconciliation status as data (§2.1). A field
  assembled from an unreconciled or unexamined prefix is **provisional
  by construction**: `divergent` and `unknown` fields may be worked
  from, gated on, and held — they may not be landed on (§6.4(2)).
- **Divergence, concretely:** if the reconciler reports `history ≠
  ledger` or `ledger ≠ flow` over the cut, the field records
  `reconciliation: "divergent"` with the three counts, and the field is
  treated as stale-cause-3 (§3) once reconciliation is re-evaluated.
  Divergence does not corrupt the ledger components — group (b) is read
  from the ledger, the truth — it demotes the field's *status*.
- There is no basin, gradient, or stability coefficient anywhere in the
  mechanics. A settled field is not a pin (M13 is not used), and nothing
  in Spacetime scans for attractors (M14 is not used).

## 9. Context rot as field decay, and the countermeasure

D10 (MODEL) names the limit: performance degrades as context grows and
ages. Spacetime's response is mechanical.

### 9.1 Decay, defined

A field's **decay report** (an M12 audit over a recorded field) is the
`DecayReport` of §2.3, with verdict:

- `current` — none of the three staleness causes (§3) fires.
- `stale` — age > 0 or reconciliation changed, but every mandatory
  component still resolves and none is superseded: the field was
  admissible at its cut and its facts are intact; the world has simply
  moved.
- `decayed` — at least one mandatory component is superseded or no
  longer resolves, or the field would fail admissibility (§5.4) if
  evaluated at the current cut. A decayed field is not "old"; it is
  *wrong* — it asserts context that the record no longer supports.

No arbitrary age threshold is used anywhere: staleness/decay are
predicates over the record, not over elapsed time or a magic number of
transitions. M9's exponential strength decay `S(t)=S₀·e^(−λt)` is not
imported: fields have no per-item strength and no wall-clock ageing;
decay here is transition-counted and supersession-based, because those
are the quantities the ledger can prove.

### 9.2 The countermeasure: re-assembly, never carry-forward

- The **only** remedy for a stale or decayed field is **re-assembly**:
  run `Assemble` at the current cut, from the ledger (the source of
  truth), producing a new field with a new `assembly_id`. The old field
  artefact remains, append-only, as history.
- **No residue is carried forward.** Nothing is copied from an old field
  into a new one except what the new assembly independently reads from
  the record at the new cut. There is no "keep the good parts" merge
  step.
- The one thing that legitimately persists across assemblies is the
  **decision trace (M17, narrowed)**: each recorded field's trace is
  itself ledger-side data, and a new assembly's group (b) may cite prior
  traces. This is a trace of *the kernel's own selection decisions*,
  fully observable and replayable. The RSIF taxonomy and any claim about
  traces inside a model's reasoning (X5) are **not** used.

## 10. Continuum-agnostic application

Spacetime is defined over *(graph, node, cut)* and the kernel's
ledger/flow planes, and knows nothing about what a graph means:

- **Plain phase graphs** — components as in §5.3, nothing special.
- **Data Mesh graphs (`data-mesh/<product>`)** — the mesh certifier's
  receipts (`tool: "data-mesh.certify"`) appear as group (a) `evidence`
  components of the `release` node and of any node whose record cites
  them, with provenance = the receipt row. A schema/contract registry
  row appears as a group (e) `constraint` component with provenance =
  the registry row / contract artefact hash. When a new schema version
  node is created, §7 coupling marks every non-landed dependent field
  that pinned the old schema hash, via `Dependents(contract_ref)`.
- **Event Currents graphs (`event-currents/<stream>`)** — checkpoint
  rows (`continuum_current_checkpoints`) and checkpoint-verifier
  receipts (`tool: "event-currents.checkpoint"`) appear as group (a)
  `evidence` components of the `epoch` node they prove, and the
  subscription's last proven checkpoint appears as a group (c) `flow`
  component of the subscription node. A `HOLD` whose reason carries a
  checkpoint leaves that checkpoint visible in group (e) via the hold
  reason.

The sibling designs need **no change**, and Spacetime adds no
mesh-specific or currents-specific component kind. If a future
continuum's facts cannot be expressed as receipts, ledger rows, flow
facts, skill artefacts, or constraints, that is a finding about that
continuum, to be raised as a design question, not silently absorbed by a
sixth component group.

## 11. Artefacts and storage (additive only)

Ledger schema discipline (Continuum Kernel SPEC §9): nothing existing
is altered; new tables only, all insert-only.

| Table / artefact | Status | Contents |
|---|---|---|
| `continuum_graphs`, `continuum_transitions`, `continuum_receipts`, `continuum_snapshots` | **Baseline** — kernel tables | All transitions, evidence and collapse receipts, snapshots — transitions written only through the kernel driver |
| `continuum_graph_policies` | **Baseline** (Learning Continuum store) | Graph evidence policies, read as group (e) components |
| `continuum_spacetime_assemblies` | **New (W3/W4)** | One row per recorded field: `assembly_id` (PK), `graph_id`, `node_id`, `cut_json`, `cut_hash`, `params_hash`, `assembly_version`, `reconciliation`, `field_json` (canonical serialisation), `recorded_at` — insert-only; same `assembly_id` re-insert is a no-op |
| `continuum_spacetime_collapses` | **New (W3/W4)** | One row per collapse: `collapse_id` (PK), `node_id`, `graph_id`, `kind`, `assembly_id`, `transition_seq`, `question`, `evidence_ref`, `collapse_receipt_id` — insert-only |
| `continuum_spacetime_marks` | **New (W3/W4)** | One row per re-assembly mark: `node_id`, `changed_provenance_ref`, `change_kind` (`repropose` \| `receipt_superseded` \| `constraint_changed`), `detected_at_cut_json` — insert-only; marks are never cleared by edit, only superseded in the audit view by a later recorded assembly at a cut ≥ the mark's cut |
| Coupling index (if built) | **New, optional cache (W4)** | `provenance_ref → [node_id]` derived from `continuum_spacetime_assemblies`; must be reproducible by full scan (§7.1); never a source of truth |

DDL for the three new tables is in `storage.sql` beside this
specification. Flow: **no new stream, no new subjects.** Fields,
assemblies, collapses and marks are never published on
`continuum.machine.*`.

## 12. Kernel operations (normative signatures)

Exactly the operations of W2 §15. All are read-only except where stated.
The Rattle kernel models the three insert-only tables with an in-memory
`ArtefactStore` whose methods enforce the same insert-only / idempotence
rules; the W4 host twin maps the same operations onto the real tables
(§11). Operation names in Rattle are the snake-case forms of these names.

| Operation | Signature | Guards / behaviour |
|---|---|---|
| `Assemble` | `(node_id, cut, params, record_view) -> Field \| AssemblyRefusal` | Read-only (I1). §5.3 admission/budget; refusal `budget_below_mandatory` when mandatory components cannot fit; refusal `missing_mandatory` when a mandatory component is absent from the record at the cut. |
| `RecordAssembly` | `(store, field) -> RecordOutcome` | Idempotent insert (§6.1): `inserted`, or `already_recorded` returning the existing row. Never overwrites (I8). |
| `CollapseAtGate` | `(store, field, gate_transition{seq, question}, receipt_id) -> CollapseRecord \| CollapseRefusal` | Field must be recorded (§6.2); `question` is carried verbatim from the GATE payload (I4); writes the `spacetime.collapse` receipt record + collapse row (§6.2). |
| `CollapseAtLand` | `(store, field, land_transition{seq, evidence_ref}, current_view, receipt_id) -> CollapseRecord \| CollapseRefusal` | Field must be recorded; field must be **current** (§3) and **settled** (§8) at the LAND cut (I5); `evidence_ref` must be in the canonical `ledger://receipts/<id>` form and is carried verbatim (I4). Named refusals: `stale_field`, `not_settled`, `bad_evidence_ref`, `field_not_recorded`, and (both collapse operations) `duplicate_collapse` when a collapse with the same deterministic `collapse_id` already exists. If the kernel LAND transition itself refuses, no collapse is written (§6.4). |
| `PropagateChange` | `(store, change{provenance_ref, change_kind, detected_at_cut}, landed_nodes) -> [Mark]` | Scans recorded assemblies for `Dependents(p)` (§7.1); writes one mark per non-landed dependent (I6); landed nodes are never marked. |
| `DecayReport` | `(field, evaluated_at_cut, current_view) -> DecayReport` | Read-only audit (§9.1). `current_view` supplies present seqs, per-component resolution/supersession, mandatory component ids, and the re-evaluated reconciliation status. |
| `IsSettled` | `(field, reconciler_counts) -> bool` | §8: `field.reconciliation == "reconciled"` and history == ledger == flow for every node in `field.cut`. |

`CollapseAtGate` / `CollapseAtLand` are one operation family with a
`kind` parameter in the design; the Rattle kernel implements them as two
functions sharing the record construction, behaviour identical to the
design either way (W2 §15 implementer's choice).

## 13. Invariants (normative)

- **I1.** `Assemble` writes no transition, publishes no flow event,
  mutates no node.
- **I2.** Every component has exactly one provenance, and it resolves at
  the cut.
- **I3.** `assembly_id` is a pure function of the canonical field content.
- **I4.** A collapse record exists only keyed to a real GATE or LAND
  transition seq, and cites that transition's question/evidenceRef
  verbatim.
- **I5.** No LAND collapse cites a stale or non-settled field.
- **I6.** Coupling marks are never created for landed nodes; frozen
  fields never change (byte-level).
- **I7.** Re-assembly reads only the record at the new cut; the sole
  cross-assembly citation is decision traces in group (b).
- **I8.** All Spacetime tables are insert-only; every
  "superseded"/"cleared" notion in this design is a computed view over
  append-only rows.
- **I9.** No state, event, component kind, or table column beyond those
  named here is introduced by an implementation; extensions are design
  changes, not implementation choices.
- **I10.** Canonical serialisation is shared: the test vector of §4.2 is
  checked into both implementations and must pass in both (the concrete
  form of S1).

## 14. Conformance — S-series [PROPOSED]

**Scheme: a separate S-series (S1–S8), not K18+.** K1–K10 are the
Continuum Kernel's kit; numbering Spacetime's checks as K18+ would imply
they are next in the kernel kit's own sequence — precisely the
layer/fork confusion §1 forbids. Every check below is **[PROPOSED]**, is
stated against recorded ledger + flow + Spacetime artefacts only, and is
mechanically testable. Kernel checks **K1–K10** continue to apply in
full to any graph Spacetime is used over; Spacetime neither replaces nor
re-runs them under its own numbering.

- **S1 — Assembly determinism [PROPOSED].** For a recorded assembly
  artefact, re-run `Assemble(node_id, cut, params)` and compare canonical
  serialisations: byte-identical, same `assembly_id`. Run against both
  the Rattle kernel and the Elixir twin on the same cut: three-way
  agreement (recorded, Rattle, Elixir) required. The §4.2 test vector is
  the minimal concrete case.
- **S2 — Provenance completeness [PROPOSED].** For every recorded field
  in the test graph: every component has a `provenance` that resolves,
  and mandatory components are present. Any unresolved provenance fails
  the check.
- **S3 — Collapse recorded for LAND [PROPOSED].** For every `landed`
  node in the test graph: a `kind: "land"` CollapseRecord exists keyed
  to the LAND transition's seq, its `evidence_ref` equals the LAND
  event's `evidenceRef` verbatim, its collapse receipt resolves, and the
  collapsed field was `current` and `settled` at the LAND cut. For every
  `gated` node that has ever gated: a `kind: "gate"` collapse exists
  keyed to the most recent GATE seq, with `question` equal to the GATE
  payload's question verbatim.
- **S4 — Coupling propagation [PROPOSED].** Supersede a shared receipt,
  then verify (i) a re-assembly mark exists for every non-landed node
  whose recorded field cites the superseded receipt, (ii) no mark
  exists for any landed node citing it, and (iii) every marked node's
  previously designated field now evaluates `stale` under §3. Repeat
  with a predecessor REPROPOSE in place of the supersession.
- **S5 — Settled requires reconciled prefix [PROPOSED].** No recorded
  field carries `reconciliation: "reconciled"` unless the reconciler's
  report over that field's exact cut shows history == ledger == flow
  for every node in the cut; and no land collapse cites a field whose
  recorded status is `divergent` or `unknown`.
- **S6 — Decay and re-assembly [PROPOSED].** Take a recorded field,
  advance a coupled predecessor by one transition, and verify the decay
  report (§9.1) fires the correct cause(s) with the correct
  `age_transitions`; then re-assemble at the new cut and verify (i) the
  new field's components are exactly those readable from the record at
  the new cut (no component present whose provenance is the *old field
  artefact itself*, decision-trace citations in group (b) excepted), and
  (ii) the old field artefact is unchanged.
- **S7 — Landed field frozen [PROPOSED].** After a node lands, apply
  every coupling change in §7.2 that touches its frozen field's
  provenance set: verify the frozen field artefact, the collapse
  record, and the node's history are byte-identical before and after,
  and that the changes produced marks only on non-landed dependents.
- **S8 — Continuum-agnostic application [PROPOSED].** Run S1–S3 scoped
  to one `data-mesh/…` graph and one `event-currents/…` graph: mesh
  certifier receipts and currents checkpoint receipts/checkpoint rows
  must appear as group (a)/(c) components with resolving provenance,
  using the same five component kinds and no continuum-specific
  extension.

## 15. Versioning

- This specification: semver. A change to §2, §5.3, §12 or §13 is a
  major bump.
- `assembly_version` is carried in every field and in
  `continuum_spacetime_assemblies`; an implementation that changes the
  canonical serialisation or the admission rules changes
  `assembly_version`.
- Storage schema: additive only within a major spec version, per
  Continuum Kernel SPEC §9. Breaking schema changes are new tables,
  never altered columns.
- The Rattle kernel package is `spacetime` 1.0.0 (this specification).

## 16. Labelling compliance and the one dispute

Compliance: every concept used above carries its W1 label at or below
its labelled strength — assembly/ordering/budget/pruning/snapshot-audit/
decision-trace as operations (M1, M2, M3, M7, M12, M17);
defer-collapse, reader-named context, and rot-as-limit as disciplines
(D9, D8, D10); field/superposition/entanglement/collapse/attractor as
vocabulary only (X4, X1, X3, X1, X6). M8 and M9 are MECHANICS
deliberately *not* used in core assembly (§§5.5, 9.1) — a narrowing, not
a dispute. M13/M14 are not used: the settled predicate (§8) is a
reconciler-report check, not a pin.

**Dispute (carried from W2 §16, flagged rather than resolved
silently).** *Gate collapse (§6.3)* treats the GATE event as the
observation that fixes a field. W1 labelled observer-dependent
actualisation (D8) and defer-collapse (D9) as MODEL — disciplines, not
operations. This specification composes them with MECHANICS that *are*
labelled (M1 assembly, M12 snapshot/audit, M17 decision trace, and the
kernel's own GATE event) to produce a concrete recording operation. The
position: the operation is fully mechanical (a receipt + a row, keyed to
a real transition), and the MODEL concepts contribute only the *rule* for
when to record — which is exactly what MODEL licences. If the W1 map's
owners judge that "an observation fixes a context" is itself a mechanics
claim stronger than D8/D9 licence, the dispute stands recorded here for
their ruling; nothing else in this specification depends on the stronger
reading, and §6 stands mechanically even if the quantum-semantics
framing is struck from it entirely.
