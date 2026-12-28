# Graphs and Superpositions Specialisation Models — Cosmo Logic Upgrade, W3 (lane A)

Status: MODELS (staged programme records), same standing as W2's
STATES-MODEL.md: definitions grounded in `../CENSUS.md` (Cosmo HEAD
`700f9a46`), novel content marked, nothing here claims implementation.

---

## Part 1 — GRAPHS: current-carrying weighted graphs

### 1.1 What exists (cited)

- A continuum **is** a graph in the host today: `continuum_graphs` holds
  one graph per continuum (graph key = node id's first segment,
  `Continuum.graph_of/1`), with per-graph evidence policy
  (`continuum_graph_policies`) and append-only retirements
  (`continuum_graph_retirements`) — CENSUS §8. **LIVE.**
- Domain layers already shape graphs: Event Currents graphs
  (`event-currents/<stream>`; node types `stream | subscription | epoch |
  relay`) and Data Mesh graphs (`data-mesh/<product>`; `product |
  dataset | schema | contract | release`) — CENSUS §1. Both layers
  **inert** in production traffic (test-only callers; one live Driver
  hook for Currents).
- Flow over graphs is real: `CosmoHost.Continuum.Flow` publishes every
  accepted transition to JetStream (`CONTINUUM_MACHINES`,
  `continuum.machine.<node_id>`) after the ledger insert — CENSUS §8.
  **LIVE.**

### 1.2 The specialisation (novel unless marked)

A **Graph**, in the specialisation sense, is a continuum graph read as a
*current-carrying weighted graph*:

- **Nodes** carry a position in the phase table (cited — §1.1) and a
  **weight**: the node's accumulated evidence mass, defined as the count
  and verdict-weight of receipts resolving to it in `continuum_receipts`.
  *Novel:* the weight as a named, computed quantity; the receipts
  themselves are cited and live.
- **Edges** are the accepted transitions (`continuum_transitions` rows,
  cited and live) plus the domain layers' structural edges (subscription,
  contract — cited as shapes, inert as traffic).
- **Current** over an edge = transitions per unit time across it, read
  from the transition record's timestamps. *Novel as a named measure;*
  the underlying record is cited.
- **Concentration** = the distribution of weight across the graph's
  nodes (e.g. the share held by the largest node / an entropy over the
  weight vector). The word and the mathematics already exist in the
  estate in exactly one place: the inert CognitiveOS measures
  (`concentration/1`, `h_micro/1`, `neff_micro/1` in
  `cognitiveos/kernel.ex`, CENSUS §2/§3b) — defined over branch weight
  vectors there, generalised to graph weight vectors here. *Cited
  mathematics, novel application.*
- **Convergence** = the graph-level condition that ledger == flow ==
  machine history, which the Reconciler already proves continuously
  (`all_ok=true` at census, CENSUS §8). *Cited and live* — the Graphs
  specialisation names the Reconciler's invariant as the graph's
  convergence property rather than inventing a new one.

### 1.3 Delta and honesty bounds

Delta vs the plain continuum graph: the specialisation adds *measures
over* the graph (weight, current, concentration) and names its
convergence — it adds no node type, no edge type, no transition.
Elements: cited 4 (graph/policy/retirement structures, transition edges,
flow publication, convergence-via-Reconciler) · novel 3 (weight as a
computed quantity, current as a named measure, concentration generalised
from CognitiveOS measures) · naming-only 0. Until a host caller computes
the measures, Graphs stands where Currents stands: defined over live
machinery, unexercised as a layer.

---

## Part 2 — SUPERPOSITIONS: formalised from the existing machinery

### 2.1 What exists (cited, with the census's divergences stated plainly)

Three artefacts, three different standings (CENSUS §5):

1. **The live agent tool** `CosmoHost.Agent.Tools.Superpose`
   (`agent/tools/superpose.ex`, 11,761 B, registered in the agent tool
   list): branches 3–9 child sessions through fixed lenses, a judge
   child scores Truth/Beauty/Power 0–10, Truth veto at score < 5 or
   judge `veto=yes`, collapse to the judge's surviving WINNER else the
   highest `{truth+beauty+power, truth}` survivor, returns winner +
   scores + a shortened in-result archive. **LIVE.**
2. **The kernel cycle machine** (Rattle `kernel/core/cycle` + Rust
   `cycle.rs` + NIF): Observe→Reflect→Collapsed→Emitted→Archived,
   `MIN_BRANCHES 3 / MAX_BRANCHES 9`, `TRUTH_FLOOR 920`/1000 (0.92),
   surge collapse. **INERT** — no Elixir caller of
   `Native.cycle_new/cycle_step` outside `native.ex`.
3. **The CognitiveOS superposition** (weighted branches over candidate
   emerged states, exact-rational weight update in
   `cognitiveos/kernel.ex` §4.1, measures §6.1): **INERT** — flag-gated
   off (`Runtime.enabled?` defaults false), no non-test callers.

And the normative text: SOUL.md's superposition discipline (0.92 Truth
floor; Power as an absolute veto over coercion/deception/manipulation/
scope-breach; collapse only on explicit user/gate-owner choice or
exactly one branch above the floor passing Power; durable ledger
archive of chosen + rejected branches with evidence).

### 2.2 The divergences are the model's starting point (cited, CENSUS §5)

The live tool differs from the normative discipline in six recorded
ways: (1) Truth floor 5/10, no 0.92 rule; (2) no user/gate-owner
collapse path; (3) Power is a ranking score, not an absolute veto;
(4) no Beauty veto (ranking only); (5) no durable archive — nothing is
written to the continuum ledger; (6) no continuum integration — branches
are child sessions, not continuum nodes. **This model does not paper
over any of these.** A "Superpositions specialisation" that described
SOUL.md and called it the implementation would be a false claim; the
census forbids it.

### 2.3 The specialisation (novel unless marked)

A **Superposition** is a recorded deliberation: a set of 3–9 candidate
branches over one question, each branch carrying measures, a collapse
that follows the normative rule, and a durable archive. Formally:

- **Branch set** — cited as practised by the live tool (3–9, lens-shaped,
  read-only). The kernel cycle machine's bounds agree (3–9, cited).
- **Measures** — each branch carries Truth/Beauty/Power. The
  *normalised* scale of record is the kernel's: Truth in thousandths
  with floor 920 (cited from the inert cycle crate). The live tool's
  0–10 judge scores are an input to, not a replacement for, that scale;
  the mapping (score × 100) is *novel* and must be stated wherever used,
  because 5/10 (the tool's floor) ≠ 920/1000 (the norm) — under this
  model the tool's floor is a *pre-filter*, and the normative floor
  judges the survivors. Marking this two-floor reading as anything other
  than a novel reconciliation would be dishonest; it is recorded as one.
- **Vetoes** — Truth below floor: veto (both sources agree a floor
  exists; they disagree on its value, resolved per the two-floor reading
  above). Power: the normative absolute veto (coercion, deception,
  manipulation, scope breach) — *cited as norm, novel as
  implementation*, because the live tool implements Power as a score.
  Beauty: soft veto — rework once, else ship the plain true version
  (cited as norm; unimplemented in the tool).
- **Collapse** — only on (a) explicit choice by the user or the gate's
  owner, or (b) exactly one branch standing above the Truth floor and
  passing the Power veto (norm cited; path (a) is *novel* — the tool
  has no gate-owner path; the cycle machine's surge collapse is a third,
  different rule and is **not** adopted: a surge is not a choice and not
  a unique survivor).
- **Archive** — the collapse, the measures, the rejected branches and
  the evidence are written to the continuum ledger as receipts
  (*novel*; the tool's in-result archive is cited as the interim
  practice, and `Driver.seed_receipt` + `continuum_receipts` are the
  cited live machinery the archive would use). Until this exists, no
  deliberation in the host satisfies the normative archive rule, and
  W7's census re-run will say so.
- **Measures completion** — the §6.1 measures the archive and weighting
  need (`ln`, `neff`, entropy, concentration) exist as Elixir in
  `cognitiveos/kernel.ex` (cited, inert) whose cited Rattle source
  `measures.rt` is **missing** (CENSUS §2, confirmed). Reconstructing
  that module is W4's first unit; this model depends on it and does not
  duplicate it.

### 2.4 Delta and counts

Delta: Superpositions is the only specialisation whose normative form
already exists as text (SOUL.md) and whose machinery exists in three
partial, divergent implementations. The specialisation's work is
*convergence with the divergences named*: one scale of record, the
absolute Power veto, a gate-owner collapse path, and a ledger archive.
Elements: cited 5 (branch practice, cycle bounds + 0.92 floor as kernel
norm, CognitiveOS weight/measure mathematics, receipt machinery,
two-floor divergence itself as recorded fact) · novel 4 (two-floor
reconciliation, Power-veto implementation, gate-owner collapse path,
ledger archive) · naming-only 0.
