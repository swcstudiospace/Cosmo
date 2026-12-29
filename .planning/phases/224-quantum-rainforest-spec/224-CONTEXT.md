# Phase 224: Quantum Rainforest full spec — context

Milestone v26 Open remainders (superlean W5). Requirements QRS-01, QRS-02: `.planning/milestones/v26-REQUIREMENTS.md`. Discuss skipped, no worktrees.

## Specification (the source of the missing normative text)

The CognitiveOS SPEC 1.0.0 is not in this repo, but it exists on this host. It was written by the owner's own programme (`cognitiveos-superposition-continuum`, wave 3).

| Document | Path | Bytes | sha256 |
| --- | --- | --- | --- |
| CognitiveOS Kernel SPEC 1.0.0 | `~/src/repos/muse-work/programmes/cognitiveos-superposition-continuum/kernel/SPEC.md` | 78025 | `ad11f4ddbaef03f0b9e52b65d53232400ba815f7499bdb3d715e5e3dbd0c1946` |
| Spacetime Kernel SPEC 1.0.0 (adopted by CognitiveOS §2, §4.4, §5.3(b), §8.2) | `~/src/repos/muse-work/programmes/spacetime-continuum-kernel/kernel/SPEC.md` | 47326 | `1b9b0a84583e5539a9d5235eba60e0df881fb50869cadd05205cdcf84be52f85` |

Byte-identical copies: `~/src/cognitiveos-build/{cognitiveos,spacetime}-kernel/SPEC.md`. The Rattle twin beside the CognitiveOS SPEC (`kernel/src/*.rt`, `storage.sql`) is the reference where Elixir byte output must agree (§12 C1, C8).

## Goal

The complete CognitiveOS spec is served by `skill_read` as XML-tagged JSON data, and the Elixir twin meets every clause.

## Decisions

- D-01 Vendor both SPEC files verbatim to `cosmo_host/priv/spec/{cognitiveos,spacetime}/SPEC.md`. `mix qr.bundle` generates the spec skills from them; generated files are never hand-edited.
- D-02 Spacetime SPEC is carried whole, because CognitiveOS adopts parts of it by reference. No Spacetime layer is built: the host is a CognitiveOS-only host (§1, §2.3 rule 3).
- D-03 The existing `qr-cognitiveos` skill describes a different artefact (supercompute `CLAUDE.md` v5.0 five-level model). It is generated from supercompute and stays unchanged. The new skills are named `qr-spec-*`.
- D-04 (224.4) `CosmoHost.Cognitiveos.Runtime` stays off by default and unwired. This is an owner decision; recorded here as the default, nothing is enabled.
- D-05 `docs/continuum-map.md`, named by the 224.4 accept line, was removed by the docs reset (#329) and is not recreated. The decision is recorded in this file and in the Runtime moduledoc (which already says default off). PR #334 owns `docs/continuum.md`; do not edit it here.

## Depends on

Nothing.

## Files

See 224-01-PLAN.md (carry) and 224-02-PLAN.md (Elixir). Gap map: 224-GAP-MAP.md.

## Guards

- Never touch trading code.
- Preserve Continuum invariants and CognitiveOS exact arithmetic (no float in weights or measures). `Driver` and `Machine` are not changed.
- Generated Quantum Rainforest skills are regenerated, never hand-edited.
- Do not edit the files owned by PR #332 or PR #334.

## Owner-gated

| Item | Recommended default |
| --- | --- |
| Wire `Cognitiveos.Runtime` into the supervised host (224.4) | Keep off |
| Vendoring the two SPEC files into the repo (no licence file beside them; owner-authored) | Vendor |
| Amend the 224.4 accept line that names the deleted `docs/continuum-map.md` | Accept the record in this phase dir |
