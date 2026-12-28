# Phase 224.1 — CognitiveOS SPEC 1.0.0 gap map

Source of the normative text: see 224-CONTEXT.md "Specification". Built by reading the SPEC against `cosmo_host/lib/cosmo_host/cognitiveos*` and the `quantum-rainforest` pack. Static reading only; no test was run.

**Pack column.** Before 224.2 the pack held no SPEC 1.0.0 clause. Each section is now readable in the named skill, so the pack is present for every row. `qr-cognitiveos` is a different artefact (CONTEXT D-03).

- C1 = `quantum-rainforest/qr-spec-cognitiveos-1` (§1–4), C2 = `-2` (§5–9), C3 = `-3` (§10–15)
- Test files are under `cosmo_host/test/cognitiveos/`. `det` = c1_c2_determinism, `emg` = c3_c5_emergence, `c467` = c4_c6_c7, `c8910` = c8_c9_c10, `rt` = runtime_integration, `tbl` = store_tables, `vec` = test_vector. `gs` = spec_gaps_store_test.exs, `gr` = spec_gaps_runtime_test.exs (both new, 224-02).

## CognitiveOS SPEC

| Row | Clause | Elixir | Status | Test (existing or to add) | Gap |
| --- | --- | --- | --- | --- | --- |
| G01 | §1 no new state or event; peer layer | `Cognitiveos`, `Runtime.transition/4` | present | rt full lifecycle | |
| G02 | §2 KernelState: candidate drawn from the five states | `Store.open_superposition/7` | present | gs | |
| G03 | §2 Weight, Factor, EvidenceItem, Branch, Superposition shapes | `Store` | present | det C2, tbl row builders | |
| G04 | §2.1 EmergenceRecord, deterministic emergence_id | `Store.emergence_id/3`, `emerge` | present | vec §10.6 | |
| G05 | §2.2 derived status and precedence | `Store.status/2` | present | emg I8, c467 C7 | |
| G06 | §2.3 citation, write order, nullable in CognitiveOS-only host | `Runtime`, `Cognitiveos.persist/3` | present | emg C5, tbl emergence row | |
| G43 | §2.3 rule 2: in a both-layers host a refused Spacetime collapse writes no emergence | `Runtime.emerge_and_reply` | present | gr | |
| G07 | §3.1 fixed-point SCALE, no float | `Kernel` | present | vec | |
| G08 | §3.2 normalisation, no branch loss, provenance total, deterministic ids, order | `Kernel.normalise/1`, `Store` | present | det C2, det weight 0 | |
| G09 | §4.1 multiplicative rule, largest remainder | `Kernel.apply_batch/2` | present | vec §10.3–10.4, det C1 | |
| G10 | §4.2 open: 2–9 branches, seed ≥ 1, distinct, one open per node | `Store.open_superposition/7` | present | det refusals; gs for count 1 and 10 | |
| G11 | §4.3 trigger table | `Runtime.transition/4`, `attach` | present | rt | |
| G12 | §4.3, §5.3(b) pending **coupling-propagated** evidence is accrued or explicitly deferred; all other recorded evidence must be accrued | `Runtime` | present | gr | see recorded readings |
| G13 | §4.4 coupling: availability changes nothing; propagation returns an item; factor supplied | `Store.propagate_coupling_evidence/6` | present | c467 C6 | |
| G14 | §2 Factor bounds on a propagated item | same | present | gs | |
| G15 | §5.1 emergence only at GATE/LAND; receipt + row | `Store.emerge`, `Cognitiveos.persist/3` | present | emg C3 | |
| G16 | §5.1 receipt detail cites the row id | `Store.emerge` | present | gs | |
| G17 | §5.2 gate emergence: argmax or designated, candidate `gated`, question verbatim | `Store.emerge_at_gate/7` | present | emg C3, vec §10.6 | |
| G18 | §5.2 designation and its reason recorded | `Store.emerge` | present | gs | |
| G19 | §5.3 LAND: candidate `landed`, evidence ref form, current and settled | `Store.emerge_at_land/7`, `Runtime.land_precheck` | present | emg C5, rt stale | |
| G20 | §5.3 order of operations; kernel refusal writes nothing | `Runtime.transition/4` | present | rt | |
| G21 | §5.4 generation +1, same branches, exact restore | `Store.resuperpose/5` | present | c467 C7, rt REPROPOSE, gr | see recorded readings |
| G22 | §5.4 post-snapshot recorded evidence applied at REPROPOSE | `Runtime.resuperpose_and_reply` | present | gr | |
| G23 | §5.4 snapshot 0 is stamped with the REPROPOSE cut | `Store.resuperpose/5` | present | gs | |
| G24 | §5.4 `restored` trace entry per branch | `Store.resuperpose/5` | present | gs | |
| G25 | §5.5 non-emerged branches kept with dispositions | `Store.emerge` | present | c467 C4 | |
| G26 | §6.1 C, H_micro, Neff_micro, pinned `ln` | `Kernel` | present | vec §10.5, c8910 C8 | |
| G27 | §6.2 bands, sustainment, omega rule, derived only | `Kernel.level_readout/2` | present | c8910 C9, vec §10.7 | |
| G28 | §6.2 / §13 Dispute 3: a readout cites its constants | `Runtime.readout/2` | present | gr | |
| G29 | §7 adds vs never touches | all | present | tbl additive, rt flag | |
| G30 | §8.1 four insert-only tables, no column beyond those named (I9) | `Tables` | present | gs | |
| G31 | §8.1 / I11 emergence rows never duplicated | `Tables.insert_emergence/1` | present | gs | |
| G32 | §8.2 canonical serialisation and hashes | `Canonical` | present | vec, tbl | |
| G33 | §8.3 no flow subject | `Tables` | present | tbl | |
| G34 | §9 Open, Accrue, Propagate, EmergeAtGate, ReSuperpose signatures and refusals | `Store` | present | det, emg, c467 | |
| G35 | §9 EmergeAtLand refusal `superposition_not_recorded` | `Store.emerge_at_land/7` | present | gs | |
| G36 | §9 `CoherenceReport(sup_id, snapshot_seq)`, `LevelReadout(sup_id)` | `Store` | present | gs | |
| G37 | §10 test vector | all | present | vec | |
| G38 | §11 I1–I8, I10, I12 | as G07–G27 | present | det, emg, c467, c8910 | I9 and I11: G30, G31 |
| G39 | §12 C1–C10 | tests | present | det, emg, c467, c8910 | |
| G40 | §13 labelling; no consciousness field, no Omega claim | all | present | — (statement about absent fields; guarded by G30) | constants: G28 |
| G41 | §14 semver; storage additive only | `Tables` | present | tbl | |
| G42 | §15 baseline vs new | informative | present | — | |

## Spacetime SPEC clauses adopted by CognitiveOS

| Row | Clause | Elixir | Status | Test |
| --- | --- | --- | --- | --- |
| S01 | §2 shared types (`Cut`, `Hash`, `ProvenanceRef`) | `Store`, `Canonical` | present | vec §10.1 |
| S02 | §4.1 canonical form | `Canonical.encode/1` | present | vec, tbl |
| S03 | §7.1 coupling relation | host-supplied `:coupled_sources` fact (§9 record view) | present | c467 C6 |
| S04 | §3, §8 field current/settled | host-supplied `:settled`; vacuous without a Spacetime field (§5.3(b)) | present | emg C5 |
| S05 | All other Spacetime clauses (field assembly, collapse, S-series) | none | carried only; not CognitiveOS clauses | — |

## Recorded readings and deviations

- **G12 (deviation).** §4.3 says a deferral is recorded "in a snapshot note". Snapshot rows have no note column (§8.1, I9), so a report row of kind `deferred_evidence` holds it. `storage.sql` lists `report_kind` as `coherence | level`, and §8.1 calls reports an optional cache; in live mode a failed insert therefore leaves the item pending.
- **G21 (reading).** §5.4 says the restored weights are those of the "most recent snapshot — if the prior generation was gate-emerged, the weights at that emergence". After GATE_APPROVE plus further accrual the two differ. The code and the Rattle twin restore the latest snapshot; that reading is kept and tested (224.3.10).

## Cites in code checked

Every `§` cited in `lib/cosmo_host/cognitiveos*` maps to a row above: §1, §2.x, §3.x, §4.1–4.5, §5.x, §6.x, §8.x, §9, §10.x, §14. "§4.5 one writer per node" and "§6 order" in `Runtime` are Continuum Kernel SPEC cites, not CognitiveOS clauses.

## Totals

Diverging: none. Missing: none. Pack: every section present (C1–C3).
