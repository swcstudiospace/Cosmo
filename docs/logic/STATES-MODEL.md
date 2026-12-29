# States Specialisation Model — Cosmo Logic Upgrade, W2

Status: MODEL (staged programme record). This document defines the States
specialisation. It is not code and claims no implementation. It lands in the
Cosmo repo when the canonical checkout frees from the re-port lane
(`feat/reported-w1-desk-core`); until then this staged copy is the record.
Grounding: `../CENSUS.md` (W1, Cosmo HEAD `700f9a46`, supercompute HEAD
`fc99ee43`; production release `d2747e4d7b05` byte-identical for all
censused constructs). Settlements: `../COMMISSION.md`.

## 1. The pattern States specialises

Event Currents and Data Mesh are domain layers on the continuum kernel that
add **"no state and no event"** (verbatim from both moduledocs, CENSUS §1):
their travellers move through the kernel's five phases on its nine events
via `CosmoHost.Continuum.Driver`, and LAND only under outcome-typed
evidence (`evidence_policy: "outcome-typed"`, `verdict = pass`, enforced
via `CosmoHost.Learning.LandGuard`). Each layer then adds its own shape:

- **Event Currents** adds a *flow shape*: streams of nodes
  (`stream | subscription | epoch | relay`), of which only `epoch` nodes
  LAND, on an independently verified checkpoint; consumer progress is
  evidence (receipts + registry rows), never machine state.
- **Data Mesh** adds a *product shape*: graphs of
  `product | dataset | schema | contract | release`, of which only
  `release` nodes LAND, via certification; landed versions are immutable
  and corrections are new `v<n+1>` nodes.

**States adds a *snapshot shape***: it names, identifies and proves things
about the *content* of a continuum at a position — where Currents names
movement and Mesh names products, States names **what is true at a point,
identified by its content and provenanced to the record that produced it**.

## 2. Definition

A **State** is a content-identified, provenanced snapshot of one continuum
node (or one graph position) at a recorded point in its continuum record:

```
State = {
  subject:    node_id (or graph key + node_id),
  position:   { graph, seq } — the continuum_transitions sequence position
              the snapshot is taken at,
  phase:      one of proposed | active | gated | held | landed
              (the node's phase at that position — §4),
  content:    the snapshot payload — the same shape the host already
              persists (Machine.persisted_snapshot/1: {status, value,
              historyValue, context, children}, CENSUS §8),
  commitment: sha256 over the canonical bytes of content (§3),
  provenance: { receipt_refs, transition_refs, taken_by, taken_at } (§3)
}
```

A State is **data, not a phase**: it introduces no sixth phase and no new
event. The word "state" in the kernel means the five phases; the States
specialisation deliberately uses the capitalised **State** for the snapshot
artefact, and any code or doc that conflates the two is a defect against
this model. (The census confirms no sixth state exists anywhere in the
host today, CENSUS §8.)

## 3. Identity and provenance

- **Content identity.** A State is identified by the SHA-256 of the
  canonical bytes of its `content` — the estate's existing practice:
  manifest entries already carry `{bytes, sha256}` per skill (CENSUS §7),
  the receipt chain in `continuum_receipts` is the ledger's evidence
  record, and the kernel's `evidence` crate already contains a SHA-256
  implementation. Canonical bytes = the persisted snapshot bytes as
  stored, read raw, with no normalisation — the same canonical-bytes rule
  the byte link (W5) applies to Quantum Rainforest pages.
  **Honesty bound (from CENSUS §2, `docs/verification.md` verbatim):**
  "that SHA-256 matches its standard" is explicitly **Not proved** in the
  Rattle kernel; it is covered by tests, published vectors and agreement
  with the Rust twin. State identity therefore rests on a *tested*, not
  *proved*, hash — the model records this rather than upgrading it.
- **Provenance.** A State's provenance is resolvable in the ledger, or the
  State does not exist as a State (it is an unprovenanced blob): the
  `position.seq` must resolve to a row in `continuum_transitions`, and
  `receipt_refs` must resolve in `continuum_receipts` — the same
  resolve-before-accept discipline the Driver already applies to LAND
  evidence (layer-2 LAND discipline, CENSUS §6). A snapshot whose position
  or receipts do not resolve is refused, exactly as a refused phase step
  changes nothing.
- **Equality.** Two States are equal iff their commitments are equal.
  Same subject + same position + different commitment = a provenance
  defect (the record and the snapshot disagree), surfaced, never silently
  resolved — the Reconciler's ledger == flow == history discipline
  (CENSUS §8) is the model for this check.
- **Supersession.** States are immutable once taken. A later snapshot of
  the same subject is a *new* State at a later position; it supersedes by
  position order, never by mutation — the Data Mesh rule (corrections are
  new `v<n+1>` nodes, CENSUS §1) applied to snapshots.

## 4. Relationship to Phases and Continuums

- A **Continuum** (the graph + its transition record in
  `continuum_graphs` / `continuum_transitions`) is the history. A **Phase**
  is where a node stands in that history, governed exactly by the
  implemented table (CENSUS §6, reproduced from
  `kernel/core/phase/src/lib.rt`: five phases, nine events, `LAND` only
  from `active` with `evidence == true`, `landed` terminal, `RESUME`
  returns to the recorded origin, `REPROPOSE` the only backward edge).
  This model adds **no** transition and reads the table as law.
- A **State** is a snapshot *of* a position in that history: it names the
  phase the node held at `position.seq` and commits to the content the
  node held there. Read-back of a State = resolve position → resolve
  receipts → recompute commitment over the persisted snapshot bytes →
  compare. All three legs use machinery the census found LIVE
  (Ledger, Reconciler, `continuum_snapshots`).
- A State may be taken at any position, including historical ones
  (replay): because snapshots are already persisted for restore/replay
  (CENSUS §8), a State over a historical position is a commitment *about
  the record*, taken now, provenanced to the taker's receipt.

## 5. Coverage table — every element cited or marked novel

| # | Element | Status | Artefact / note |
|---|---|---|---|
| 1 | Five phases + nine events the State's `phase` field ranges over | CITED — live | `kernel/core/phase/src/lib.rt`; host `CosmoHost.Continuum.Machine` → Rust twin via `CosmoHost.Native.phase_step/4` (CENSUS §6) |
| 2 | Snapshot payload shape | CITED — live | `Machine.persisted_snapshot/1` `{status, value, historyValue, context, children}`; persisted in `continuum_snapshots` (CENSUS §8) |
| 3 | Transition record a State's position resolves against | CITED — live | `continuum_transitions` (seq-keyed), via `CosmoHost.Continuum.Ledger` (CENSUS §8) |
| 4 | Receipt chain a State's provenance resolves against | CITED — live | `continuum_receipts`; Driver layer-2 resolve-before-LAND discipline (CENSUS §6, §8) |
| 5 | Content hashing practice (sha256 + byte length as identity) | CITED — live as practice | Skills manifest entries `{bytes, sha256}` (CENSUS §7); kernel `evidence` crate SHA-256 (CENSUS §2). Hash correctness is test-covered, **not proved** (§3) |
| 6 | Ledger == flow == history consistency checking | CITED — live | `CosmoHost.Continuum.Reconciler` (`all_ok=true` at census) (CENSUS §8) |
| 7 | Domain-layer shape ("no state and no event", LAND discipline, LandGuard) | CITED — pattern | `CosmoHost.EventCurrents`, `CosmoHost.DataMesh` moduledocs (CENSUS §1). NOTE: both layers are **inert** as domain layers today (test-only callers; one live Driver hook for Currents) — the pattern is proven in code and tests, not in production traffic |
| 8 | The State record itself (subject + position + phase + commitment + provenance as one named artefact) | **NOVEL EXTENSION** | No such artefact exists in the host today; snapshots exist (row 2) but are unnamed, uncommitted and carry no position/provenance binding |
| 9 | Commitment over snapshot canonical bytes | **NOVEL EXTENSION** | Applies row 5's practice to row 2's payload; no existing code hashes a snapshot |
| 10 | Refusal of unresolvable States (position/receipt resolution as an acceptance rule) | **NOVEL EXTENSION** | Generalises the Driver's LAND-evidence resolution (row 4) to snapshot acceptance; not implemented for snapshots today |
| 11 | State equality / supersession-by-position semantics | **NOVEL EXTENSION** | Modelled on Data Mesh's immutable-version rule (CENSUS §1); no snapshot versioning exists today |
| 12 | A `states` kernel module (Rattle) specifying snapshot commitment + resolution | **NOVEL EXTENSION** | W4 scope. Kernel today has 11 crates, none for states (CENSUS §2) |
| 13 | Host counterpart serving State read-back | **NOVEL EXTENSION** | W4 correspondence-harness scope; no host module exposes snapshot read-back as States today |

Counts: **7 cited (rows 1–7) · 6 novel extensions (rows 8–13) · 0 naming-only**
— every novel element has a defined semantics (§§2–4) and a named later
wave that builds or checks it; nothing in this model is a rename of an
existing thing.

## 6. The demonstrable delta vs Event Currents

Currents answers *"how far has each consumer moved, and what checkpoint
proves it?"* — its evidence is progress. Mesh answers *"which version of
this product is certified landed?"* — its evidence is certification.
**States answers *"what exactly was true at this position, and can you
prove it from the record?"*** — its evidence is a content commitment bound
to a ledger position and resolvable receipts. Neither Currents nor Mesh
commits to snapshot content, binds a snapshot to a transition sequence
position, or refuses an artefact whose provenance does not resolve; the
States specialisation does all three (rows 8–11). That is the delta; it
is a semantics delta on existing live machinery, not new infrastructure.

## 7. What W4/W5 inherit from this model

- W4 kernel core: a `states` Rattle module specifying commitment +
  resolution under the standing proof scope (panic-freedom, termination,
  plus written `ensures` contracts) — and a host counterpart paired in the
  correspondence harness. Proof claims stop exactly where
  `docs/verification.md` stops: the hash's standard-conformance is
  test-covered, not proved (CENSUS §2), and Rattle's own caveats apply
  verbatim — "Research preview. Not maintained"; "the frontend's
  compilation of Rattle source to MIR is trusted"; "Our proofs end at a
  model of x86 and Linux, whose match with the real ones is tested, not
  proved."
- W5 byte link: the same canonical-bytes + commitment + derived-set-root
  construction, applied to Quantum Rainforest pages; States is the
  in-host instance of that construction, the byte link its cross-repo
  instance.
- Activation note (honesty): rows 8–13 are unbuilt. Building them makes
  States a layer in the Event Currents sense; until a host caller drives
  it, it would stand exactly where Currents and Mesh stand today —
  implemented, tested, inert. The model does not claim otherwise; W7's
  census re-run will classify States as it then stands.
