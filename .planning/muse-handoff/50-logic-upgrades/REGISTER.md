# The Upgrade Register — Cosmo 50 logic upgrades (W1, 2026-12-29)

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

### W9 — Unverified resolutions
| ID | Unit | Source |
|---|---|---|
| L-36 | **U-01 native crates** (`cosmo_native`, `cosmo_executor`, `trading_core`, `witness_program`): per-crate function and live invocation verified from source, or honestly closed. | BP U-01 |
| L-37 | **U-02 Wanda attestation canister**: verified or honestly closed. Note: SI Redeploy D10 removed Wanda from the plan, and its SPEC-DELTA recorded this attestation as anchorless (its anchor was the dropped ICP canister). | BP U-02 |
| L-38 | **U-03 host module areas** (17 areas present in the release tree: agent, board, connections, data_mesh, event_currents, forge, harness, learning, workpool, trading, console, metrics, tracing, readiness, gate_failures, boot_check, soul): functions inventoried from source, or honestly closed per area. | BP U-03 |
| L-39 | **U-04 Jev** (Ultrathink's OpenRouter decision socket): live firing verified or honestly closed. Its key location is unknown to Muse; closure may be "unverifiable from estate records". No credential hunting. | BP U-04 |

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
