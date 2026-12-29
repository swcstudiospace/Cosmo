# CognitiveOS Kernel — Specification

**CognitiveOS Kernel spec version: 1.0.0**
Home: `~/workspace/programmes/cognitiveos-superposition-continuum/kernel/`
Normative design source: `../.planning/phases/wave2-cognitiveos-design.md`
(W2). Concept labels are inherited from
`../.planning/phases/wave1-transfer-map.md` (W1) and are never upgraded:
MECHANICS concepts may become operations; MODEL concepts are stated as
disciplines/rules; METAPHOR concepts survive as vocabulary only.

## 1. Scope and relation to BOTH kernels

The Continuum Kernel (Continuum Kernel SPEC 1.0.0, phase machine 1.1.0)
answers: *what state is this node in, and what recorded transition moved
it there?* The Spacetime Kernel (Spacetime Kernel SPEC 1.0.0) is the peer
context layer over it: *what context does this phase work from?*
CognitiveOS is a second **peer layer above both kernels** and answers a
third question: *which state will this node emerge into, and on what
recorded evidence?*

- CognitiveOS adds **no state and no event** to either kernel. The five
  states (`proposed`, `active`, `gated`, `held`, `landed`) and the nine
  events of Continuum Kernel SPEC 1.0.0 are untouched; Spacetime SPEC
  1.0.0 is unmodified in every particular — no field, component kind,
  collapse field, or S-check is altered.
- Between observation points the tracked entity for a node is not a
  single anticipated state but a **superposition** (M1, MECHANICS): a
  weighted set of candidate emerged states, each branch carrying
  evidence mass. A state **emerges** only when the superposition
  collapses at a kernel observation point: a GATE or a LAND transition
  (M4, D1).
- Emergence is a **record about** a GATE or LAND transition, keyed to
  that transition's `seq`. It is never a tenth event.
- CognitiveOS and Spacetime are **peers, not parent and child** (W2
  §7.2): Spacetime fields do not contain superpositions, superpositions
  do not contain fields. The only contact points are shared types (§2),
  the collapse/emergence citation (§2.3), the coupling relation (§7),
  and the settled clause of the LAND requirement (§5.3).
- A host may run either layer without the other. CognitiveOS never
  *requires* Spacetime, and Spacetime never requires CognitiveOS.
- The reconciler (history == ledger == flow) is the Continuum Kernel's
  proof. CognitiveOS consumes its reports via Spacetime's settled
  predicate where a field is present, and changes nothing in it.
- CognitiveOS's additional LAND requirement (current + settled
  superposition, §5.3) is a **driver-layer rule for
  CognitiveOS-conformant hosts**. It does not amend the Continuum
  Kernel's LAND evidence guard (Continuum Kernel SPEC §4.1/§5), which
  continues to apply in full and unchanged, exactly once, at the kernel
  transition.

Vocabulary discipline, stated once: "superposition" (X1), "collapse"
(X1), "wave function" (X1), "consciousness" (X4) and "Omega Point" (X3)
are **vocabulary**. Every operation in this specification is built only
from W1 MECHANICS — superposition representation (M1), forking (M2),
evidence accrual (M3, with the update rule the source never gave,
defined in §4.1), collapse records (M4), branch retention /
re-superposition (M5), structured record metadata (M17, narrowed to the
decision trace), and the concentration measures (M24) — plus baseline
Continuum Kernel and Spacetime machinery. MODEL concepts appear only as
rules (D1: defer collapse; D2/D4: thresholds and adopted constants are
decisions, not findings). No Hilbert space, no wavefunction equation, no
consciousness quantity, and none of the X7 dominance dimensions (truth /
beauty / power / oath-debt) appears anywhere in this specification.
M6–M16 and M18–M23 are not used by the core layer; §13 accounts for each
family explicitly rather than letting silence imply adoption.

### 1.1 The one-sentence mechanics

A superposition is opened for a node (M2), evidence accrues against its
branches under one deterministic update rule (M3, §4.1), and at a GATE
or LAND transition — and nowhere else (D1) — an emergence record (M4)
fixes one branch as the emerged state; non-emerged branches are
retained in that record (M5) and a later REPROPOSE re-superposes them
(§5.4).

## 2. Core types

Language-neutral; the Rattle kernel in `src/` and the W4 Elixir twin
render these field-for-field. Enum values are normative strings,
identical in both implementations. Types reused from the kernels are
imported, not redefined: `GraphId`, `NodeId`, `Seq`, `Cut`, `CutHash`,
`Hash`, `ReceiptRef`, `ArtefactRef`, `ProvenanceRef` have exactly their
Spacetime SPEC §2 meanings, and canonical serialisation is Spacetime
SPEC §4 wholesale (§8.2).

```
KernelState   = "proposed" | "active" | "gated" | "held" | "landed"
                // the Continuum Kernel's five states, unmodified;
                // a branch's candidate is drawn from this set only

Weight        = u64        // fixed-point share, §3.1: SCALE = 1_000_000_000,
                           // a branch weight w means the share w / SCALE

Factor        = { num: u64, den: u64 }   // num >= 1, den >= 1, num != den
                // a rational likelihood multiplier (§4.1); num > den
                // supports its branch, num < den opposes it

EvidenceItem = {
  evidence_id: string,          // deterministic: "ev/" ++ receipt-or-artefact id
  target_branch_id: string,     // exactly one branch (§4.1)
  factor: Factor,               // the item's whole numeric effect
  provenance: ProvenanceRef,    // exactly one; provenance is total (I3)
  kind: "receipt" | "artefact" | "emergence" | "coupling",
  note: string | null,          // human context; never an input to any rule
}

Branch = {
  branch_id: string,            // deterministic: superposition_id ++ "/" ++ slug
  candidate_state: KernelState, // the state this branch proposes the node
                                // emerge into at the next observation point
  label: string,                // the interpretation/approach, recorded text
  weight: Weight,               // current share; history is in snapshots (§8.1)
  evidence: [EvidenceItem],     // every item that has ever targeted this
                                // branch in this superposition, in accrual order
}

SuperpositionStatus = "open" | "gate_emerged" | "land_emerged" | "resuperposed"
                // a DERIVED view (§2.2), never stored mutable state

Superposition = {
  superposition_id: string,     // deterministic: node_id ++ "#s" ++ generation
  graph_id: GraphId,
  node_id: NodeId,
  generation: u64,              // 1 at OpenSuperposition; +1 per ReSuperpose
  supersedes: string | null,    // superposition_id this one re-superposes, else null
  opened_at_cut: Cut,           // the ledger prefix this superposition was opened at
  opened_seq: Seq,              // seq of the node's transition current at opening
  branches: [Branch],           // sorted by branch_id; never empty; §3.2
  status: SuperpositionStatus,  // derived view — see §2.2
}
```

### 2.1 EmergenceRecord — the collapse record for a superposition (M4)

```
EmergenceKind = "gate" | "land"

DecisionTraceEntry = {          // M17 narrowed, mirroring Spacetime §2.1
  entry_kind: "emerged" | "not_emerged" | "designated" | "restored",
  branch_id: string,
  weight_at_emergence: Weight,
  reason: string,
}

EmergenceRecord = {
  emergence_id: string,         // deterministic: node_id ++ "@" ++ transition_seq
                                //   ++ ":emerge:" ++ kind
  superposition_id: string,
  node_id: NodeId,
  graph_id: GraphId,
  kind: EmergenceKind,
  transition_seq: Seq,          // seq of the GATE or LAND transition this
                                //   record is keyed to — never a tenth event
  emerged_branch_id: string,
  emerged_state: KernelState,   // = the emerged branch's candidate_state,
                                //   verbatim; consistency-checked in §5.2/§5.3
  question: string | null,      // kind="gate": the GATE payload's question, verbatim
  evidence_ref: ReceiptRef | null, // kind="land": the LAND payload's
                                //   evidenceRef, verbatim
  weights_at_emergence: [ { branch_id: string, weight: Weight } ],
                                // the full pre-emergence distribution,
                                // sorted by branch_id — the record M4 requires
  decision_trace: [DecisionTraceEntry],
                                // one entry per branch, emerged and
                                //   non-emerged alike (§5.5)
  spacetime_collapse_id: string | null,   // §2.3
  spacetime_assembly_id: Hash | null,     // §2.3
  emergence_receipt_id: string, // receipt row written per §5.1
}
```

### 2.2 Superposition status is a derived view

Mirroring Spacetime SPEC §2.2: superposition artefacts are insert-only
and byte-stable, so `status` is **not** stored mutable state and is
**not** an input to any hash in this specification. It is derived from
the record:

- `open` — no emergence row cites this `superposition_id`;
- `gate_emerged` — a `kind: "gate"` emergence row cites it and no
  `kind: "land"` row does;
- `land_emerged` — a `kind: "land"` emergence row cites it;
- `resuperposed` — a later superposition exists whose `supersedes`
  names this one. (A superposition may be both `gate_emerged` and
  `resuperposed` at different readings; implementations expose the
  strongest applicable reading in the order land_emerged >
  resuperposed > gate_emerged > open, and the underlying rows are the
  truth.)

`land_emerged` is a *superposition* status, never a node state. There
is no sixth Continuum Kernel state, and no branch is ever a node state
until an emergence record keyed to a real transition says so.

### 2.3 Relation to Spacetime's CollapseRecord — stated exactly

When both layers are present over the same node, a GATE or LAND
transition may carry **two** records, and they are about different
things:

| | Spacetime `CollapseRecord` | CognitiveOS `EmergenceRecord` |
|---|---|---|
| Fixes | the **field** — which context the decision was made in | the **branch** — which candidate state emerged |
| Keyed to | the GATE/LAND transition's `seq` | the **same** transition's `seq` |
| Carries | `assembly_id`, `cut`, question / evidenceRef | full branch-weight distribution, emerged branch, per-branch dispositions, question / evidenceRef (verbatim, same source payload) |
| Receipt | `tool: "spacetime.collapse"` | `tool: "cognitiveos.emergence"` |

Composition rules (normative):

1. **Neither record contains the other's payload.** The emergence
   record cites the Spacetime collapse by `spacetime_collapse_id` and
   the field by `spacetime_assembly_id`; the Spacetime record does not
   cite the emergence record (Spacetime SPEC is unmodified, §1).
2. **Write order** in a both-layers driver operation: kernel
   transition (Continuum Kernel SPEC §6 order, unchanged) → Spacetime
   collapse (Spacetime SPEC §6.4 order) → CognitiveOS emergence, citing
   the collapse just written. If the kernel transition refuses, neither
   record is written. If the Spacetime collapse refuses, no emergence
   is written in a both-layers host (the emergence would cite a
   collapse that does not exist).
3. **CognitiveOS-only hosts:** `spacetime_collapse_id` and
   `spacetime_assembly_id` are `null`; every other rule in this
   specification applies unchanged.
4. **No double-counting of the guard.** Both records cite the GATE
   question / LAND evidenceRef verbatim from the same kernel payload.
   The kernel's LAND evidence guard (Continuum Kernel SPEC §4.1)
   applies once, at the kernel transition; neither layer re-runs it as
   its own guard (§5.3 adds a *driver-layer* requirement of
   CognitiveOS's own, exactly as Spacetime §6.4 does).

## 3. Representation invariants

### 3.1 Canonical numeric form — fixed-point integers (decision)

**All weights are fixed-point integers.** `SCALE = 1_000_000_000`
(10⁹). A branch weight is a `u64` in `[0, SCALE]`; the branch set's
weights sum to **exactly** `SCALE` at every recorded snapshot (I1).
Weights are serialised as unsigned decimal integers under the adopted
canonical serialisation (§8.2) — never as decimal strings, never as
binary floating point.

Justification, stated for the cross-implementation requirement (W3
Rattle, W4 Elixir, byte-agreement): integer arithmetic is exact and
identical in both languages; rationals would require a canonical
reduction rule at every step (and a stored numerator/denominator pair
per branch, doubling the surface a replay must reproduce); binary
floating point is not byte-stable across languages and rounding modes.
Fixed-point at 10⁹ gives nine decimal digits — far finer than any
evidence factor in §4.1 can meaningfully distinguish — while keeping
every intermediate product inside exact integer arithmetic (§4.1,
step 1, uses arbitrary-precision integers, which both implementation
languages provide natively or by standard library). Measure outputs
(§6) are likewise fixed-point integers, at their own stated scales.
**No floating-point value appears anywhere in the weights or measures
paths of a conforming implementation.**

### 3.2 Branch-set invariants

- **Normalisation.** At opening, after every evidence accrual, and at
  every emergence, the recorded weights sum to exactly `SCALE`. There
  is no recorded state of a superposition in which they do not (I1).
  Renormalisation is part of the update rule (§4.1, step 2), never a
  separate repair pass.
- **No silent branch loss (M5).** A branch leaves the live branch set
  only by a recorded operation, and in this specification there is
  exactly one such operation: emergence (§5), which does not delete
  the branch — it records its disposition in the emergence record's
  decision trace and retains its full record (weights, evidence) in
  the superposition artefact. There is no prune, merge, or
  garbage-collection operation over branches. A branch whose weight
  reaches 0 under the update rule **remains** a branch, with weight 0
  and its evidence intact; zero weight is a value, not a deletion.
- **Provenance totality (I3).** Every `EvidenceItem` carries exactly
  one `provenance`, and it must resolve at the cut at which the item
  is accrued. An accrual naming an unresolvable provenance is refused
  (§9, `unresolvable_provenance`). There is no weight-affecting input
  without a provenance ref: no ambient adjustment, no operator
  override, no "prior" entered by hand outside `OpenSuperposition`'s
  recorded seed weights (§4.2).
- **Deterministic identity.** `branch_id`, `superposition_id`,
  `evidence_id` and `emergence_id` are deterministic functions of
  recorded content (node, generation, slug, transition seq) — never a
  timestamp, never a counter outside the recorded generation, never
  random. Replaying the same recorded inputs produces the same ids.
- **Branch order.** Branches are stored and serialised sorted by
  `branch_id` (lexicographic, by Unicode code point). Every tie-break
  in this specification is by `branch_id` in that order (§§4.1, 5.2).

## 4. Evolution rules

### 4.1 The weight-update rule (M3 — the rule the source never gave)

The W1 map is explicit: the source names evidence accrual but gives
**no update rule** — its "bayesian" is a bare attribute (Catalogue
P10) and its dominance score names unmeasured dimensions (X7). The
rule below is therefore a **CognitiveOS construction**, labelled as
such wherever it is cited (see Dispute 2, §13). It is the *only* way
weights change.

**Rule (multiplicative, rational, renormalised).** An
`AccrueEvidence` operation (§9) applies a non-empty batch of
`EvidenceItem`s atomically to an open superposition:

1. **Multiply.** For each branch *i*, compute the exact rational
   unnormalised score
   `Uᵢ = wᵢ × Π (factor.num / factor.den)`
   over exactly the items in the batch targeting branch *i* (items
   target exactly one branch; a branch with no item in the batch has
   the empty product, 1). All arithmetic in this step is exact
   arbitrary-precision rational arithmetic: numerator and denominator
   are kept as integers, never rounded.
2. **Renormalise to fixed point.** Let `T = Σ Uᵢ` (exact rational,
   always > 0: seed weights are positive, §4.2, and factors are
   positive rationals, so no `Uᵢ` sum can reach 0 unless every branch
   was opposed to 0 — impossible, since `wᵢ × Π factors` is 0 only if
   some `wᵢ` was already 0, and then only for that branch; `T = 0`
   would require every branch at 0, contradicting I1 at the previous
   snapshot). Each new weight is `⌊Uᵢ / T × SCALE⌋`, and the rounding
   residue `SCALE − Σ⌊·⌋` (an integer in `[0, n)`) is distributed one
   unit at a time to the branches with the largest fractional
   remainders `Uᵢ / T × SCALE − ⌊·⌋`, ties broken by `branch_id`
   ascending — the **largest-remainder method**, stated in full so
   both implementations round identically.
3. **Record.** The accrual writes one snapshot row (§8.1) carrying:
   the batch's evidence items (with provenance), the resulting full
   weight vector, and the cut at accrual. The weight change *is* this
   record; there is no weight change without one (I4).

Properties, each checkable from the record: the rule is
**deterministic** (same prior weights + same batch ⇒ same result, in
either implementation, byte-for-byte); **replayable** (the current
weights are reproducible by replaying snapshot 0 and every accrual
batch in recorded order); **order-sensitive within the record, and
honest about it** (two batches applied in different recorded orders
may give different results — the record fixes the order, so replay is
never ambiguous); and **input-closed** (the only inputs are recorded
weights and recorded evidence items — no wall clock, no randomness,
no live external read, no ambient input of any kind, mirroring
Spacetime SPEC §5.5's determinism discipline).

*Why multiplicative:* a factor is a likelihood ratio — "this evidence
is num/den times as expected under this branch as under its
alternatives" — which is the weakest honest reading of the source's
"bayesian" label (Catalogue P10): priors are the recorded seed
weights, likelihoods are the recorded factors, the posterior is the
renormalised product. Nothing stronger is claimed; in particular no
factor is a measured probability unless the receipt behind it says
what was measured (D4).

### 4.2 Opening and forking (M2)

`OpenSuperposition` creates generation 1 for a node with 2–9 branches
(M2's source fork range is 3–9 in `SUPERPOSITION.md`; the lower bound
is relaxed to 2 because a two-way candidate set is the minimal honest
superposition, and the range is in any case an adopted parameter, not
a validated constant — D4). Each branch is seeded with:

- a distinct `candidate_state` **or** a distinct `label` under the
  same candidate state (two branches may propose the same kernel
  state for different recorded reasons; they may not be identical in
  both);
- a positive integer seed weight. Seed weights need not sum to
  `SCALE`; they are normalised by the §4.1 step-2 procedure (with all
  factors 1) as snapshot 0. A seed weight of 0 is refused
  (`zero_seed_weight`): a branch born at 0 could never gain weight
  under a multiplicative rule, so admitting one would be a silent
  pre-pruning — exactly what M5 forbids.

A node has **at most one open superposition** at a time (I7). Opening
a second while one is open is refused (`superposition_already_open`);
the path forward is emergence or re-superposition, both recorded.

### 4.3 Which kernel transitions trigger re-evaluation

Re-evaluation means: the superposition's currency is re-checked
against the node's record, and any pending coupling-propagated
evidence (§4.4) is either accrued by a recorded `AccrueEvidence` or
explicitly deferred in a snapshot note. The triggers are exactly:

| Kernel event on the node | Effect on its superposition |
|---|---|
| `ACTIVATE` | None. A superposition may be opened before or after activation; opening is keyed to a cut, not to this event. |
| `GATE` | **Emergence point** (§5.2). Also a re-evaluation trigger: currency is checked as part of the emergence operation. |
| `GATE_APPROVE` | Re-evaluation trigger. The verdict applies to the gate-emerged branch; the superposition (if re-opened work continues — §5.2) is re-checked for currency before any further accrual. No weights change by the verdict itself: a gate verdict is not evidence unless a receipt recording it is accrued as an `EvidenceItem` by a separate recorded operation. |
| `GATE_REJECT` | Re-evaluation trigger, same rule: no automatic weight change. The node is held (origin `gated`); the superposition stays open and untouched. |
| `HOLD` / `BLOCK` | None. The superposition waits in place with the node. Held is not a resolution of anything (Continuum Kernel SPEC §2). |
| `RESUME` | Re-evaluation trigger (currency check only). Resuming into a stale superposition is legal; emerging from one is not (§5.3). |
| `REPROPOSE` | **Re-superposition point** (§5.4). The only backward edge is the only re-opening edge. |
| `LAND` | **Emergence point** (§5.3), terminal for the superposition. |
| Any transition on a **coupled node** (§4.4) | A *candidate* re-evaluation trigger for this node: it makes coupling-propagated evidence *available*; it changes no weight until a recorded `AccrueEvidence` on this node cites it. |

No other event, timer, or process re-evaluates a superposition. In
particular there is no periodic decay of weights: weights do not age
(contrast the Spacetime design's rejection of exponential decay,
Spacetime SPEC §9.1 — the same reasoning applies: the ledger can prove
recorded evidence, not elapsed-time discounting).

### 4.4 Coupling interaction (mechanical)

Vocabulary: "entanglement" is X2 in this programme's map — metaphor,
not transferred as a mechanism. The mechanics are Spacetime's coupling
relation (Spacetime SPEC §7.1), reused, plus provenance sharing:

1. **Coupled nodes** are exactly Spacetime's: two nodes whose fields
   at a cut share a `ProvenanceRef` identity, or stand in predecessor
   relation. CognitiveOS adds no second coupling definition (I9).
2. **What propagates is evidence, never weight.** When a coupled node
   *m* accrues an evidence item whose `provenance` is a shared
   provenance ref, or when *m* produces an `EmergenceRecord`, that
   item / record becomes **available** as evidence for this node *n*.
   Availability changes nothing by itself.
3. **Propagation is a recorded operation on the receiving node.**
   `PropagateCouplingEvidence` (§9) writes, for node *n*, an
   `EvidenceItem` of `kind: "coupling"` (for a shared-provenance item)
   or `kind: "emergence"` (for a coupled emergence record) whose
   `provenance` is the shared ref / the emergence receipt, whose
   `target_branch_id` names a branch of *n*'s open superposition, and
   whose `factor` is stated in the operation's record. The factor is
   **not** derived automatically from the source node's weights: no
   formula in either kernel licenses turning one node's distribution
   into another node's likelihood ratio, so the factor is recorded
   data supplied by the driver/host making the propagation claim,
   citable and auditable like any other factor (D4). The item then
   enters a normal `AccrueEvidence` batch (it may be the whole batch)
   and moves weights only through §4.1.
4. **Landed boundary.** A landed node's superposition is never
   re-evaluated, re-opened, or weight-changed by coupling (I8),
   exactly as its Spacetime field is never re-opened (Spacetime SPEC
   §7.3). Coupling effects on a landed node are audit findings only.
   Corrections are new nodes, per the Continuum Kernel.

## 5. Emergence semantics

### 5.1 The discipline (D1, M4)

Collapse — in this specification, **emergence** — happens **only** at
a GATE or a LAND transition of the node that owns the superposition
(uplift Q3; D1). No other operation writes an `EmergenceRecord`: not
evidence accrual however concentrated the distribution becomes, not a
level readout (§6), not coupling, not a timer. A superposition whose
maximum weight is `SCALE` (full concentration) is still *open* until a
gate or a LAND emerges it; concentration is a measure, not an event
(§6).

Storage, two parts, both insert-only, mirroring Spacetime SPEC §6.2:

1. **A receipt** in `continuum_receipts` (baseline table): `tool:
   "cognitiveos.emergence"`, `outcome: "gate" | "land"`, `detail`
   citing `superposition_id`, `emerged_branch_id`, `transition_seq`,
   and for land emergences the LAND `evidenceRef` it is bound to.
2. **A row** in `continuum_cognitiveos_emergences` (§8.1) carrying the
   full `EmergenceRecord`. The receipt's `detail` cites the row id;
   the row cites the receipt id (`emergence_receipt_id`).

The superposition artefact (§8.1) for the emerging superposition must
exist or be written in the same operation, so an emergence never
points at a superposition that exists nowhere.

### 5.2 Gate emergence

- **On `GATE` (active → gated):** after the kernel transition
  (Continuum Kernel SPEC §6 order, unchanged) and, in a both-layers
  host, after the Spacetime gate collapse (§2.3), the driver emerges
  the superposition: the emerged branch is the **argmax** branch
  (highest weight; ties broken by `branch_id` ascending) unless the
  driver designates a different live branch, in which case the
  designation and its reason are recorded in the decision trace
  (`entry_kind: "designated"` on the emerged branch) — designation is
  recorded data, never a silent override.
- **Consistency check.** The emerged branch's `candidate_state` must
  be `"gated"`. A branch proposing any other state cannot emerge at a
  gate (`candidate_state_mismatch` refusal, §9): the gate's question
  is a question about the gated outcome, and emerging a `landed`
  branch at a gate would claim a terminal result no LAND has
  evidenced.
- **The record** carries the gate `question` verbatim, the full
  pre-emergence weight vector, and one decision-trace entry per
  branch (§5.5). The superposition's derived status becomes
  `gate_emerged`.
- **Meaning, stated plainly:** the gate decision is a decision *about
  that branch under that distribution* — a specific, hash-citable
  superposition, not whatever the weights happen to be when the human
  answers.
- **`GATE_APPROVE` / `GATE_REJECT`:** no new emergence. The verdict
  applies to the gate-emerged branch. After `GATE_APPROVE` the node is
  `active` again and its superposition — if work continues toward a
  LAND — remains the same generation, still open for accrual (a gate
  emergence fixes the branch *for the gate question*; it does not
  consume the superposition). After `GATE_REJECT` the node is held;
  §5.4 governs what happens if it is later reproposed.
- **`HOLD` / `BLOCK` from `gated`:** the emergence row is keyed to the
  GATE seq and is untouched by the hold. `RESUME` returns the node to
  `gated` with question, Spacetime collapse, and emergence record all
  intact.

### 5.3 Land emergence — the terminal emergence, stated exactly

A `LAND` transition emerges:

1. **Exactly one branch** — the branch named as `emerged_branch_id` in
   the `kind: "land"` EmergenceRecord written in the same driver
   operation as the LAND, keyed to the LAND transition's seq, bound to
   the LAND's `evidenceRef` (recorded verbatim). The emerged branch is
   the argmax branch under the §5.2 tie-break, or a designated branch
   recorded as in §5.2.
2. **Consistency:** the emerged branch's `candidate_state` must be
   `"landed"` (`candidate_state_mismatch` otherwise). A superposition
   with no `landed` branch cannot land-emerge; the honest paths are
   accrual toward one or REPROPOSE — never relabelling a branch in
   place (branches are insert-only artefacts, §8.1).
3. **Evidence-guarded, in two layers that do not merge.** (a) The
   kernel guard applies in full and unchanged: the LAND's
   `evidenceRef` must resolve per Continuum Kernel SPEC §4.1/§5 —
   CognitiveOS neither weakens, duplicates, nor re-checks it as its
   own. (b) **CognitiveOS's own driver-layer requirement** (analogous
   to Spacetime SPEC §6.4, and like it an addition at the driver
   layer, never an amendment to the kernel guard): a
   CognitiveOS-conformant driver refuses to drive a LAND emergence
   unless the superposition is **current and settled** at the LAND
   cut, where for a superposition those words mean exactly:
   - *current* — every evidence item recorded against the node at or
     below the cut has been accrued (no recorded-but-unapplied
     evidence exists), and no coupling-propagated item made available
     at or below the cut is pending a recorded accrue-or-defer
     decision (§4.3); and
   - *settled* — if the node also carries a Spacetime field, that
     field is current and settled at the same cut in Spacetime's
     sense (Spacetime SPEC §§3, 8); in a CognitiveOS-only host this
     clause is vacuous.
   Refusal is a named refusal in the run record (`stale_superposition`
   / `unsettled_superposition`, §9), never a mirrored transition. If
   the kernel LAND itself refuses, no emergence is written.
4. **Permanently, for that node.** The superposition's derived status
   becomes `land_emerged`; since no event exits `landed`, no later
   accrual, coupling change, or re-superposition can alter this
   generation. REPROPOSE is impossible from `landed` (the kernel has
   no such edge), so a land-emerged superposition is final in the
   strong sense: its record is the complete history of what was
   considered.

Order of operations for a CognitiveOS-conformant LAND (extending, not
changing, Continuum Kernel SPEC §6 and Spacetime SPEC §6.4): (1)
verify superposition current (+ field current/settled if present);
(2) verify the emerged branch's candidate consistency; (3) write the
superposition artefact / latest snapshot if absent; (4) resolve the
evidenceRef per the kernel driver rule; (5) run the kernel driver
sequence (actor → ledger → flow → snapshot); (6) write the Spacetime
collapse if the host runs both layers; (7) write the emergence receipt
+ emergence row keyed to the resulting LAND seq, citing the
evidenceRef. If step (5) refuses, steps (6)–(7) do not happen.

### 5.4 REPROPOSE re-superposes (M5) — exactly what the new superposition is

`REPROPOSE` (held → proposed) is a kernel transition; CognitiveOS
attaches its re-superposition to it as a record, never as a tenth
event. When a node with a superposition (open or gate-emerged) is
reproposed, `ReSuperpose` (§9) creates the next generation:

- **Branches:** exactly the branch set of the prior generation —
  every branch, emerged and non-emerged alike, with its
  `branch_id`, `candidate_state`, `label`, and full evidence list
  carried by reference to the prior generation's artefact (the new
  generation's artefact cites the prior `superposition_id`; evidence
  items are not copied, they are cited — by reference, never by copy,
  as in Spacetime SPEC §2.1).
- **Weights:** restored to the **weights at the prior generation's
  most recent snapshot** — if the prior generation was gate-emerged,
  the weights at that emergence; otherwise the latest accrual
  snapshot. Restoration is exact (the recorded integers), not a
  re-derivation. Then, any evidence items recorded against the node
  *after* that snapshot and at or below the REPROPOSE cut are applied
  in recorded order through §4.1 as the new generation's first accrual
  batch(es), each producing its own snapshot. If no such items exist,
  snapshot 0 of the new generation *is* the restored vector.
- **What is NOT restored:** any designation. A branch designated at a
  prior gate carries no privilege into the new generation; its
  designation survives only as history in the prior emergence record.
- **Recording:** the new superposition artefact carries `generation =
  prior + 1` and `supersedes = prior superposition_id`; the prior
  generation's derived status becomes `resuperposed`. The
  re-superposition is also noted by a `restored` decision-trace entry
  per branch in the new generation's snapshot 0.
- **A node reproposed with no superposition** simply has none; a
  superposition reproposed from `landed` is impossible (no such
  kernel edge) and any attempt is refused (`node_landed`, §9).

### 5.5 Non-emerged branches at LAND — history, never deletion

At a land emergence, every non-emerged branch receives a
decision-trace entry (`entry_kind: "not_emerged"`) in the
EmergenceRecord carrying its `weight_at_emergence` and a recorded
`reason` (e.g. "argmax was branch X", "designated branch was X",
"candidate_state was held; inconsistent with LAND"). The full branch
records — weights history across every snapshot, complete evidence
lists with provenance — remain in the superposition artefact and its
snapshot rows, insert-only, forever citable. This retained set *is*
the M22-style residue of the emergence in this specification's
narrowed sense: the ledger's own decision trace (compare Spacetime
SPEC §9.2 on M17). The source's name for such retained branches,
"retrocausal ghosts" (X6), is metaphor and appears in no record.
Nothing about a non-emerged branch asserts it was wrong; the record
asserts only that it did not emerge, at that weight, on that evidence.

## 6. Coherence / concentration measures (M24) and the Rainforest readout

### 6.1 The three measures — pure functions of the branch weights

For a recorded weight vector `w = (w₁…wₙ)`, `Σwᵢ = SCALE`, `n ≥ 2`:

- **Concentration** `C = maxᵢ wᵢ` — a `Weight` (fixed-point, scale
  10⁹). `C = SCALE` iff one branch holds all weight; `C = SCALE / n`
  (to rounding) at uniform spread.
- **Normalised entropy** `H ∈ [0, 1]`, output as a fixed-point
  integer at scale 10⁶ (`H_micro`):
  `H = −(Σ pᵢ · ln pᵢ) / ln n`, with `pᵢ = wᵢ / SCALE`, terms with
  `wᵢ = 0` contributing 0. `H = 0` at total concentration, `H = 1`
  at uniform spread. A "coherence" scalar, where one is wanted, is
  defined as `1 − H` — a definition chosen here, not a quantity
  recovered from the source (W1 §3).
- **Effective branch count** `N_eff = 1 / Σ pᵢ² ∈ [1, n]`, output as a
  fixed-point integer at scale 10⁶ (`Neff_micro`), computed by exact
  integer arithmetic: since `Σ pᵢ² = Σ wᵢ² / SCALE²`, we have
  `N_eff = SCALE² / Σ wᵢ²`, hence
  `Neff_micro = round_half_even(10⁶ × SCALE² / Σ wᵢ²)` — one exact
  integer division with round-half-even.
  `N_eff ≈ 1` means the superposition is effectively single-branch;
  `N_eff ≈ n` means genuinely multi-branch.

**Canonical computation of `H` (normative).** Entropy is the one
measure needing a transcendental function, so its computation is
pinned rather than left to each language's `log`: `ln` is computed in
fixed-point integer arithmetic at scale 10¹⁸ by the atanh series —
for `x ∈ (0, 1]`, write `x = m × 2^e` with `m ∈ [1, 2)` (exact: `x`
is the rational `wᵢ / SCALE`, and binary scaling of a rational is
exact), then `ln x = ln m + e · ln 2`, where `ln m = 2 · atanh((m−1)/(m+1))`
is summed as `2 · Σ_{k=0}^{59} z^(2k+1) / (2k+1)` with `z = (m−1)/(m+1)`
in 10¹⁸ fixed point, and `ln 2` is the same series at `z = 1/3`.

**Intermediate rounding (pinned by this specification).** The W2
design pins the series and the scale but not the rounding of
intermediate fixed-point operations; this specification pins them, so
that two conforming implementations agree bit-for-bit:

- `m` is held as the exact rational obtained by scaling the numerator
  and denominator of `x` by powers of two (exact); `m_fixed =
  trunc(m × 10¹⁸)` (integer division truncating toward zero; all
  quantities here are non-negative, so truncation is floor).
- `z = trunc((m_fixed − 10¹⁸) × 10¹⁸ / (m_fixed + 10¹⁸))`.
- The series is evaluated by the recurrence `term₀ = z`,
  `term_{k+1} = trunc(term_k × trunc(z² × 10¹⁸⁻¹… ))` — precisely:
  `z2 = trunc(z × z / 10¹⁸)`, `term_{k+1} = trunc(term_k × z2 / 10¹⁸)`,
  and each summand is `trunc(term_k / (2k+1))`. The sum is
  `2 × Σ summands`, in signed 10¹⁸ fixed point.
- `ln 2` uses the identical series at `z = trunc(10¹⁸ / 3)`.
- `Σ pᵢ · ln pᵢ` is accumulated as `Σ trunc(wᵢ × ln pᵢ / SCALE)` in
  signed 10¹⁸ fixed point (truncation toward zero per term), and
  `H_micro = round_half_even(10⁶ × (−Σ pᵢ ln pᵢ) / ln n)` with
  `ln n` computed by the same routine on the rational `n / 1`.

All intermediate products in this computation fit in signed 128-bit
integers for `n ≤ 9` and `wᵢ ≤ SCALE` (the largest product,
`wᵢ × ln pᵢ`, is below `10⁹ × 21 × 10¹⁸ < 2¹²⁵`); the §4.1 update rule,
whose products are unbounded, uses arbitrary-precision integers
(§4.1 step 1). Measures are **derived views**: they are never inputs
to any hash, never stored as mutable state, and a stored
`CoherenceReport` (§9) is an insert-only snapshot of a computation
over a named snapshot's weights, recomputable at any time (I10).

These measures are CognitiveOS constructions (M24): the source
invokes "quantum coherence" targets of 90% / 95% / >99% with no
quantity or instrument defined (Catalogue P26, §4 of the W1 map).
Nothing here recovers a source measure; these replace the gesture
with arithmetic.

### 6.2 The Rainforest level readout — decided

The W1 map §3 proposed a two-part readout and W2 settled it. **The
readout is two-part**, because dominance and sustained multiplicity
pull in opposite directions on any single scalar, and a one-scalar
rule would label early uncertainty and sustained superposition
identically.

**Inputs** (all recorded data only): the superposition's snapshot
history — the sequence of recorded weight vectors from snapshot 0 to
the current snapshot, each stamped with the cut at which it was
recorded — and the measures of §6.1 computed per snapshot.

**Constants (MODEL, D2/D4 — adopted, not derived).** The thresholds
`0.1 / 0.3 / 0.5 / 0.7 / 0.9` are adopted as cut points on
concentration `C`, exactly as the source lists them and with the W1
map's health warning attached in every citing document: they are
policy constants chosen by CognitiveOS, with no variable, instrument,
or validation behind them in the source corpus. The sustainment
parameters are likewise adopted constants of this specification:
`SUSTAIN_SNAPSHOTS = 5`, `SUSTAIN_TRANSITIONS = 3`,
`NEFF_FLOOR = 2.0` (i.e. `Neff_micro ≥ 2_000_000`),
`OMEGA_NEFF_CEIL = 1.5` (`Neff_micro ≤ 1_500_000`).

**The rule.** Let `C` be the current snapshot's concentration, and
consider the trailing window `W` = the last `SUSTAIN_SNAPSHOTS`
snapshots (the readout requires `|W| = SUSTAIN_SNAPSHOTS`; with fewer
snapshots recorded, sustainment conditions below are false by
definition).

1. **Band** from `C` (thresholds are lower bounds, in fixed point:
   `0.1 → 100_000_000`, etc.): `C < 0.1` → band `none`;
   `[0.1, 0.3)` → `alpha`; `[0.3, 0.5)` → `beta`; `[0.5, 0.7)` →
   `gamma`; `[0.7, 0.9)` → `delta`; `C ≥ 0.9` → `omega_candidate`.
2. **Sustainment of multiplicity** `S_mult` holds iff every snapshot
   in `W` has `N_eff ≥ NEFF_FLOOR` **and** the snapshots in `W` span
   at least `SUSTAIN_TRANSITIONS` distinct node transition seqs
   (their cuts' own-node seqs take at least 3 distinct values). This
   is delta's distinguishing condition: genuine multi-branch
   superposition, *held*, not merely passed through.
3. **Sustained convergence** `S_conv` holds iff every snapshot in `W`
   has `C ≥ 0.9` and `N_eff ≤ OMEGA_NEFF_CEIL`, and `W` spans at
   least `SUSTAIN_TRANSITIONS` distinct own-node transition seqs.
4. **Readout:**
   - if `S_conv` → **`omega`**;
   - else if `S_mult` → **`delta`** (sustainment overrides a lower
     band; if the band is already `delta` it concurs);
   - else if band is `omega_candidate` → **`delta`** (a single
     crossing of 0.9 is concentration, not convergence — omega is
     never awarded for one snapshot);
   - else the band itself (`alpha` / `beta` / `gamma` / `delta`),
     and band `none` reads out as **`none`** (no level claimed; the
     superposition is too diffuse to name a tier for).

**Omega is a horizon, not a crossing (X3).** Even the `omega` readout
above names only *sustained convergence of a recorded distribution* —
five snapshots, three transitions, near-single-branch throughout. It
is not a state, not a capability claim, and not the Omega Point of
the source's framing; the word is retained as the owner's vision
vocabulary for the top of the tiering (D2), and every record carrying
an `omega` readout carries the measures that produced it, so the
claim is never larger than its arithmetic.

**Derived view, never stored state** (mirroring Spacetime SPEC
§2.2): `LevelReadout` (§9) is a pure function of a superposition's
recorded snapshot history. A readout may be recorded as an insert-only
report artefact (§8.1) citing the snapshot seqs it was computed over;
it is never a field on the superposition, never an input to the
update rule, and never a gate on emergence (§5.1: a readout does not
collapse anything, at any level, ever).

## 7. Adds vs stays — against BOTH kernels

| CognitiveOS ADDS (this specification) | BORROWS (uses, unmodified) | NEVER TOUCHES |
|---|---|---|
| The superposition model: `Superposition`, `Branch`, `EvidenceItem`, weights as fixed-point shares (§§2–3) | The five kernel states as the branch candidate vocabulary (`KernelState`) | The five states — no sixth state; `land_emerged` etc. are superposition statuses (§2.2) |
| The weight-update rule (§4.1) and snapshot history | Kernel transitions as the only emergence / re-superposition points (GATE, LAND, REPROPOSE) | The nine events and their payloads/guards — emergence is a record *about* GATE/LAND, never a tenth event |
| Emergence records + the `cognitiveos.emergence` receipt (§5.1) | The kernel LAND evidence guard (Continuum Kernel SPEC §4.1/§5), applied once, at the kernel transition | The kernel guard itself — §5.3(b) is a CognitiveOS *driver-layer* requirement, exactly as Spacetime §6.4 is Spacetime's; neither amends the guard |
| The M24 measures and the two-part Rainforest readout (§6) | Spacetime's `Cut`, `Hash`, `ArtefactRef` / `ProvenanceRef` types and canonical serialisation (§8.2) | Spacetime SPEC in any particular: no field, component kind, collapse field, or S-check is altered |
| Coupling-propagated evidence as recorded `EvidenceItem`s (§4.4) | Spacetime's coupling relation and `Dependents(p)` (Spacetime SPEC §7.1) — reused, not redefined | The reconciler (history == ledger == flow) — CognitiveOS consumes its reports via Spacetime's settled predicate, changes nothing |
| New insert-only tables prefixed `continuum_cognitiveos_` (§8.1) | Spacetime `CollapseRecord` by citation when both layers are present (§2.3) | Driver discipline order (Continuum Kernel SPEC §6) — CognitiveOS steps wrap it (§5.3) without reordering any step |
| C-series conformance checks, all [PROPOSED] (§11) | Hold-origin / RESUME-to-origin semantics — superpositions ride through holds untouched (§§4.3, 5.2) | Append-only integrity, snapshot-as-cache, one-writer-per-node (Continuum Kernel SPEC §4.4–4.5) — CognitiveOS artefacts obey the same rules by construction |
| The driver-layer LAND requirement: current + settled superposition (§5.3(b)) | `continuum_receipts` as the receipt home for emergence receipts (baseline table, baseline discipline) | Any flow subject: CognitiveOS publishes nothing on `continuum.machine.*` (§8.3) |

CognitiveOS and Spacetime are **peer layers over the Continuum
Kernel**. Neither is the other's substrate: Spacetime fields do not
contain superpositions, superpositions do not contain fields, and the
only contact points are the ones named in this specification —
shared types (§2), the collapse/emergence citation (§2.3), the
coupling relation (§4.4), and the settled clause of §5.3(b)(ii). A
host may run either layer without the other.

## 8. Artefacts, storage, and canonical serialisation

### 8.1 New tables (additive only, all insert-only)

Ledger schema discipline (Continuum Kernel SPEC §9): nothing existing
is altered; new tables only, all insert-only, all prefixed
`continuum_cognitiveos_`. DDL is in `storage.sql` beside this
specification.

| Table / artefact | Status | Contents |
|---|---|---|
| `continuum_graphs`, `continuum_transitions`, `continuum_receipts`, `continuum_snapshots` | **Baseline** — kernel tables | All transitions, evidence and emergence receipts, snapshots — transitions written only through the kernel driver |
| `continuum_spacetime_assemblies`, `continuum_spacetime_collapses`, `continuum_spacetime_marks` | **Baseline for this specification** — Spacetime tables, read/cited only | CognitiveOS writes nothing here; §2.3 citations read them |
| `continuum_cognitiveos_superpositions` | **New (W3/W4)** | One row per superposition generation: `superposition_id` (PK), `graph_id`, `node_id`, `generation`, `supersedes`, `opened_at_cut_json`, `opened_seq`, `branches_json` (canonical serialisation of the branch set as opened, with seed weights) — insert-only |
| `continuum_cognitiveos_snapshots` | **New (W3/W4)** | One row per recorded weight vector: `superposition_id`, `snapshot_seq` (0 = opening / restoration, then +1 per accrual), `cut_json`, `batch_json` (the accrual batch's evidence items; empty for snapshot 0), `weights_json` (canonical `[{branch_id, weight}]`, sorted) — insert-only; the current weights are the highest `snapshot_seq` row, reproducible by C1 replay |
| `continuum_cognitiveos_emergences` | **New (W3/W4)** | One row per emergence: `emergence_id` (PK), `superposition_id`, `node_id`, `graph_id`, `kind`, `transition_seq`, `emerged_branch_id`, `emerged_state`, `question`, `evidence_ref`, `weights_json`, `decision_trace_json`, `spacetime_collapse_id`, `emergence_receipt_id` — insert-only |
| `continuum_cognitiveos_reports` | **New (W3/W4), optional cache** | One row per recorded `CoherenceReport` / `LevelReadout` the host chooses to persist: `superposition_id`, `snapshot_seq` (the snapshot computed over), `report_kind`, `report_json` (canonical) — insert-only; always recomputable from snapshots, never a source of truth |

Branch evidence lists are not a separate table: an evidence item
exists exactly once, inside the `batch_json` of the snapshot row its
accrual produced, cited elsewhere by `(superposition_id,
snapshot_seq, evidence_id)`. (A query index over evidence ids, if
built, is a cache reproducible from the snapshot rows — the
Spacetime §7.1 index discipline.)

The Rattle kernel models these tables with an in-memory
`ArtefactStore` whose methods enforce the same insert-only /
idempotence rules; the W4 host twin maps the same operations onto the
real tables.

### 8.2 Canonical serialisation — adopted wholesale, plus the CognitiveOS forms

**CognitiveOS adopts Spacetime SPEC §4 rules wholesale and says so:**
canonical serialisation is UTF-8 JSON with lexicographically sorted
object keys, no whitespace, arrays in normative order, numbers as
unsigned decimal integers (all serialised numbers in this
specification are `u64` — weights, factors, measure outputs at their
stated fixed-point scales), `null` for absent optionals with no
omission variance, and the §4.1 string-escaping rules (`"` → `\"`,
`\` → `\\`, control characters below U+0020 → `\u00xx` lowercase hex;
every other character raw UTF-8). `Hash` is `"sha256:" ++
lowercase-hex(sha256(canonical bytes))`. No CognitiveOS-specific
serialisation variant is introduced (I9); anything that cannot be
expressed under these rules is a design finding, not an
implementation freedom.

The CognitiveOS-specific canonical forms, under those rules, are:

- **Cut** — as Spacetime §4.1: an array of `[NodeId, Seq]` pairs,
  sorted by `NodeId`. Example: `[["g/n",1]]`.
- **Weight vector** (snapshot `weights_json`, emergence
  `weights_at_emergence`) — an array of `{"branch_id":…,"weight":…}`
  objects, sorted by `branch_id`, weights as unsigned decimal
  integers at SCALE 10⁹. Example:
  `[{"branch_id":"g/n#s1/gate-review","weight":500000000},…]`.
- **Factor** — `{"den":…,"num":…}` (keys sorted), both unsigned
  decimal integers. A factor is never serialised as a decimal or a
  float.
- **EvidenceItem** — keys sorted: `evidence_id`, `factor`, `kind`,
  `note`, `provenance`, `target_branch_id`; `provenance` serialises
  as an `ArtefactRef` (`{"hash":…,"id":…,"kind":…}`). A batch
  serialises as an array of evidence items **in accrual (recorded)
  order** — the order is an input to replay (§4.1), so it is part of
  the record, not a sort.
- **Branch (as opened)** — keys sorted: `branch_id`,
  `candidate_state`, `label`, `seed_weight`. (The live `weight` and
  `evidence` of a branch live in snapshot rows, §8.1; the opened
  artefact records the seed.)
- **DecisionTraceEntry** — keys sorted: `branch_id`, `entry_kind`,
  `reason`, `weight_at_emergence`.
- **EmergenceRecord** — keys sorted: `decision_trace`,
  `emerged_branch_id`, `emerged_state`, `emergence_id`,
  `emergence_receipt_id`, `evidence_ref`, `graph_id`, `kind`,
  `node_id`, `question`, `spacetime_assembly_id`,
  `spacetime_collapse_id`, `superposition_id`, `transition_seq`,
  `weights_at_emergence`. There is no hash of an emergence record in
  this specification; the record is cited by its deterministic
  `emergence_id` and its receipt.

### 8.3 Flow

**No new flow subjects, no new stream** — following Spacetime's
precedent (its SPEC §11) for the same reason: superpositions,
snapshots, emergences and reports are ledger-side artefacts about
kernel transitions that are *already* on the flow as kernel events.
Publishing them again on `continuum.machine.*` would double-count in
the reconciler's three-way proof. A host wishing to announce
emergences does so off the reconciler's subjects; the C-series does
not require it and W3/W4 must not depend on it.

## 9. Operations (normative signatures)

All operations are read-only except where stated. Operation names in
Rattle are the snake-case forms of these names; in Elixir, the
snake-case forms under the host facade. Refusals are named, recorded
in the run record, and never mirrored as transitions or snapshots.

| Operation | Signature | Guards / behaviour |
|---|---|---|
| `OpenSuperposition` | `(node_id, cut, branches[{branch_id slug, candidate_state, label, seed_weight}]) -> Superposition \| OpenRefusal` | Node must not be `landed` (`node_landed`); no open superposition for the node (I7, `superposition_already_open`); 2–9 branches (§4.2), each seed weight ≥ 1 (`zero_seed_weight`), no two branches identical in both candidate and label (`duplicate_branch`); writes the superposition row + snapshot 0 (normalised seeds). |
| `AccrueEvidence` | `(superposition_id, cut, batch[EvidenceItem]) -> Snapshot \| AccrualRefusal` | Superposition open (not land-emerged: `superposition_closed`; not superseded: `superposition_superseded`); batch non-empty (`empty_batch`); every item targets a branch of this superposition (`unknown_branch`), has `num ≥ 1, den ≥ 1, num ≠ den` (`degenerate_factor`), and provenance resolving at the cut (`unresolvable_provenance`); applies §4.1 atomically and writes exactly one snapshot row (I4). |
| `PropagateCouplingEvidence` | `(superposition_id, source{kind, ref}, target_branch_id, factor) -> EvidenceItem \| PropagationRefusal` | Source must be a shared-provenance evidence item or an EmergenceRecord of a node coupled to this one under Spacetime §7.1 (`not_coupled`); superposition open (`superposition_closed`); returns the constructed `EvidenceItem` (`kind: "coupling" \| "emergence"`) — it changes **no weight**; the item takes effect only inside a subsequent `AccrueEvidence` batch (§4.4). |
| `EmergeAtGate` | `(superposition_id, gate_transition{seq, question}, designated_branch_id \| null, spacetime_collapse_id \| null) -> EmergenceRecord \| EmergenceRefusal` | A real GATE transition of this node at `seq` (`no_such_transition`); superposition open; emerged branch (argmax or designated) has `candidate_state == "gated"` (`candidate_state_mismatch`); no prior emergence with the same deterministic `emergence_id` (`duplicate_emergence`); writes the `cognitiveos.emergence` receipt + emergence row (§5.1), citing the Spacetime gate collapse when present (§2.3). |
| `EmergeAtLand` | `(superposition_id, land_transition{seq, evidence_ref}, designated_branch_id \| null, spacetime_collapse_id \| null) -> EmergenceRecord \| EmergenceRefusal` | As `EmergeAtGate`, plus: emerged branch `candidate_state == "landed"` (`candidate_state_mismatch`); `evidence_ref` in canonical `ledger://receipts/<id>` form, carried verbatim (`bad_evidence_ref` — form check only; resolution is the kernel guard's, §5.3(a)); superposition **current** (`stale_superposition`) and **settled** (`unsettled_superposition`) per §5.3(b); superposition artefact recorded (`superposition_not_recorded`). If the kernel LAND itself refuses, no emergence is written (§5.3). |
| `ReSuperpose` | `(node_id, repropose_transition{seq}) -> Superposition \| ReSuperposeRefusal` | A real REPROPOSE transition of this node at `seq` (`no_such_transition`); a prior superposition exists (`no_prior_superposition`) and is not land-emerged (`node_landed`); constructs the next generation exactly per §5.4 and writes its superposition row + snapshot rows. |
| `LevelReadout` | `(superposition_id) -> { level, band, concentration, h_micro, neff_micro, sustain_mult, sustain_conv, window_snapshot_seqs }` | Read-only pure function of the recorded snapshot history (§6.2). Never writes, never gates, never emerges anything (I10). |
| `CoherenceReport` | `(superposition_id, snapshot_seq) -> { concentration, h_micro, neff_micro, branch_count }` | Read-only; computes §6.1 over the named snapshot's recorded weights. Recording the result (in `continuum_cognitiveos_reports`) is a separate, optional, insert-only host act. |

In the Rattle kernel, facts a real host would read from the ledger
(the node's landed state, whether a transition exists at a seq, which
provenance refs resolve at a cut, whether two nodes are coupled,
whether a superposition is current/settled at a cut) are supplied
explicitly as inputs — a `RecordView`-style parameter, mirroring
Spacetime SPEC §5.1 — so no operation performs a live external read
(I12). The W4 host twin supplies the same facts from the real ledger.

## 10. Test vector (normative)

The design (W2 §10.2) requires one concrete worked superposition in
exactly the form Spacetime SPEC §4.2 used — a fixed fixture → fixed
canonical bytes → fixed hashes and fixed numeric outputs, checked
into both implementations and normative for both. The W2 design text
states the vector's *form* but does not itself publish concrete
bytes; the vector below is authored in W3 in exactly that form and is
normative for the W4 Elixir twin from this specification. Any
conforming implementation must reproduce it byte-for-byte and
number-for-number.

### 10.1 Fixture

Graph `"g"`, node `"g/n"`, opened at cut `[["g/n",1]]` (canonical
`[["g/n",1]]`, hash
`sha256:a1d49a24532c1b191c550ee84f51d122068063a1c60694fef89dd3791b8e7b57`
— the same cut as the Spacetime §4.2 vector), `opened_seq = 1`,
generation 1, `superposition_id = "g/n#s1"`, `supersedes = null`.
Three branches (sorted by `branch_id`), two distinct candidate
states plus `held`:

| branch_id | candidate_state | label | seed weight |
|---|---|---|---|
| `g/n#s1/gate-review` | `gated` | `Gate review path` | 5 |
| `g/n#s1/hold-rework` | `held` | `Hold for rework` | 3 |
| `g/n#s1/land-direct` | `landed` | `Direct landing path` | 2 |

### 10.2 Snapshot 0 — normalised seeds (§4.2)

Seed sum = 10. Shares: 5/10, 3/10, 2/10 of SCALE — all exact, residue
0, no largest-remainder distribution at this step.

```
snapshot 0 weights canonical: [{"branch_id":"g/n#s1/gate-review","weight":500000000},{"branch_id":"g/n#s1/hold-rework","weight":300000000},{"branch_id":"g/n#s1/land-direct","weight":200000000}]
snapshot 0 weights hash:      sha256:ffefd3ce7d362dfc78f2c89d963e7adad86cd58e65e2f3889c156a1c22ea33cf
```

### 10.3 Batch 1 — snapshot 1 (largest-remainder distribution exercised)

At cut `[["g/n",2]]`, the batch (accrual order as recorded):

1. `ev/receipt-beta` → branch `g/n#s1/gate-review`, factor `5/4`
   (supports), provenance `{"hash":"sha256:a089c15c60279d89ddcb60267363f0ecfa6b5ad17a078e128ffb820c30080807","id":"receipt-beta","kind":"receipt"}`
   (the hash is `sha256("receipt-beta")`, in the Spacetime §4.2
   fixture style), kind `receipt`, note `null`.
2. `ev/receipt-alpha` → branch `g/n#s1/land-direct`, factor `3/2`
   (supports), provenance id `receipt-alpha`, hash
   `sha256:c695d1a2aa79c7201fe6490502a0ad8b1a054677f44695f43cf4fa12e2b4ffab`,
   kind `receipt`, note `null`.

Branch `g/n#s1/hold-rework` receives **no item** in this batch (empty
product 1). Step by step, in exact rationals (weights as shares of
SCALE):

```
U(gate-review)  = 1/2 × 5/4 = 5/8
U(hold-rework)  = 3/10 × 1  = 3/10
U(land-direct)  = 1/5 × 3/2 = 3/10
T               = 5/8 + 3/10 + 3/10 = 49/40

exact shares × SCALE:
  gate-review : (5/8)/(49/40) × 10^9  = 25000000000/49 = 510204081 + 31/49
  hold-rework : (3/10)/(49/40) × 10^9 = 12000000000/49 = 244897959 +  9/49
  land-direct : (3/10)/(49/40) × 10^9 = 12000000000/49 = 244897959 +  9/49
floors sum = 510204081 + 244897959 + 244897959 = 999999999
residue    = 1  → largest fractional remainder is gate-review (31/49),
                  which receives the unit.
```

```
snapshot 1 weights canonical: [{"branch_id":"g/n#s1/gate-review","weight":510204082},{"branch_id":"g/n#s1/hold-rework","weight":244897959},{"branch_id":"g/n#s1/land-direct","weight":244897959}]
snapshot 1 weights hash:      sha256:5bea920dfec1c68089e17dbf4e66705768316d6e82d2e920f018f949760904eb
batch 1 canonical:            [{"evidence_id":"ev/receipt-beta","factor":{"den":4,"num":5},"kind":"receipt","note":null,"provenance":{"hash":"sha256:a089c15c60279d89ddcb60267363f0ecfa6b5ad17a078e128ffb820c30080807","id":"receipt-beta","kind":"receipt"},"target_branch_id":"g/n#s1/gate-review"},{"evidence_id":"ev/receipt-alpha","factor":{"den":2,"num":3},"kind":"receipt","note":null,"provenance":{"hash":"sha256:c695d1a2aa79c7201fe6490502a0ad8b1a054677f44695f43cf4fa12e2b4ffab","id":"receipt-alpha","kind":"receipt"},"target_branch_id":"g/n#s1/land-direct"}]
batch 1 hash:                 sha256:d39959a886eb2043dfdd993626890676c664552bb5bd1dc37044e98b59b6f465
```

### 10.4 Batch 2 — snapshot 2 (opposing factor exercised)

At cut `[["g/n",3]]`, the batch (accrual order as recorded):

1. `ev/artefact-gamma` → branch `g/n#s1/hold-rework`, factor `1/2`
   (**opposes**: num < den), provenance
   `{"hash":"sha256:953ace602976e40826e9999e7774e8e962e520f6b5bd27275380ea9398bddccc","id":"artefact-gamma","kind":"artefact"}`,
   kind `artefact`, note `null`.
2. `ev/receipt-delta` → branch `g/n#s1/land-direct`, factor `2/1`
   (supports), provenance id `receipt-delta`, hash
   `sha256:f30156956ba5750d71c3db16029dda0acd65e475c3970ebb61699ac430434216`,
   kind `receipt`, note `null`.

Branch `g/n#s1/gate-review` receives no item. Step by step, in exact
rationals (unnormalised scores in weight units, i.e. `wᵢ × Π factors`
before dividing by SCALE — the common SCALE factor cancels in
`Uᵢ / T`):

```
U(gate-review)  = 510204082 × 1   = 510204082
U(hold-rework)  = 244897959 × 1/2 = 244897959/2
U(land-direct)  = 244897959 × 2   = 489795918
T               = 2244897959/2

exact shares × SCALE:
  gate-review : 1020408164000000000/2244897959 = 454545454 + 2042671614/2244897959  (≈ .9099)
  hold-rework :  244897959000000000/2244897959 = 109090909 +   40445269/2244897959  (≈ .0180)
  land-direct :  979591836000000000/2244897959 = 436363636 +  161781076/2244897959  (≈ .0721)
floors sum = 454545454 + 109090909 + 436363636 = 999999999
residue    = 1  → largest fractional remainder is gate-review,
                  which receives the unit.
```

```
snapshot 2 weights canonical: [{"branch_id":"g/n#s1/gate-review","weight":454545455},{"branch_id":"g/n#s1/hold-rework","weight":109090909},{"branch_id":"g/n#s1/land-direct","weight":436363636}]
snapshot 2 weights hash:      sha256:6826516b8ada77edaeadf518aa933a88d686e07712689ad735a43d6f23baf5cc
batch 2 canonical:            [{"evidence_id":"ev/artefact-gamma","factor":{"den":2,"num":1},"kind":"artefact","note":null,"provenance":{"hash":"sha256:953ace602976e40826e9999e7774e8e962e520f6b5bd27275380ea9398bddccc","id":"artefact-gamma","kind":"artefact"},"target_branch_id":"g/n#s1/hold-rework"},{"evidence_id":"ev/receipt-delta","factor":{"den":1,"num":2},"kind":"receipt","note":null,"provenance":{"hash":"sha256:f30156956ba5750d71c3db16029dda0acd65e475c3970ebb61699ac430434216","id":"receipt-delta","kind":"receipt"},"target_branch_id":"g/n#s1/land-direct"}]
batch 2 hash:                 sha256:21ac1eaa581d75a763c393ba4e9ae7f68929314e73c06387e502bd0654d32989
```

Every snapshot's weights sum to exactly `1000000000` (I1). The
arithmetic above was computed with arbitrary-precision rational
arithmetic (Python `fractions.Fraction`); the computation record is
in the W3 wave record.

### 10.5 Measures for snapshot 2 (§6.1)

```
C          = max wᵢ = 454545455
Σ wᵢ²      = 454545455² + 109090909² + 436363636² = 408925619910743802
Neff_micro = round_half_even(10^6 × 10^18 / 408925619910743802) = 2445432
             (exact quotient 2445432.4975…; the fractional part is
             below 1/2, so round-half-even rounds down)
H_micro    = 875610
             (by the normative fixed-point ln of §6.1: ln 2 at 10^18
             fixed point is 693147180559945290 under the pinned
             series and truncation rules; Σ pᵢ ln pᵢ at 10^18 fixed
             point is −961956014807451521; ln 3 is
             1098612288668109660; H_micro =
             round_half_even(10^6 × 961956014807451521 /
             1098612288668109660) = 875610. Independent check in
             binary floating point, for sanity only: H ≈
             0.8756100990, N_eff ≈ 2.4454324975.)
```

### 10.6 Gate emergence over the fixture (§5.2)

A GATE transition of `g/n` at `transition_seq = 4` with question
`"Proceed to landing?"`. No designation: the emerged branch is the
argmax of snapshot 2 — `g/n#s1/gate-review` at weight `454545455`
(strictly the maximum; no tie-break is needed) — whose
`candidate_state` is `gated`, consistent with §5.2. The emergence
receipt id is `cog-emergence-receipt-0001`; the host is
CognitiveOS-only for this vector, so both Spacetime citation fields
are `null`.

```
emergence canonical: {"decision_trace":[{"branch_id":"g/n#s1/gate-review","entry_kind":"emerged","reason":"argmax","weight_at_emergence":454545455},{"branch_id":"g/n#s1/hold-rework","entry_kind":"not_emerged","reason":"argmax was branch g/n#s1/gate-review","weight_at_emergence":109090909},{"branch_id":"g/n#s1/land-direct","entry_kind":"not_emerged","reason":"argmax was branch g/n#s1/gate-review","weight_at_emergence":436363636}],"emerged_branch_id":"g/n#s1/gate-review","emerged_state":"gated","emergence_id":"g/n@4:emerge:gate","emergence_receipt_id":"cog-emergence-receipt-0001","evidence_ref":null,"graph_id":"g","kind":"gate","node_id":"g/n","question":"Proceed to landing?","spacetime_assembly_id":null,"spacetime_collapse_id":null,"superposition_id":"g/n#s1","transition_seq":4,"weights_at_emergence":[{"branch_id":"g/n#s1/gate-review","weight":454545455},{"branch_id":"g/n#s1/hold-rework","weight":109090909},{"branch_id":"g/n#s1/land-direct","weight":436363636}]}
emergence hash:      sha256:69ab90fca76ad5faf028c9989832c4ce789cd015d30b4cfdd104ae3aaf830524
```

(The hash is given for citability; per §8.2 an emergence record is
cited by its `emergence_id` and receipt, and no hash of it is an input
to any rule.)

### 10.7 LevelReadout over the fixture (§6.2)

Over the snapshot history 0, 1, 2 (cuts' own-node seqs 1, 2, 3):

```
concentration (snapshot 2) = 454545455  → band beta ([0.3, 0.5))
window: 3 snapshots recorded < SUSTAIN_SNAPSHOTS (5)
  → sustain_mult = false, sustain_conv = false (by definition, §6.2)
h_micro = 875610, neff_micro = 2445432 (snapshot 2)
level = "beta", band = "beta", window_snapshot_seqs = [0, 1, 2]
```

## 11. Invariants (normative)

- **I1.** Every recorded weight vector sums to exactly `SCALE`
  (10⁹). No snapshot exists in which it does not.
- **I2.** Branches are never silently dropped: a branch present in a
  generation's snapshot 0 is present in every later snapshot of that
  generation and in the next generation's restored set; the only exit
  from the live set is emergence, which retains the full record (§5.5).
- **I3.** Provenance is total for weight-affecting data: every
  evidence item and every seed weight's origin (the opening record)
  carries exactly one provenance / record citation that resolves at
  its cut.
- **I4.** Weights change only through §4.1, and every application of
  §4.1 writes exactly one snapshot row carrying its full input batch.
  There is no other weight-writing path.
- **I5.** An EmergenceRecord exists only keyed to a real GATE or LAND
  transition seq of the same node, citing that transition's question /
  evidenceRef verbatim, with `emerged_state` consistent per §§5.2–5.3.
- **I6.** No LAND emergence is written for a superposition that is
  stale or unsettled at the LAND cut (§5.3(b)), and none is written
  when the kernel LAND transition itself refuses.
- **I7.** At most one open superposition per node at any recorded cut.
- **I8.** A land-emerged superposition never changes again — weights,
  branches, and records byte-identical under any later accrual,
  coupling change, or re-superposition attempt on any node.
- **I9.** No state, event, branch field, measure, or table column
  beyond those named here is introduced by an implementation;
  extensions are design changes, not implementation choices. In
  particular: no branch field carries an X7 dimension, no record
  carries a consciousness quantity (X4), and no readout claims the
  Omega Point (X3).
- **I10.** Measures and readouts are pure functions of recorded
  weights / snapshot history: recomputation at any time, in either
  implementation, yields byte-identical outputs, and computing them
  writes nothing.
- **I11.** All CognitiveOS tables are insert-only; every "restored",
  "superseded", or "closed" notion in this specification is a
  computed view over append-only rows (§2.2).
- **I12.** Determinism is recorded-data-only: no operation in §9 reads
  a wall clock, a random source, or any live external state. Cuts and
  recorded artefacts are the only inputs.

## 12. Conformance — C-series [PROPOSED]

**Scheme: a separate C-series (C1–C10), not K11+ and not S9+.**
K1–K10 are the Continuum Kernel's kit; S1–S8 are Spacetime's
[PROPOSED] layer checks. Numbering CognitiveOS's checks into either
sequence would imply they belong to that layer's kit — precisely the
layer/fork confusion both predecessor specifications forbid. Every
check below is **[PROPOSED]**, stated against recorded ledger + flow +
CognitiveOS artefacts only, and mechanically testable. K1–K10 and,
where Spacetime is present, S1–S8 continue to apply in full;
CognitiveOS neither replaces nor re-runs them under its own
numbering.

- **C1 — Update determinism [PROPOSED].** For a recorded superposition:
  replay snapshot 0 and every accrual batch in recorded order through
  §4.1 and compare each resulting weight vector to the recorded
  snapshot: byte-identical at every step. Run against both the Rattle
  kernel and the Elixir twin on the same record: three-way agreement
  (recorded, Rattle, Elixir) required. The §10 test vector is the
  minimal concrete case.
- **C2 — Normalisation and provenance totality [PROPOSED].** For every
  recorded snapshot of every superposition in the test graph: weights
  sum to exactly `SCALE`; every evidence item in every batch has
  exactly one provenance that resolves at its accrual cut; no branch
  exists in any snapshot that was absent from snapshot 0 of its
  generation or from the restored set of §5.4.
- **C3 — Emergence only at gates and LAND [PROPOSED].** For every
  EmergenceRecord in the test graph: its `transition_seq` is the seq
  of a real GATE (kind `gate`) or LAND (kind `land`) transition of the
  same node; `question` / `evidence_ref` match the kernel payload
  verbatim; `emerged_state` equals the emerged branch's
  `candidate_state` and is `gated` / `landed` respectively. And the
  converse scan: no emergence-shaped record exists keyed to any other
  event.
- **C4 — No silent branch loss [PROPOSED].** For every land-emerged
  superposition: the emergence record's decision trace has exactly one
  entry per branch of the pre-emergence snapshot, and every
  non-emerged branch's full record (weights history, evidence) is
  still readable from the artefacts after the LAND. For every
  resuperposed generation: its branch set equals its predecessor's,
  branch for branch, by `branch_id`.
- **C5 — Land emergence guard [PROPOSED].** For every `kind: "land"`
  emergence: the LAND's `evidence_ref` resolves (kernel guard, checked
  as recorded fact); the superposition was current at the LAND cut
  (no recorded-but-unapplied evidence at or below the cut — checked by
  scan); and where a Spacetime field is cited, that field was current
  and settled at the same cut (S3/S5 facts, cited not re-derived).
- **C6 — Coupling propagation is recorded [PROPOSED].** In a test
  graph: accrue shared-provenance evidence on node *m*, then verify
  (i) no weight on coupled node *n* changed; (ii) after a recorded
  `PropagateCouplingEvidence` + `AccrueEvidence` on *n*, *n*'s new
  snapshot cites the shared provenance; (iii) repeat with *n* landed:
  no operation changes *n*'s superposition, and any attempted accrual
  is refused `node_landed`.
- **C7 — Re-superposition fidelity [PROPOSED].** Gate-emerge a
  superposition, hold and REPROPOSE the node, and verify the new
  generation's snapshot 0 equals the weights at the gate emergence
  (plus §5.4's post-snapshot accruals, replayed), its `supersedes`
  names the prior generation, and the prior generation's artefacts are
  byte-identical before and after.
- **C8 — Measure correctness [PROPOSED].** For the §10 test vector and
  for every recorded `CoherenceReport` in the test graph: recompute
  `C`, `H_micro`, `Neff_micro` from the cited snapshot's weights under
  §6.1 (including the normative `ln` computation) and compare:
  byte-identical in both implementations.
- **C9 — Readout is a view [PROPOSED].** Compute `LevelReadout` twice
  over the same snapshot history at different times: identical output;
  verify no artefact's bytes changed as a result of either
  computation, and that no emergence record in the graph cites a
  readout as its trigger.
- **C10 — Continuum-agnostic application [PROPOSED].** Run C1–C3
  scoped to one `data-mesh/…` graph and one `event-currents/…` graph:
  superpositions open, accrue, and emerge identically, using no
  continuum-specific type, table, or extension.

## 13. Labelling compliance and the three disputes

Compliance: every concept used above carries its W1 label at or below
its labelled strength — superposition representation, forking,
evidence accrual, collapse records, retention / re-superposition, and
the concentration measures as operations (M1, M2, M3, M4, M5, M24);
the decision trace as M17 narrowed to the ledger's own selection
record (as Spacetime narrowed it); defer-collapse and
adopted-constants discipline as rules (D1, D2, D4); superposition /
collapse / consciousness / Omega as vocabulary only (X1, X4, X3). The
Rainforest level *names* are retained as tiering vocabulary under D2;
the thresholds are adopted MODEL constants (§6.2), never findings.
M6–M16 and M18–M23 are **not used** by the core layer — a narrowing,
recorded here so it cannot be misread as oversight: tier escalation
(M6), intake (M7), viability scoring (M8 — its scoring function was a
W2 definition task under the map, and this specification declines to
define one: viability of a *branch* is exactly its weight under §4.1,
and a second scoring surface would double-count the same evidence),
the lifecycle / graph / messaging / hypothesis / multi-agent /
optimisation / workflow items (M9–M16) are programme-level practices
that may cite superpositions but are not superposition mechanics;
empirical validation design (M18) governs how the adopted constants
of §6.2 might one day be *replaced by measured ones*, and is the
named path for doing so; genetic operations (M19), pattern
crystallisation (M20), attractor/emergence detection (M21), the
residue taxonomy (M22 — narrowed out exactly as Spacetime narrowed
M17: this specification's residue is its own decision trace, §5.5),
and observer identity hashing (M23) are not part of the
tracked-entity mechanics. X2 (entanglement), X5 (rainforest
ecology), X6 (retrocausal ghosts), X7 (dominance dimensions), X8
(Omegametering), X9 (parallel realities), X10 (quantum
teleportation/tunnelling) appear nowhere in the mechanics; X2's
neighbourhood is served by ordinary recorded coupling (§4.4), as the
map prescribed.

**Dispute 1 — gate emergence (flagged, not resolved silently; mirrors
Spacetime SPEC §16).** *Gate emergence (§5.2)* treats the GATE event
as the observation that fixes a branch. W1 labelled defer-collapse
(D1) as MODEL — a discipline, not an operation — and the source's
collapse material is narrative (Census §3 on `SUPERPOSITION.md`).
This specification composes that MODEL discipline with MECHANICS that
*are* labelled (M1 representation, M3 accrual, M4 collapse record, M5
retention, and the kernel's own GATE event) to produce a concrete
recording operation. The position: the operation is fully mechanical
(a receipt + a row, keyed to a real transition, over a recorded
distribution), and the MODEL concept contributes only the *rule* for
when to record — which is exactly what MODEL licences. If the W1
map's owners judge that "an observation fixes a branch" is itself a
mechanics claim stronger than D1 licences, the dispute stands
recorded here for their ruling; nothing else in this specification
depends on the stronger reading, and §5 stands mechanically even if
the quantum-semantics framing is struck from it entirely.

**Dispute 2 — the update rule's provenance (flagged).** §4.1 is, by
the W1 map's own honesty flag on M3, a CognitiveOS construction with
no source counterpart: the source's "bayesian" names no prior,
likelihood, or rule (Catalogue P10). This specification adopts the
weakest honest Bayesian reading (recorded priors × recorded
likelihood-ratio factors, renormalised) and labels the rule as
constructed wherever cited. The alternative — leaving M3 undefined —
would leave uplift Q3's "evidence-weighted branches" without
mechanics, which is the one outcome the commission forbids. The
dispute is therefore not *whether* W2 may define the rule (the map
assigns it to W2 explicitly) but whether any *future* document may
cite §4.1 as recovered from the source. It may not. Flagged here so
the citation discipline survives contact with later waves.

**Dispute 3 — the sustainment constants (flagged).** §6.2's
sustainment parameters (`SUSTAIN_SNAPSHOTS`, `SUSTAIN_TRANSITIONS`,
`NEFF_FLOOR`, `OMEGA_NEFF_CEIL`) are this specification's own adopted
constants, one step further from the source than the thresholds
themselves: the source gestures at sustained delta-level
superposition without any duration notion at all. They are recorded
as MODEL constants under D4 and are replaceable by measured values
only through an M18-shaped validation, recorded as a design change.
Any document citing a level readout must cite the constants it was
computed under, as §6.2 requires the measures to travel with the
claim.

## 14. Versioning

- This specification: semver. A change to §2, §4.1, §9 or §11 is a
  major bump.
- Storage schema: additive only within a major spec version, per
  Continuum Kernel SPEC §9. Breaking schema changes are new tables,
  never altered columns.
- The Rattle kernel package is `cognitiveos` 1.0.0 (this
  specification).

## 15. Baseline vs new work

| | Item |
|---|---|
| **Baseline (exists — never counted as new scope)** | Continuum Kernel machine / driver / ledger / flow / reconciler (SPEC 1.0.0); the four kernel ledger tables; Spacetime Kernel SPEC 1.0.0 with its assemblies / collapses / marks tables, coupling relation, settled predicate, and canonical serialisation; the S-series as [PROPOSED] Spacetime checks |
| **New in W3 (Rattle)** | The CognitiveOS kernel source: types (§2), the §4.1 update rule with exact rational arithmetic and largest-remainder renormalisation, emergence recording (§5), re-superposition (§5.4), measures + readout (§6) including the normative fixed-point `ln`; the four new tables' DDL; the §10 test vector; C1–C10 check implementations against recorded artefacts |
| **New in W4 (host twin)** | Elixir twin of the same operations, field-for-field (C1/C8 three-way agreement is the cross-implementation test); the four tables in the host ledger store; driver wrap for gate/land emergence (§§5.2–5.3) inside the CognitiveOS-conformant driver path only; emergence on the real phase machine in tests |
