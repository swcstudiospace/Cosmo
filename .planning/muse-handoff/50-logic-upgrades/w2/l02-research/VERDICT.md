# L-02 Remainder — Bounded Research Verdict: graphs `total_mass` overflow_add-total

Seat: Cosmo 50 Logic Upgrades, Plan Wave 4, Seat C (Core run run-20261230T015955Z-de17ff59)
Date: 2026-12-30 (AEDT)
Scope bound: ONE goal, taken as deep as the evidence goes. No PR opened.

## Pre-flight and lane state

- Realm: provision script reported `FAIL stage=install` (re-install refused on an
  already-installed workspace), but the prescribed probe —
  `realm-binding-check.py --workspace /home/administrator/src/repos/Cosmo --probe` —
  returned verdict **pass** (all 8 checks ok, muse-ssh attach evidenced, probe-attributed
  tool calls 303 → 307). Receipt:
  `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-30-50upgrades-w4-seatC.json`
  The probe PASS is the gate evidence; the provision install-stage refusal is recorded
  here as an anomaly for the coordinator, not silently smoothed.
- Governor: lane `cosmo-50upgrades-w4-seatC`, advisory mode, acquire decision PASS.
- Scratch clone: `/data/administrator/scratch/50-upgrades-w4-seatC/Cosmo`, HEAD
  `87cd6ab3ca82587518387cdaf4c4a0cd2ff7fd12` — matches the brief's origin/main exactly.
  No hand-made worktrees. No execution-risk check fired on the clone.

## The picked goal

**graphs `total_mass` — goal `overflow_add-total`** (the u64 addition
`total = total + receipt_counts[i]` inside the summation loop must be proved
overflow-free).

Catalogue citation: W2 landing-pack manifest addendum
(`.planning/muse-handoff/50-logic-upgrades/w2/w2-landing-pack-MANIFEST.md`,
"Landing-status addendum — W2 landing executed (2026-12-29)", deviation 8):
"Open goals: graphs total_mass overflow_add-total; measures fx_mul
overflow_mul/div, ln_from_z series-loop goals, ln_two returns-clause-pin, plus
the neff_micro/h_micro weight-bound chain." Register L-02 entry carries the same
remainder; Plan Wave 3 re-verified it stands (kernel/core/ on main has no graphs
or measures crate — confirmed again this run: `kernel/core/` at 87cd6ab3 lists
canonical, continuums, cycle, … states, … — no graphs, no measures).

Why this goal is the smallest: it is a single function
(`pub fn total_mass(receipt_counts: &[u64]) -> u64`, staged source
`~/workspace/programmes/cosmo-logic-upgrade-2026-12-29/w5/kernel/graphs/src/lib.rt`,
sha256 e389cb1c… per the W2 manifest §1), one loop, one arithmetic operation, and
its blocker is purely the per-element bound. Every measures goal additionally
needs either an i128 mul/div chain or the ln result-bound chain.

## Route 1 — Rattle-checker route: A NAMEABLE CONSTRUCT EXISTS

The W2 landing claim, re-verified against current sources, is precise about the
internal name and imprecise about the source surface:

- `EachItem` is indeed checker-generated and lives at the antt/logic level:
  `kernel/.rattle/rattle/logic/checker/src/Goals/EachItem.antt` (mod EachItem;
  `EachItem A Holds all = (index : ℕ) (item : A) → IsItem A all index item → Holds item`),
  generated from `rattle/compiler/proving/proof-terms/src/ownership/each.rt`
  (`self.about("EachItem", …)`), with the slice fact stated in
  `…/ownership/facts/items.rt:4,152`. It is not a source-contract (.rt) name.
- **But the pinned checker ships a source-level per-element predicate pattern in
  its own test corpus**, at the same pin Cosmo uses
  (`kernel/toolchain/RATTLE_COMMIT` = `3237c1496bb7566637d2bacf51c67d8c984d4e56`,
  unchanged since Cosmo PR #233, 2026-12-24 — i.e. the identical checker version
  the W2 landing ran against):
  - `rattle/compiler/proving/proof-terms/tests/examples/elements/ranges/src/lib.rt:31`:
    `requires { specs.Each bytes.now λ byte. byte < 256 }` on `fn small(bytes: &[u8])`,
    and lines 79–85 use nested `specs.Each … λ …` in `ensures` over slices, arrays
    and struct fields.
  - The predicate is **user-defined in the crate's own specs module**:
    `…/elements/ranges/specs/Lib.antt` defines
    `abbrev pub Each : {A : Type 0} → List A → (A → Type 0) → Type 0` /
    `Each {A} all Holds = (index : ℕ) (item : A) → get_elem? all index ≡ some item → Holds item`.
  - Cosmo's build accepts per-crate specs: `@rattle//bazel/rules.bzl` (rattle_library)
    globs `specs/**/*.antt` (rules.bzl:396, 451), so a Cosmo kernel crate can carry
    `specs/Lib.antt` exactly as the example does. None of the five landed Cosmo
    crates has a `specs/` folder (checked states/canonical/continuums/linkcheck/
    skill_identity) — the pattern was never tried in the estate; the landing's
    deviation-8 wording ("verified in the Rattle library and compiler sources")
    checked the generated name, not the checker's example corpus.

Minimal source snippet (as written into the research fragment, §Proof attempt):

```rust
pub fn total_mass(receipt_counts: &[u64]) -> u64
    requires each_bounded { specs.Each receipt_counts.now λ count. count ≤ 4294967295 }
    requires few_enough { length receipt_counts.now ≤ 4294967295 }
```

## Route 2 — source restructure

Route 1 yielded a construct, so no representation change is needed. The
formulation used is Route 1 plus the landing's own established devices, i.e. the
smallest restructure of the *proof surface*, not of the data:

1. `while` → `for i in 0..receipt_counts.len()` (the landing's deviation-7
   conversion applied to all five landed crates).
2. The per-element bound is named by `specs.Each` (above) with bound 2^32−1, and
   the length bound by `length … ≤ 4294967295` — the same device canonical's
   landed `escaped_len` uses (`requires { length bytes.now ≤ 3074457345618258601 }`).
   Together: total ≤ (2^32−1)² = 2^64 − 2^33 + 1 < 2^64, so the addition cannot
   overflow. The bound is a stated input bound of the same kind the staged
   header already asserts in prose ("the ledger's real counts are orders below
   this"); it is a proof precondition, not a claim about host data.
3. Loop invariant in `proofs/Invariants.antt`, following canonical's landed
   `escaped_len` invariant shape (`loop-i = λ now. now.total ≤ 6 * now.i`):
   `total_mass = record { loop-i = λ now. now.total ≤ 4294967295 * now.i; }`
   against `Rattle.cosmo_graphs.crate.given use total_mass-given`.
4. Cost, named: `largest_share` calls `total_mass`, so it must carry the same
   two `requires` (done in the fragment). Callers of either function inherit
   the obligation to discharge them — that is the contract working as intended.

## Proof attempt — outcome

Fragment written into the scratch clone at
`/data/administrator/scratch/50-upgrades-w4-seatC/Cosmo/kernel/core/graphs/`
(`src/lib.rt`, `src/tests.rt` — 3 case tests authored from the staged semantics,
`specs/Lib.antt`, `proofs/Lib.antt`, `proofs/Invariants.antt`, `BUILD.bazel`
mirroring the landed crates). Rattle fetched into the scratch kernel at the
pinned commit via `toolchain/fetch-rattle.sh` with
`RATTLE_SRC=/home/administrator/src/repos/Cosmo/kernel/.rattle`
("Rattle 3237c1496bb7566637d2bacf51c67d8c984d4e56 is at .rattle"); the canonical
checkout's `kernel/local/` compiler pointer (`/data/dev/rattle/bin/rattle`)
was copied in, as a fresh clone lacks it (first build failed on exactly that:
`ERROR: no such package 'local'` — fixed, not a checker result).

Two full checker runs (`bazel build //core/graphs:cosmo_graphs`), both killed
by my own timeboxes before the graphs crate's own steps were ever reached:

- Run 1 (timeout 1700s, Texas load1 ≈ 277): reached 44/74 actions, still inside
  the dependency steps (`Checking the logic of @rattle//bazel:checked_logic`,
  then `Checking the contracts of @rattle//library/core:core` at 847s+).
  `INFO: Elapsed time: 1702.127s … ERROR: Build did NOT complete successfully, BAZEL_EXIT:124`
- Run 2 (timeout 3500s, load1 ≈ 137–198): 30/32 actions cached or completed —
  including core contracts — but the single action
  `Checking the theorem of @rattle//library/core:core` ran **2656s alone** and
  was still running when the timeout fired:
  `Bazel caught terminate signal … [29 / 32] Checking the theorem of @rattle//library/core:core; 2656s … INFO: Elapsed time: 3502.882s, BAZEL_EXIT:124`
  Full log: `/data/administrator/scratch/50-upgrades-w4-seatC/build2.log`

Where it sticks, precisely: **not on the fragment**. Both runs died inside the
Rattle *library* dependency steps (checked_logic / core contracts / core
theorem) that every kernel crate build must pay once per fresh workspace
cache, at Texas load1 137–277. The graphs crate's own contracts/theorem steps —
the steps that would accept or reject `specs.Each` in `total_mass`'s requires
and the `loop-i` invariant — were never executed. Interrupted bazel actions are
not cached, so a re-run re-pays the core-theorem action; there is no cheaper
in-scope path (the QEMU test path in `kernel/toolchain/test.sh` runs the same
bazel build first).

## Closing verdict

**ROUTE IDENTIFIED BUT UNPROVEN.**

- Route 1 is answered with evidence: a nameable per-element bound exists in
  source contracts at the pinned checker — `specs.Each`, user-defined in a
  crate's `specs/Lib.antt`, demonstrated in the checker's own
  `elements/ranges` example. The W2 remainder's premise ("EachItem is
  checker-generated and not nameable") is true of the generated name and does
  not cover this source-level pattern.
- The remaining step is exactly one: re-run
  `cd /data/administrator/scratch/50-upgrades-w4-seatC/Cosmo/kernel && bazel build //core/graphs:cosmo_graphs`
  (then the `toolchain/test.sh` QEMU path for `cosmo_graphs_test`) in a window
  where the @rattle library core-theorem action can finish — either lower Texas
  load, a longer unbroken window (the action exceeded 2656s at load ~190), or a
  workspace whose bazel cache already holds the library steps (e.g. the
  canonical checkout's cache, which a scratch clone cannot share). If the
  graphs steps then reject the invariant step, the expected next work is a
  `total_mass-needs` proof term in `proofs/Lib.antt` discharging
  `overflow_add-total` from `known.each_bounded` via `omega`, in the shape of
  the checker's invariants example (`impl-Stack-push`'s `overflow_add-len`) —
  that refinement is named here, not attempted, because the needs record for
  this crate is only generated once its contracts step runs.
- The fragment is **not** claimed landable as-is: it is a complete,
  build-ready research artefact whose proof has not closed.

## Implication for the rest of the graphs+measures catalogue

Same blocker shape, one different tail:

- graphs' only other content (`largest_share`, `current`) shares total_mass's
  shape — `current` already landed-form (ensures only); `largest_share` needs
  no arithmetic bound of its own beyond carrying total_mass's requires.
- measures `fx_mul` overflow_mul/div and the `neff_micro`/`h_micro`
  weight-bound chain are the **same shape**: a per-element bound over
  `weights: &[i128]`, nameable by the identical `specs.Each` device (with an
  i128-appropriate bound, e.g. each weight ≤ SCALE as the staged header already
  states), plus a length bound. The route, if it closes for total_mass, should
  transfer mechanically.
- measures `ln_from_z` series-loop goals and `ln_two` returns-clause-pin are a
  **different** blocker: they need an ln result-bound chain the series
  invariant cannot carry — a statement about a function's *output* bound over
  60 iterations, not an input per-element bound. `specs.Each` does not address
  them; they remain a separate research unit.

## Disposition

- Scratch clone kept, named, at
  `/data/administrator/scratch/50-upgrades-w4-seatC/Cosmo` (fragment + `.rattle`
  + warm bazel cache: 30/32 dependency actions cached — a continuation re-run
  starts from run 2's cache, though the interrupted core-theorem action itself
  is not cached).
- Build evidence: run 2 log at
  `/data/administrator/scratch/50-upgrades-w4-seatC/build2.log`.
- No PR opened. No canonical-tree writes.
