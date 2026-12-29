# Correspondence harness — Cosmo Logic Upgrade, W4 (lane B)

Purpose: every kernel module is paired with its named host counterpart,
and the pair is judged on **shared cases in CI** — the estate's existing
conformance pattern (`kernel/conformance/*.jsonl` replayed "against a
port binary, the Rattle proof core or its Rust twin", CENSUS §2)
extended to the new modules. A pair with no host counterpart yet is
recorded **specification-only**; a pair whose cases disagree is a
defect in whichever side the evidence indicts — never silently in
neither.

## Pairs

| Kernel module | Host counterpart | Standing at W4 | Shared cases |
|---|---|---|---|
| `phase` (existing crate) | `CosmoHost.Continuum.Machine` → Rust twin `Native.phase_step/4` | LIVE pair, existing conformance (`kernel/conformance/phase.jsonl`) | existing file, unchanged |
| `measures` (reconstructed, W4) | `CosmoHost.Cognitiveos.Kernel` §6.1 (Elixir, inert) | **SWEPT** — 43/43 cases identical (w4/sweep/); counterpart inert, so the pair is checked-but-not-live | `cases/measures.jsonl` (the sweep set, incl. the §10.5 ln_two pin) |
| `states` (new, W4) | — none yet (W2 model row 13: host read-back counterpart is a novel extension, unbuilt) | **SPECIFICATION-ONLY** | `cases/states.jsonl` (decision cases for resolve/supersedes/commitments_equal; they bind the future host counterpart when built) |
| `continuums` (new, W4) | `CosmoHost.Continuum.Ledger` + `Reconciler` (live, within-graph only) | **PARTIAL** — within-graph consistency is the Reconciler's live invariant; the cross-graph branch/confluence predicates have no host implementation yet | `cases/continuums.jsonl` (predicate cases; host leg runs only the within-graph subset until the cross-graph leg is built) |
| `canonical` (reconstructed, 50-upgrades W2) | `CosmoHost.Cognitiveos.Canonical` (Elixir, inert) | **SWEPT** — 36/36 value cases identical + 4/4 SPEC anchors; D-1 refusal divergence recorded (twin raises FunctionClauseError on negative/float inputs; the Rattle module refuses by u64 type — same decision, different mechanism) | `cases/canonical.jsonl` (38 cases) |
| `cycle` (existing crate) | — none (no Elixir caller of the NIF) | SPECIFICATION-ONLY (pre-existing; recorded, not created by this programme) | existing `kernel/conformance/cycle.jsonl` |

## Case format

One JSON object per line, in the idiom of the existing conformance
files: `{"module": ..., "fn": ..., "args": ..., "expect": ...}`. Cases
are generated from the same source that produced the sweep's reference
values (the Elixir port itself for measures) — never hand-typed
expectations, which is how a harness learns to agree with its own
typos.

## CI residence (landing step)

On repo landing, the harness runs as: (1) the Rattle crates' own
`rattle_test` targets; (2) a conformance replay step alongside the
existing `kernel/conformance/run.exs` invocations, replaying
`cases/*.jsonl` against the port binaries and the host counterparts;
(3) the measures sweep re-run against the Elixir port. A red leg blocks
the landing PR under this commission's merge rule (all-green CI).

## Coverage map (W4 exit state)

| Construct | Checked | Twin-only | Specification-only |
|---|---|---|---|
| measures | ✔ (case sweep vs the Elixir port, 43/43) | | ✔ (Rattle proof not yet run — staged) |
| states | ✔ (decision semantics fixed by cases) | | ✔ (no host counterpart; proof not yet run) |
| continuums | partial (within-graph leg live via Reconciler) | | ✔ (cross-graph predicates; proof not yet run) |
| phases | ✔ (existing conformance, live pair) | | |
| graphs (W5) | | | pending W5 |
| byte link (W5) | | | pending W5 |

"Checked" here means case-checked against the named counterpart. It
does **not** mean proved: no Rattle proof ran in W4 (staged modules,
occupied checkout, red load), and the standing scope statement applies
— proofs, when run, cover panic-freedom, termination and the written
ensures of the Rattle code, never the production host.
