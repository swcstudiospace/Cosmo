# The Upgrade Register — Cosmo 50 logic upgrades (W1, 2026-12-29)

**Deploy update (2027-01-01):** A-06, A-07 and A-09 landed via PR #496 (merge `219a5077`), clearing
the last stamp-held lane; the register now stands at 40 landed of 51 units (29 L + A-01, A-03, A-04,
A-05, A-06, A-07, A-08, A-09, A-10, A-11, A-12). Release `219a507796b0` (main `219a5077`, alloc
`2001f23c`, image `f5984dab`, `/ready` 8/8) is live since 2027-01-01 with all landed A-series code
baked into the VM image (the 2026-12-31 release `48ae6d41` never rebuilt the image; the VM ran
`21beb324`).

## The count, stated honestly

Ove commissioned **50** logic upgrades. The evidenced sources yield
**39 discrete upgrade units** before any splitting. The programme
scopes to **39**, and says so: the missing 11 do not exist in the
record and will not be manufactured (never-pad rule — existing work is
labelled baseline/conformance, never counted as new scope).

Sub-task structure inside a unit (e.g. F-41's SUBSTRATE-403/404/405,
F-44's SUBSTRATE-396…401) is tracked as sub-issues of that unit, not
counted as separate upgrades.

Sources reconciled (each read in full by the coordinator):
- **LR** — the logic-upgrade programme's W7 record, ambiguity register
  A1–A8 (`cosmo-logic-upgrade-2026-12-29/w7/W7-RECORD.md`)
- **CE** — the logic census, 23 constructs
  (`cosmo-logic-upgrade-2026-12-29/CENSUS.md`)
- **BP** — the Cosmo Build Plan inventory, F-01…F-47 + U-01…U-05
  (`cosmo-build-plan/BUILD-PLAN.md`)

Excluded by the commission: **F-42, F-43, F-45** (owner-held) and the
**gate fd fix** (re-port W12 owns it). Cross-referenced items are
counted once, at their build home, and named at their other citations.

## The register — 39 units

### W1 — Census & the upgrade register
| ID | Unit | Source |
|---|---|---|
| L-01 | **A2 Core ci-ship re-dispatch** (process). Attempted at this programme's W1: refused `same-tool-non-terminal-run` (re-port run `run-20261228T214536Z-9fef98e1` still running, verified live). Re-fires when that run closes; fallback Core run `run-20261228T230913Z-588175eb` (workbook-select) carries this programme meanwhile. | LR A2 |

**W1 resumption status (Plan Wave 1 reconciliation, 2026-12-30):** **L-01 PARTIAL** — the re-dispatch was not evidenced as completed at the stop; the resumption's own Core runs (Plan Wave 1 `run-20261229T202029Z-29996d24`, Plan Wave 2 `run-20261229T204434Z-563df330`) are the live vehicle. Marking: `partial — re-fire/close-out owed`.

**Plan Wave 4 close-out (2026-12-30): L-01 SUPERSEDED-CLOSED.** The literal
re-fire remains impossible: the blocking re-port ci-ship run
`run-20261228T214536Z-9fef98e1` is still non-terminal (`running`,
`interrupted: true`, untouched since 2026-12-28T21:45:42Z), so a fresh
ci-ship dispatch is still refused `same-tool-non-terminal-run`; the
fallback workbook-select run `run-20261228T230913Z-588175eb` is likewise
still non-terminal. Both records belong to the tool re-port programme;
this programme does not transition another programme's run. The
re-dispatch's purpose — carrying the logic upgrades through Core — was
discharged by this resumption programme's own Core execute-wave runs:
Plan Waves 1–3 (`run-20261229T202029Z-29996d24`,
`run-20261229T204434Z-563df330`, `run-20261229T234717Z-e75fefe8`) all
closed `done` on evidenced verdicts, and Plan Wave 4 runs under
`run-20261230T015955Z-de17ff59`. Closed as superseded on that evidence;
the act itself never fired and is not counted as landed.

### W2 — Logic-programme landing (A1) + canonical.rt (A3)
| ID | Unit | Source |
|---|---|---|
| L-02 | **A1 repo landing**: one branch + PR per repo — Cosmo (kernel modules, models as repo logic reference, correspondence harness cases) and supercompute (byte-link generator + registry) — with Rattle proof runs at landing, incl. the `measures` proof (discharges BP U-05). | LR A1; BP U-05 |
| L-03 | **A3 `canonical.rt` reconstruction** via the W4 sweep method (re-derive from the Elixir twin `canonical.ex`, case-sweep against it). Also discharges BP F-30 (canonicalisation), counted here only. | LR A3; CE §2; BP F-30 |

**W2 landing status (2026-12-29):** **L-03 LANDED** — the canonical crate
landed in Cosmo PR #346 (merged `bf25ffdd`, genuine 5/5, all-green CI),
proved under the Rattle checker and case-tested 7/7 under QEMU.
**L-02 LANDED WITH A NAMED REMAINDER** — supercompute half merged
(supercompute#52); Cosmo half merged in PR #346: 5 of 7 kernel modules
(states, skill_identity, canonical, continuums, linkcheck) proved +
tested, the correspondence harness + case sets, the three models, and
the 152-entry skills commitments registry. **Remainder:** the `graphs`
and `measures` modules are held back in the landing pack — their
remaining proof goals need a per-element input bound (`EachItem` is
checker-generated, not nameable in source contracts) and, for
measures, an ln result-bound chain the series invariant cannot carry.
Full open-goal catalogue in the W2 manifest addendum. BP U-05 (the
`measures` proof) therefore remains open with the remainder.

**Plan Wave 4 bounded research (2026-12-30): ROUTE IDENTIFIED BUT
UNPROVEN — and the remainder's premise is corrected.** For the picked
goal (graphs `total_mass`, goal `overflow_add-total`, catalogue deviation
8) a nameable per-element bound DOES exist in source contracts at the
pinned checker (3237c149, unchanged since PR #233): `EachItem` is indeed
checker-generated, but the checker's own test corpus demonstrates a
source-level pattern the W2 landing never tried — a user-defined
`specs.Each` in the crate's own `specs/Lib.antt` over `get_elem?`
(`proof-terms/tests/examples/elements/ranges/src/lib.rt:31`); Cosmo's
`rattle_library` globs `specs/**/*.antt` and none of the five landed
crates has a `specs/` folder. A fragment using that pattern (plus
canonical's length-bound device and landed invariant shape) was authored
in the research clone. The proof attempt did NOT fail on the fragment:
two `bazel build //core/graphs:cosmo_graphs` runs were killed by the
seat's own timeboxes inside the Rattle library dependency check (one
action, `Checking the theorem of @rattle//library/core:core`, ran
2,656 s alone at Texas load1 ≈137–277); the graphs crate's own steps
never executed. The exact remaining step: re-run that one build (then
the QEMU `test.sh` path) in a lower-load/longer window or a warm-cache
workspace; the clone + warm cache (30/32 actions) are preserved at
`/data/administrator/scratch/50-upgrades-w4-seatC/Cosmo`, verdict file
`L02-RESEARCH-VERDICT.md` alongside. Catalogue implication: measures
`fx_mul` and the `neff_micro`/`h_micro` chain are the same shape (the
`specs.Each` route should transfer); the measures `ln_from_z`/`ln_two`
pin is a different blocker (output-bound chain) and remains a separate
research unit. **L-02 remains partial** — remainder narrowed, not
discharged.

### W3 — Host specialisation builds
| ID | Unit | Source |
|---|---|---|
| L-04 | **States artefact + host read-back** (novel element of the States model, specified and case-bound, unbuilt). | LR §1 |
| L-05 | **Cross-graph branch/confluence checking** (novel element of the Graphs model). | LR §1 |
| L-06 | **Refusal recording** (novel element named at the logic programme's close). | LR §1 |
| L-07 | **Spacetime host module** — `CosmoHost.Spacetime` code; today only its SPEC.md exists as data. | CE #14 (ABSENT), §3 |

**W3 landing status (verified at the Plan Wave 1 reconciliation, origin/main `14fe4039`):** **L-04…L-07 LANDED** — PR #351, merged `101bb8bd` (States artefact + host read-back; cross-graph branch/confluence checking; refusal recording; Spacetime host module — `cosmo_host/lib/cosmo_host/spacetime.ex` + `spacetime/` on main, verified by listing).

### W4 — Superpositions truth-alignment (the six divergences, CE §5)
The normative source is SOUL.md. The logic programme's two-floor
reconciliation (LR A5) is a **novel reading, not an owner ruling** —
it is NOT silently adopted; A5 rides this wave as a prepared Decision
for Ove (see Decisions below).
| ID | Unit | Source |
|---|---|---|
| L-08 | **D1 — 0.92 Truth floor** in the live `superpose` tool (today the hard floor is 5/10; 0.92 exists only in the inert kernel cycle crate). | CE §5.1 |
| L-09 | **D2 — gate-owner collapse path** (SOUL collapse condition 1: explicit user/gate-owner choice; today collapse is judge/fallback scoring only). | CE §5.2 |
| L-10 | **D3 — Power veto absolute** (today Power is a 0–10 score folded into fallback ranking). | CE §5.3 |
| L-11 | **D4 — Beauty soft veto** (rework, else ship the plain true version; today Beauty is ranking only). | CE §5.4 |
| L-12 | **D5 — durable ledger archive** of the choice, rationale, rejected branches and evidence (today an in-result text archive only; nothing is written to the continuum ledger). | CE §5.5 |
| L-13 | **D6 — continuum integration** (branches as continuum nodes / CognitiveOS weight vectors; today branches are child agent sessions only). | CE §5.6 |

**W4 landing status:** **L-08…L-13 LANDED** — PR #353, merged `c84ab805` (2026-12-29 23:13 AEDT, after the stop snapshot). Superpose verification on current main (Plan Wave 2, 2026-12-30): `superpose_test.exs` + `superpose_archive_test.exs` — **38 tests, 0 failures** at origin/main `14fe4039`. The preserved W4 scratch clone is superseded preservation state (working files byte-identical to main for 3 of 4 files; the 4th differs only by main's own 2-line test stub from `3cb8925c`) and was dispositioned by Plan Wave 2 under the scratch-clone law (see the programme record).

### W5 — Inert-layer activations
| ID | Unit | Source |
|---|---|---|
| L-14 | **A8 production row-presence verification** — Databend queries for Event Currents / Data Mesh / CognitiveOS tables. Runs FIRST in W5: it decides what is real before any activation build. | LR A8; CE §8 |
| L-15 | **Event Currents domain layer activation** — callers/supervision for the inert layer (one live Driver hook exists; nothing creates streams/subscriptions/epochs). | CE #6 |
| L-16 | **Data Mesh domain layer activation** — every non-self caller today is a test. | CE #7 |
| L-17 | **Kernel deliberation cycle caller wiring** — `Native.cycle_new/cycle_step` have no Elixir caller outside `native.ex`. | CE #10 |

### W6 — CognitiveOS pack audit + activation readiness
| ID | Unit | Source |
|---|---|---|
| L-18 | **A4 full QR pack-currency audit** — every level's `SKILL.json` provenance sha256 vs the current supercompute source (today: level-01 spot-check only; bundle provenance commit `695aa4eb` predates supercompute HEAD `fc99ee43`). | LR A4; CE §4 |
| L-19 | **A6 CognitiveOS activation readiness** — flag/caller wiring prepared; activation itself stays a gated future step. Also discharges BP F-28, counted here only. | LR A6; CE #12; BP F-28 |
| L-20 | **A7 supercompute source repairs** — flat-page filenames/titles diverge from the SOUL.md 21-module table from level 08; supercompute CLAUDE.md has no SECTION 5 banner. (In the evidenced remainder register; not named in the commission's scope line — included and flagged as such.) | LR A7; CE §§3–4 |

**L-20 status (Plan Wave 4 verify-first, 2026-12-30): VERIFIED, NOT
BUILT — patch plan recorded.** Both A7 defects are proven with precise
boundaries. Claim 1: filename divergences from the SOUL.md table are
exactly 9 files (08, 11, 12, 14, 15, 16, 17, 18, 20); the "from level
08" boundary is exact for filenames, but titles diverge in only 3 cases
(11, 19, 20) — for the other six the internal titles already carry the
table names, so the census's "filenames/titles" overstates the title
half. The structured `levels/NN-<slug>/` directories match the table
exactly; the served QR pack is unaffected. Claim 2: CONFIRMED and
deepened — CLAUDE.md has no SECTION 5 banner because the whole section
is gone (lost in commit `d7c9778`, "Merged CognitiveOS"); the body
(~172 lines, `SECTION 5: CODE ANALYSIS & GENERATION`) survives in
predecessor blob `1da5a85` lines 905–1076. No build was landed, for two
named reasons: (a) the 9 renames collide with the byte-link registry
landed by supercompute PR #52 (this programme's own L-02 supercompute
half), which certifies the flat pages by exact path under a Merkle
root — renaming invalidates the registry and forces its regeneration;
(b) SECTION 5 is a content restoration (an editorial decision), not a
banner insertion. The full patch plan (9 `git mv` renames, 3 title
edits, the reference sweep list, registry regeneration, SECTION 5
restoration source) is recorded in the programme's WAVE4-EXECUTION.md.
Duet's "folder on another feature branch" note is stale: that branch
(`feat/logic-bytelink-registry`) is merged (PR #52); the pages are
byte-identical on the branch, local main and origin/main, so the repair
belongs on a fresh branch off origin/main when authorised. **L-20
remains absent (verified, deferred with reasons).**

**W5 + W6 landing status (Plan Wave 3, 2026-12-30):** **L-14…L-19 LANDED.**

- **L-14 LANDED (verification unit)** — A8 row-presence answered through the host's own Databend query path: kernel shared tables real and populated (continuum_graphs 141, continuum_transitions 1,432, continuum_receipts 6,201, continuum_snapshots 440); all 9 layer tables ABSENT pre-flip. The layers had never run against production.
- **L-15 LANDED** — PR #427, merged `5562b5ff`. EventCurrents.Activation worker (registry ensure, host lifecycle stream, host subscription drive; fail-soft). Includes the proof-driven DDL fix: the registry DDL claimed UNIQUE/PRIMARY KEY constraints Databend's parser rejects — `ensure_tables/0` could never have created the tables in production; now in the host's constraint-free dialect.
- **L-16 LANDED** — PR #429, merged `770b0b71`. DataMesh.Activation worker (registry ensure; host product `continuum-ledger` registered only when the registrar token is provisioned server-side, per the layer's F-4/F-22 credential gate). Same DDL dialect fix (column- and table-level PRIMARY KEY).
- **L-17 LANDED** — PR #430, merged `59517d39`. Superpose.Cycle drives one full kernel cycle per fresh verdict; the trace rides the run record (`kernel_cycle`) and the report. Named seams recorded in the module: the kernel's 3..9 open bounds (fewer answered branches — the twin is not driven, and the trace says so), the surge Beauty+Power standing bar `decide/3` does not apply, and the explicit-choice below-floor divergence vs SOUL collapse condition 1 (surfaced, not settled — the A5 Decision stays the owner's).
- **L-18 LANDED (audit unit)** — independent A4 pack-currency audit: **30/30 MATCH · 0 STALE · 0 MISSING** (25 entries vs supercompute origin/main `dff8c051`, unchanged since provenance commit `695aa4eb`; 5 spec entries vs the Cosmo spec tree). Agrees with Duet's disposition.
- **L-19 LANDED (readiness)** — PR #432, merged `bab20846`. RuntimeServer holds the live `%Runtime{}` in the application tree; `Cognitiveos.route_transition/3` routes through it when the flag is on and delegates to the Driver untouched when off (default — production behaviour unchanged); Harness's four transition sites wired. **Activation itself stays gated**: the flag flip and the superposition-opening policy are the owner's future step.
- **Wave 3 production proof** (booted-path, not the flip): all three layers' `ensure_tables/0` driven against production Databend — 9/9 layer tables created, registry insert/fetch/delete round-trip verified, all 9 dropped, pre-state restored exactly (proof outputs in the programme record). The full production lifecycle remains **FLIP-PROOF**, carried to the closing package.
- **L-02** unchanged: partial, remainder (graphs + measures Rattle goals) re-verified still blocked on the checker-generated `EachItem` contract surface; queued as a bounded research unit in Plan Wave 4.

### W7 — Build Plan PARTIAL upgrades
| ID | Unit | Source |
|---|---|---|
| L-21 | **F-15 `skill_read` serving** — bounded-action relaunch leg. Production changed after BP was written (release flip to `d2747e4d7b05`, 2026-12-29; connector allowlist widened to 32 names): W7 verifies current serving state first and builds only the remaining gap. | BP F-15 |
| L-22 | **F-16 `forge_run` serving** — same relaunch. Host-side serving state only: Ove's 2026-12-27 ruling keeps `forge_run` outside the connector allowlist, unchanged by this unit. | BP F-16 |
| L-23 | **F-17 `dispatch` serving** — same relaunch; same allowlist note as L-22. | BP F-17 |
| L-24 | **F-20 transitions driver path — DISPOSITION** (not a build here): the build is owned by Substrate Leverage W4 under owner ruling ⑤. This unit verifies/tracks its landing and re-classifies F-20 on evidence. | BP F-20 |
| L-25 | **F-26 kernel proof evidence** — run the kernel proof check (`toolchain/test.sh`) and file a Muse-generated receipt; today "proved" is the repo's own description, not a generated receipt. The production-runs-the-Rust-twin relationship is unchanged and stated, never upgraded. | BP F-26 |
| L-26 | **F-27 Rust twin conformance** — verify/extend conformance coverage: turn transcripts and phase/cycle step vectors answered exactly by both sides (CI `kernel.yml` + `host-ci.yml`). | BP F-27 |
| L-27 | **F-35 Phase-130 lakehouse configuration — DISPOSITION**: owned by SI Redeploy W4 under ruling D2 (SUBSTRATE-401). The SI Redeploy programme completed 2026-12-29, after BP was written — this unit verifies the landed configuration on evidence and re-classifies. | BP F-35 |
| L-28 | **F-39 EXPChain witness-quorum first live re-verification** — machinery is in production (substrate PR #521); the first live run is blocked by externals R-1/R-2. Verify-or-reclassify on evidence. | BP F-39 |
| L-29 | **F-40 EXPChain EVM anchoring leg** — fails closed hourly: `SUBSTRATE_EVM_GENESIS` unset (R-2), provider RPC down (R-1). Externally blocked; verify-or-reclassify. | BP F-40 |
| L-30 | **F-47 Session Provider bridge durable fix** — supervisor restores the forwarder too, or the unit made fall-proof (falls #29–#45+ on record, each reinstalled by hand). | BP F-47 |

**W7 resumption status (Plan Wave 1 reconciliation, 2026-12-30):** **L-21 PARTIAL — verify-only remainder** (`skill_read` is in the host's served set on main and in the production 105-tool roster after the 2026-12-30 connector widening; this programme's own verification of current serving state is still owed — no build gap is currently evidenced). **L-22 SUPERSEDED-CLOSED** and **L-23 SUPERSEDED-CLOSED** — host-side serving exists on main and both `forge_run` and `dispatch` are in the production 105-tool roster; the register's premise (the 2026-12-27 ruling keeping them outside the connector allowlist) was reversed by the owner's 2026-12-30 full-roster directive. No build remains for either unit.

**W7 status (Plan Wave 4, 2026-12-30):**
- **L-21 PARTIAL — unchanged.** Its verify-only remainder is still owed:
  the verification seat was stopped by the runtime execution-risk check
  on its fresh scratch clone before any unit ran (banked: canonical HEAD
  verified, fresh Realm PASS, register read). Resumption needs the
  owner's unblock stamp for `/data/administrator/scratch/50-upgrades-w4-seatA/Cosmo`.
- **L-24 LANDED (disposition).** The ruled outcome exists in production
  on live evidence: `kanbanos_bridge.continuum_transitions` is flowing
  (1,500 rows, max(at) 2026-12-30T01:31:56Z, read via the plane DSN this
  wave) and `substrate-databend-sync.timer` runs on a ~15-min cadence.
  Attribution gap recorded: the flow resumption coincides with the
  substrate lane's own continuum data-plane work; Substrate Leverage
  W4's own closure paperwork was never filed (its state file still
  shows W4 "waiting") — a record residue for that programme, not code.
- **L-25 ABSENT — verification blocked** (same execution-risk stop as
  L-21; the kernel proof run and the `kernel/`-unchanged check were not
  executed). Duet's kernel.yml citation remains unverified by this
  programme.
- **L-26 ABSENT — verification blocked** (same stop; conformance
  coverage not inventoried, suite not run).
- **L-27 LANDED (disposition).** SI Redeploy W4 §10 executed the
  remainder (PR #655, gate exception, merged `4206ef7e`): write-period
  committed for 2026-12-25/26, chain-parity MATCH both days,
  `SUBSTRATE_ICEBERG` flipped shadow → enforce, SUBSTRATE-400/401 Done
  (Plane read-back verified at the time). Live re-verification this
  wave: `SUBSTRATE_ICEBERG=enforce` present in the production env;
  substrate `/healthz` healthy. Neighbouring residue (not L-27):
  archive days 2026-12-24 and 2026-12-27 still diverge
  Greptime↔warehouse and were never written to the lakehouse.
- **L-28 ABSENT — still externally blocked, re-verified 2026-12-30.**
  R-1 live: `POST https://rpc1-testnet.expchain.ai` `eth_blockNumber`
  → Cloudflare error 1033 (origin unreachable), identical to the SI
  Redeploy audit finding. R-2 live: `SUBSTRATE_EVM_GENESIS` name absent
  from the production env (presence check only). Posture amendment the
  register did not yet reflect: `SUBSTRATE_EVM_ANCHOR` was set to `off`
  by an env edit of 2026-12-29 18:33 UTC — which seat/programme flipped
  it is not recorded in any record read this wave (flagged). SUBSTRATE-406
  remains Backlog, gated on R-1/R-2/R-3.
- **L-29 ABSENT — still externally blocked; mechanism description
  corrected.** "Fails closed hourly" was true until 2026-12-29 ~06:00
  UTC; since the 18:33 UTC env edit set `SUBSTRATE_EVM_ANCHOR=off` the
  leg no longer runs at all (2026-12-30 hourly anchor runs show only
  `[anchor-soon]` successes). The block is masked by the leg being
  switched off, not resolved. Unblocking needs R-2 genesis sourcing,
  R-1 RPC recovery, re-enabling the leg, and R-3 (owner faucet switch)
  for full SUBSTRATE-406 activation.
- **L-30 LANDED.** The durable fix is built and proven on the VM:
  `~/workspace/harness/forwarder-supervision/supervise-once.sh`
  (bridge-idiom one-shot check/restore/verify: pid + heartbeat-age
  probes, stall kill, tunnel-live gate, bounded stop at ≥3 falls/hour,
  `supervisor.PAUSED` kill switch, own incidents ledger) plus the
  `forwarder-watchdog` hook (60 s, detect-only) driving it. The systemd
  vehicle is blocked in this VM context (no user bus) — the constraint
  is recorded in the supervisor header. Controlled test 2026-12-30:
  live forwarder pid 48641 killed; supervisor restored it as pid 402266
  in ~7 s; consumers recreated, heartbeat advancing, lag 0/0/0,
  `dropped_total` unchanged at 2. Duet's "whether the bridge is still
  used" premise is refuted on evidence: the bridge carried two
  completed proof dispatches the same morning.

**W7 verification status (Plan Wave 4 Seat A continuation, 2026-12-30, under the owner's stamp of 15:29 AEDT; clone at origin/main `3f49ba15`):**
- **L-21 LANDED (verification unit)** — the verify-only remainder is discharged by this programme's own live check: `skill_read` called through the custom.cosmo connector against the production host returned the real carried content for `quantum-rainforest/qr-level-01-seeds-quantum-genesis` (5,650 bytes, SKILL.json body) — receipt `l21-skill-read-receipt.json` in the programme record. On main, `skill_read` sits in KeptTools' bounded actions with its own dispatch clause. No build gap exists. (Duet's "served and on the connector" disposition is confirmed, not merely repeated.)
- **L-25 PARTIAL — remainder narrowed to the local generated receipt.** Duet's cited run 52483531752 was verified firsthand (workflow "kernel", job "kernel conformance", success, head `101bb8bd`), but its companion claim that `kernel/` has not changed since is **false at current main** — four commits landed after `101bb8bd` (the continuum edge-case series). A generated proof at the current kernel state does exist: `kernel.yml` — whose "Bazel tests" step is `toolchain/test.sh` verbatim — ran **success at `a014f489`** (2026-12-30T01:46Z). This seat's own local run was then executed in the stamped clone: both documented pre-steps completed (fetch-rattle pinned `3237c149`; the gitignored `kernel/local/` shim replicated from canonical), and the run progressed into the Rattle `checked_logic` self-proof under QEMU (action 33/75) but did not complete in this lane's window under Texas load ~190 — stopped by the seat, logs + warm bazel cache preserved in the clone's evidence dir (`L25-RECEIPT.md`). Remaining step, exact: re-run `bash kernel/toolchain/test.sh` in that clone in a lower-load window and file the completed log as the local receipt.
- **L-26 LANDED (verification unit)** — F-27 conformance coverage verified at current main: `kernel.yml`'s "Conformance, Rattle and Rust on the same files" step runs both twins over the same vectors (`turn/*.jsonl`, `phase.jsonl`, `cycle.jsonl`, `verify.jsonl`, `distro.jsonl`) and the workflow's runs on main are **success at `a014f489`** (2026-12-30T01:46Z, the machine-1.3.0 head) and at `8de6d40f`. Duet's cited run 52483531752 (kernel conformance job, success, head `101bb8bd`) is accurate — and superseded as the freshest evidence by the `a014f489` run, since `kernel/` changed after `101bb8bd` (the continuum edge-case landings).

Cross-referenced, counted at their build homes (not here): F-28 →
L-19 · F-29 → L-08…L-13 + L-02 + L-14 · F-30 → L-03 · F-31 → L-21 +
L-18.

### W8 — PLANNED features
| ID | Unit | Source |
|---|---|---|
| L-31 | **F-36 Verify-through-Polaris** (SUBSTRATE-352 remainder: archive verify reads through Polaris, not the retired raw-S3 catalog). | BP F-36 |
| L-32 | **F-37 BendSQL plane-user surface** (SUBSTRATE-399: a configured plane-user DSN; W3 parity ran over the HTTP query API). Verify against the SI Redeploy W4 record at wave start; build the residue. | BP F-37 |
| L-33 | **F-41 W6 proven verifier** (SUBSTRATE-403 parent; 404 chain path; 405 verifier scoping — canonicalisation first). The 406 EXPChain activation leg stays gated on R-1/R-2/R-3 and is not part of the buildable unit. | BP F-41 |
| L-34 | **F-44 dataplane tables & configurations** (SUBSTRATE-396 parent; 397/398/400). SI Redeploy's W4 landed after BP was written (namespace `cosmo`, 15 `kanbanos_bridge` tables, consumers 14→17 per its close record): verify-and-close on evidence; build only the residue. | BP F-44 |
| L-35 | **R7-1 Databend catalog namespace-load 401** — `SHOW TABLES IN substrate_iceberg.*` returns Polaris 401 "Failed to verify the token" (Databend's cached catalog token rejected); database listing, cached-metadata reads, fresh-token Polaris, enforce, writer and lakehouse paths unaffected. Fix in the substrate lane. | SI Redeploy W7 record (R7-1) |

**W8 status (Plan Wave 4, 2026-12-30):** the build seat was stopped by
the runtime execution-risk check on its fresh substrate clone
(`/data/administrator/scratch/50-upgrades-w4-seatB2/agent-substrate`,
at `de9a709d`, clean) before any source verification or build; resumption
needs the owner's unblock stamp for that path. Record-level findings
banked before the stop:
- **L-31 ABSENT — residue confirmed open.** SI Redeploy W3 record: the
  verify-through-Polaris leg of SUBSTRATE-352 remains open (dropping
  `spike_cat` removed the raw-S3 third leg; `iceberg_archive.py verify`
  failures belong to 352's remainder). Source verification + build owed
  post-unblock.
- **L-32 LANDED-WITH-LIMITATION** on the owning programme's evidence:
  SI Redeploy W4 §1 records SUBSTRATE-399 DONE — plane-user DSN
  configured (estate env-file pattern, user `omega_prime`, database
  `kanbanos_bridge`, endpoint 127.0.0.1:18000) with bendsql receipts
  proving the plane-user surface live. Named limitation (vendor-build
  fact): the plane user cannot be granted SELECT on external-catalog
  objects on Databend v1.2.881 (GRANT → error 1104 "not implemented");
  catalog reads run as root until a Databend build implements catalog
  grants. Clone-side confirmation that no repo-side DSN surface is
  missing is still owed post-unblock — a confirmation, not a build.
- **L-33 LANDED** on the owning wave's evidence, with a coordinator
  scope ruling: the proven-verifier core landed in substrate PR #656
  (merged, final head `cadc63f0`) — canonicalisation, descriptor and
  skill-artefact twins, hash-chain writer/reader; Plane SUBSTRATE-403/
  404/405 Done (read-back verified at the time); SUBSTRATE-406 untouched
  (gated on R-1/R-2/R-3, correctly excluded). The W6 record's named
  follow-ons — (1) wiring the verifier into the MCP audit gate,
  (2) Postgres chain store + migration, (3) `SUBSTRATE_TOOLCALL_VERIFIER`
  config plumbing, (4) the parked Rattle-serving step — are ruled
  follow-ons of a closed wave, NOT L-33 residue: the unit is the
  verifier the W6 wave scoped and landed. Source-presence confirmation
  of #656 on current main is owed post-unblock (a confirmation, not a
  build).
- **L-34 LANDED (verify-and-close).** SUBSTRATE-396 → Done at SI
  Redeploy W7 (close note, read-back verified): 397 Done (namespace
  `cosmo`, 15 `kanbanos_bridge` tables, counts reconciled), 398 Done
  (consumers 14 → 17), 399 Done-with-limitation (see L-32), 400/401
  Done. Live re-verification this wave: all three SUBSTRATE-398
  consumers still present by name in the JetStream monitoring endpoint;
  `SUBSTRATE_ICEBERG=enforce` persists. Residues named, none of them
  L-34 builds: R7-1 (= L-35), the 2026-12-24/27 archive-day divergence
  (substrate lane, no Plane home named), the SUBSTRATE-399 catalog-grant
  limitation.
- **L-35 ABSENT — not diagnosed.** The build seat's stop preceded any
  live reproduction or source diagnosis; the W7 symptom statement
  stands as the starting point.

**W8 landing status (Seat B2 continuation, 2026-12-30, under the owner's stamp of 15:31 AEDT; runner-recovery merge sequence, 2026-12-31):**
- **L-31 LANDED.** Built in substrate PR #692 (head `f0e10696`): verify's default catalog table `spike_cat` → `polaris.archive.ledger_receipts`, result key renamed `databend_polaris_count`; 42 unit tests passed in the tool's own venv; branch live proof `ok: true` (polaris 6453 == pyiceberg 6453). After GitHub runner recovery, PR #692's re-run checks were all green (CI, Bazel, Muse Review — success) and the PR merged 2026-12-30T17:03:19Z, merge commit `43943c5945854489ca259019e5b1bfa47a6f771c`. Deployed per the tool's documented pattern: `git archive` of the merge sha → `/data/opt/substrate-iceberg-archive/releases/43943c5945854489ca259019e5b1bfa47a6f771c/`, `current` symlink flipped from the `a8918ef7` release. Deployed verify, run from the deployed copy under the production env: `{"ok": true, "catalog_consistent": true, "databend_polaris_count": 6929, "pyiceberg_scan_count": 6929, "source_count_now": 6931, "source_ahead_by": 2}` — source-ahead is the intra-hour accrual. (A first deployed run minutes earlier caught Databend's cached catalog snapshot at 6453 and read `ok: false`; the re-run after its refresh agreed — recorded, not smoothed.)
- **L-32 CONFIRMED** (Seat B2 continuation, clone-side + live): bendsql as the plane user answered live (Databend Query v1.2.881, `omega_prime`; `kanbanos_bridge.continuum_receipts` count live; `polaris` databases visible). The limitation stands exactly as recorded: as `omega_prime`, reading `polaris.archive.ledger_receipts` returns error 1063 (Select privilege required) — catalog grants remain unimplemented on v1.2.881 and catalog reads run as root until a Databend build implements them.
- **L-33 CONFIRMED** (Seat B2 continuation, source-presence + suite): substrate PR #656's merge (`44e29eb2`) is an ancestor of `de9a709d`; `packages/mcp-server/src/toolcall-verifier.ts` present at HEAD (30,374 bytes) carrying the full named surface; its suite runs 36 pass / 0 fail. The coordinator's scope ruling stands: the W6 follow-ons are follow-ons of a closed wave, not L-33 residue.
- **L-35 LANDED (diagnosis).** R7-1 diagnosed on Polaris-log + live-reproduction evidence: exactly 24 `Failed to verify the token` events in one burst, 2026-12-28T21:40:35Z → 21:41:17Z (the W7 probe window), zero in the ~31 hours before the diagnosis; a full live reproduction passes every operation that failed then; neither container restarted and no credential rotated — the path healed on its own (mechanism recorded as inference in the programme record, never as fact). The unit's deliverable — the diagnosis — is complete; there is no defect to land a fix against. Residual action if it recurs: capture the failing token's claims and Databend's catalog-token cache state at failure time.
### W9 — Unverified resolutions
| ID | Unit | Source |
|---|---|---|
| L-36 | **U-01 native crates** (`cosmo_native`, `cosmo_executor`, `trading_core`, `witness_program`): per-crate function and live invocation verified from source, or honestly closed. | BP U-01 |
| L-37 | **U-02 Wanda attestation canister**: verified or honestly closed. Note: SI Redeploy D10 removed Wanda from the plan, and its SPEC-DELTA recorded this attestation as anchorless (its anchor was the dropped ICP canister). | BP U-02 |
| L-38 | **U-03 host module areas** (17 areas present in the release tree: agent, board, connections, data_mesh, event_currents, forge, harness, learning, workpool, trading, console, metrics, tracing, readiness, gate_failures, boot_check, soul): functions inventoried from source, or honestly closed per area. | BP U-03 |
| L-39 | **U-04 Jev** (Ultrathink's OpenRouter decision socket): live firing verified or honestly closed. Its key location is unknown to Muse; closure may be "unverifiable from estate records". No credential hunting. | BP U-04 |

**W9 status (Plan Wave 4, 2026-12-30): L-36, L-37, L-38, L-39 all
ABSENT — NOT VERIFIED.** The verification seat (shared with L-21/L-25/
L-26) was stopped by the runtime execution-risk check on its fresh
scratch clone before any unit ran; no per-crate inventory, no Wanda
search, no 17-area count and no Jev records search was completed by
this programme. Duet's dispositions for these units (native crates
partly live/partly caller-less; Wanda not applicable post-D10; the
17-area table; Jev unverifiable) remain Duet's claims, unverified by
this programme, and nothing here re-counts them. Resumption needs the
owner's unblock stamp for
`/data/administrator/scratch/50-upgrades-w4-seatA/Cosmo`. (Plane note:
COSMO-165 (W9) read Done before this wave ran; on this wave's evidence
it does not meet the Done standard and was returned to In Progress by
the coordinator, with this note as the reason.)

**W9 resolution status (Plan Wave 4 Seat A continuation, 2026-12-30, under the owner's stamp of 15:29 AEDT; verified at origin/main `3f49ba15`; Duet's dispositions re-derived from source, not repeated):**
- **L-36 LANDED (verification unit)** — per-crate verdicts from source: **`cosmo_native` verified live** — production `/health` answers `{"native":"loaded","status":"ok"}` (2026-12-30T04:33Z, read firsthand) and the crate is the host's Rustler NIF (`CosmoHost.Native`). **`trading_core` verified from source, honestly bounded** — no Rustler loader and no runtime caller inside the Elixir host (its host presence is the `trading/` schema mirror plus the gate trio's cargo legs); its live invocation is through its own binaries (`paper_session`, `shadow_session`, ingest drivers), exercised end-to-end by the trading programme. **`cosmo_executor` honestly closed as built-not-shown-running** — built by `cosmo_host/deploy/guests/install.sh` and `cosmo_host/deploy/distro/build.sh` (Duet's claim confirmed verbatim from source); no served invocation is evidenced. **`witness_program` honestly closed as callerless** — a standalone crate (`src/lib.rs` only); a repo-wide search finds no caller in host code, scripts or other crates.
- **L-37 SUPERSEDED-CLOSED** — the unit's premise was removed by owner rulings: ICP dropped 2026-12-29 04:00 AEDT ("Forget about that ICP Thing") and Wanda removed from the SI Redeploy plan by D10 (2026-12-29 08:38 AEDT). The SI Redeploy SPEC-DELTA records the attestation as anchorless — its anchor was the dropped canister and the design names no substitute. There is nothing left to verify; closure is on that evidence, in the same shape as L-22/L-23.
- **L-38 LANDED (verification unit)** — all 17 areas present in the tree and inventoried from source. Duet's inventory was reproduced with its own method (unique public function names per module, summed per area; files = area directory + facade): 11 of 17 areas match Duet's counts **exactly** (board 6/49, harness 2/18, workpool 1/10, trading 2/8, console 1/12, metrics 1/4, tracing 1/6, readiness 1/5, gate_failures 1/2, boot_check 1/1, soul 1/2 — files/functions), and every delta traces to a named landing after Duet's `65e07352` checkpoint: agent 73 files / 314 (Duet 71/308; +`agent/tools/bridge.ex`, +`agent/tools/superpose/cycle.ex` — the latter is L-17's own landing), connections 15/76 (count matches; no delta), data_mesh 4/72 (Duet 3/65; +`activation.ex`, PR #429 = L-16), event_currents 4/81 (Duet 3/74; +`activation.ex`, PR #427 = L-15), forge 8/66 (matches), learning 16/155 (matches).
- **L-39 CLOSED — unverifiable from estate records** (the closure this register sanctions for this unit; not a landing and not counted as one). Jev runs on OpenRouter by design; its key location is unknown to Muse (estate checks through 2026-12-28 found it nowhere) and credits have been insufficient since 2026-10-30, so no live firing has ever been evidenced. No credential hunting was done.

## Observed but NOT commissioned (named so they are not lost; not counted)
- **F-12 desk gaps P-1 / P-2** — no allowlisted coding plan; seats
  unregistered. Configuration work the host reports honestly; no
  ruling on record closes either (BP §7 Q8).
- **CE #20 path correction** — `cosmo_host/lib/cosmo_host/agent/superpose.ex`
  does not exist; the live tool is `agent/tools/superpose.ex`. A census
  fact, not an upgrade.
- **LR A5** — the Superpositions two-floor reconciliation is a novel
  reading, not an owner ruling. It is the one Decision this programme
  carries into W4 (below).

## Decisions carried (HITL, for the main seat to surface as single switches)
1. **A5 (at W4)** — one floor or the other as law for Superposition
   collapse: SOUL.md's discipline as written, or the logic programme's
   two-floor reconciliation. The programme does not pick a winner
   silently; W4 builds are specified against SOUL.md meanwhile.

## Count summary
W1: 1 · W2: 2 · W3: 4 · W4: 6 · W5: 4 · W6: 3 · W7: 10 · W8: 5 ·
W9: 4 — **total 39 of the commissioned 50**. The shortfall is the
record's, not a rounding: 11 further upgrades do not exist in the
evidenced sources.

**Classification counts (Plan Wave 3 recomputation, 2026-12-30, from the per-unit markings above):** landed-with-evidence **17** (L-03…L-19) · partial **3** (L-01, L-02, L-21) · superseded **2** (L-22, L-23) · absent **17** — total 39. (Plan Wave 2 recomputation, same day: 11 landed / 3 partial / 2 superseded / 23 absent.) **Discrepancy flagged, not smoothed:** the Plan Wave 1 reconciliation's headline stated 12 landed / 22 absent, but its own §A per-unit table sums to 11 landed / 23 absent; this register carries the per-unit recomputation. The 11-unit shortfall vs the commissioned 50 stands, never padded.

**Classification counts (Plan Wave 4 recomputation, 2026-12-30, from the
per-unit markings above):** landed-with-evidence **23** (L-03…L-19,
L-24, L-27, L-30, L-32, L-33, L-34 — L-32 landed-with-limitation and
L-33 landed on the owning waves' filed evidence, each with a named
clone-side confirmation owed post-unblock) · partial **2** (L-02 —
remainder narrowed by the research verdict; L-21 — verification blocked
on an owner stamp) · superseded **3** (L-01, L-22, L-23) · absent
**11** (L-20 verified-deferred with patch plan; L-25, L-26, L-36…L-39
verification stamp-blocked; L-28, L-29 externally blocked, re-verified;
L-31 residue confirmed, build stamp-blocked; L-35 undiagnosed,
stamp-blocked) — total 39. Shortfall vs 50 = 11, never padded. Two
lanes of this wave are held on owner unblock stamps (named in the
markings); their units' final verdicts land with the continuation's
markings update.

**Classification counts (Plan Wave 4 recomputation, 2026-12-30, from the per-unit markings above — coordinator's wave adjudication plus the Seat A continuation):** landed-with-evidence **27** (L-03…L-19, L-21, L-24, L-26, L-27, L-30, L-32, L-33, L-34, L-36, L-38) · partial **2** (L-02, L-25) · superseded **4** (L-01, L-22, L-23, L-37) · absent **5** (L-20, L-28, L-29, L-31, L-35) · closed-unverifiable **1** (L-39 — the register's sanctioned honest closure for that unit, not a landing) — total 39. (Plan Wave 3 recomputation, same day: 17 landed / 3 partial / 2 superseded / 17 absent. Plan Wave 2 recomputation, same day: 11 landed / 3 partial / 2 superseded / 23 absent.) **Discrepancy flagged, not smoothed:** the Plan Wave 1 reconciliation's headline stated 12 landed / 22 absent, but its own §A per-unit table sums to 11 landed / 23 absent; this register carries the per-unit recomputation. The 11-unit shortfall vs the commissioned 50 stands, never padded.

**Classification counts (final pre-A-series recomputation, 2026-12-31, from the per-unit markings above — after substrate PR #692 merged and deployed):** landed-with-evidence **29** (the Seat A continuation's 27 + L-35 landed-diagnosis + L-31 landed) · partial **2** (L-02, L-25) · superseded **4** (L-01, L-22, L-23, L-37) · absent **3** (L-20, L-28, L-29) · closed-unverifiable **1** (L-39 — the register's sanctioned honest closure for that unit, not a landing) — total 39. The 11-unit shortfall vs the commissioned 50 stands, never padded.

## A-series — agent-level upgrades (adopted 2026-12-31, A-01…A-12)

Appended at the Wave 10 close (2026-12-31, Card 16 continuation). Source: AGENT-LEVEL-CENSUS.md + REGISTER-AMENDMENT-DRAFT.md in the programme folder (~/workspace/programmes/cosmo-50-logic-upgrades-resumption-2026-12-30/). The register becomes **51 units** (39 L + 12 A adopted against the commissioned 50).

| ID | Unit | Disposition |
|---|---|---|
| A-01 | Host session registry + resume-by-ID | **LANDED** — PR #473 merged `2669dacc`; `agent/session_registry.ex`; served tools agent_sessions_list / agent_session_get / agent_session_resume (approval-required); 18/18 tests; review 3/5 recorded as achieved, 23 findings dispositioned |
| A-02 | AgentOS governed scratch reach | **SUPERSEDED** — owner reversal of the AgentOS tool-call routing, 2026-12-31 10:19 AEDT; the execution shape it served was rescinded; no build |
| A-03 | Memory provider interface | **LANDED** — PR #492 merged `70103616` (lane a3, owner stamp 2026-12-31 16:07 AEDT); `agent/memory_provider.ex` behaviour (store/recall/scope contract; facade enforces the built-in refusal before delegating; provider selectable via `:agent_memory_provider`, validated, built-in fallback) with `agent/memory.ex` as first provider (@behaviour + @impl, behaviour unchanged); tools, prompt live read and session freeze recall through the facade; second stub provider in tests proves the seam; review 3/5 recorded as achieved, findings F-1...F-12 fixed or dispositioned on the PR; host CI dialyzer red is the standing main baseline (red on main at the base, zero errors in touched files) |
| A-04 | Delegation auto-resume + dispatch receipts | **LANDED** — PR #470 merged `c71098bd`; `agent/delegation_receipts.ex`; kill-and-continue test green; findings F-1...F-34 dispositioned |
| A-05 | Goal continuation driver | **LANDED** — PR #493 merged `69216c55` (lane a5, owner stamp 2026-12-31 16:09 AEDT); `agent/goal_driver.ex` — goal lifecycle transitions as append-only `goal_phase` journal records folded through the continuum transition table; `land` refuses without evidence; `record/4` refuses gate answers (operator-only); `Goals` drives it from its task supervisor, best-effort; targeted suites 40/40; review 3/5 incumbent / 2/5 driver recorded as achieved, round-1 findings F-1…F-9 fixed (F-1/F-2/F-8/F-9) or dispositioned with evidence on the PR; host CI dialyzer red is the standing main baseline (red on main at the base) |
| A-06 | Compaction supervision + auto-refine gate | **LANDED** — PR #496 merged `219a5077` (2026-12-31): `agent/compaction_supervision.ex`, `agent/refine_gate.ex` (+ planner/ranker/executor) with `test/agent/compaction_supervision_test.exs`; deployed 2027-01-01 in release `219a507796b0` |
| A-07 | Tool-output spill with reference re-injection | **LANDED** — PR #496 merged `219a5077` (2026-12-31): `agent/spill.ex` with `test/agent/spill_test.exs`; deployed 2027-01-01 in release `219a507796b0` |
| A-08 | Agent-session tree / fork navigation | **LANDED** — PR #473 merged `2669dacc`; `agent_session_fork` (approval-required); Continuum.Branches reused, not duplicated |
| A-09 | Session rescue diversion (verify-then-build) | **LANDED** — PR #496 merged `219a5077` (2026-12-31): `agent/session_rescue.ex` with `test/agent/session_rescue_test.exs`; deployed 2027-01-01 in release `219a507796b0` |
| A-10 | Cron missed-run catch-up + incidents (verify-then-build) | **LANDED** — PR #493 merged `69216c55` (lane a5). Verify-then-build verdict: missed-run catch-up **already existed** in `Agent.Scheduler` (interval collapse with missed count; cron `catch_up` :latest default / :skip / :all; durable claim-before-submit) and was NOT rebuilt; the absent piece — per-job incident records — was built as `agent/scheduler/incidents.ex` (missed_catch_up / failure / paused / failed, store-backed, capped at 50 per job, queryable via list/2 + for_session/2), wired at claim_occurrence and record_result, best-effort |
| A-11 | Idle background learning review | **LANDED** — PR #492 merged `70103616` (lane a3, owner stamp 2026-12-31 16:07 AEDT); `agent/idle_review.ex` — idle queue in the between-turns tree (gated by `:agent_idle_review`): watches agent:turns + live-session count, one bounded `SessionReview.review_closed_episodes` pass per idle period run in its own task, outputs in the existing learning store, passes recorded in the scheduler store; 11/11 new tests on two seeds |
| A-12 | Conversation checkpoints with undo | **LANDED** — PR #470 merged `c71098bd`; `agent/checkpoints.ex`; append-only undo |

**Final register count (Wave 10 census, 2026-12-31, verified against origin/main `2669dacc`): 51 units — landed-with-evidence 37 (29 L + A-01, A-03, A-04, A-05, A-08, A-10, A-11, A-12) · partial 2 (L-02, L-25) · superseded 5 (L-01, L-22, L-23, L-37, A-02) · absent 3 (L-20, L-28, L-29 — L-28/L-29 closed as externally blocked) · closed-unverifiable 1 (L-39) · not-built stamp-held 3 (A-06, A-07, A-09).** The programme does not close at this count: the 3 stamp-held items (lane a6) await owner Unblock decisions (A-03/A-11 landed via PR #492 after the 16:07 AEDT lane-a3 stamp; A-05/A-10 landed via PR #493 after the 16:09 AEDT lane-a5 stamp), and production proof of the landed A-items rides the release flip FLIP-PROOF package (the host was down mid-flip throughout the A-series build run; no qua_gates_run pass is claimed). Full census: W10-CENSUS-CLOSE-2026-12-31.md in the programme folder.
