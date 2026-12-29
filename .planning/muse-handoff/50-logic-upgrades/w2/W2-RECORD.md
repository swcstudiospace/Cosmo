# W2 Record — Cosmo landing preparation + canonical.rt reconstruction (L-02 Cosmo half, L-03)

Executed 2026-12-29. All work staged programme-side; the Cosmo tree
was never touched (read-only SSH reads only; no clone, no branch).

## L-03 — canonical.rt reconstruction

- Staged: `canonical/kernel/canonical/src/lib.rt` + `BUILD.bazel`
  (layout mirroring the other six modules; crate `cosmo_canonical`).
- Re-derived rule-for-rule from the Elixir twin
  `cosmo_host/lib/cosmo_host/cognitiveos/canonical.ex` (CognitiveOS
  SPEC §8.2 + Spacetime SPEC §4.1/§4.2): canonical JSON (code-point
  key sort, no whitespace, u64 decimal, `null` for absent, escape only
  `"` / `\` / controls < U+0020 as `\u00xx` lowercase) and the §4
  hashes — `cut_hash`, `params_hash`, `assembly_id` are the one
  `hash` decision over three canonical byte strings; `assembly_id`
  additionally excludes `assembly_id` and `status`. SHA-256 itself is
  the evidence crate's, per the staged modules' standing pattern.
- Sweep (`canonical/sweep/`, W4 method — reference produced by the
  actual Elixir twin loaded read-only and run standalone on Texas):
  **36/36 value cases identical**, **4/4 SPEC-published anchors**
  (§4.2 cut_hash/params_hash/assembly_id + CognitiveOS §10 weights
  hash), **2 refusal cases** recorded as named divergence **D-1**
  (twin raises FunctionClauseError on negative/float; Rattle refuses
  by u64 type — same decision, different mechanism, not forced).
  Detail: `canonical/sweep/SWEEP-RESULTS.md`.
- Correspondence cases for the harness generated from the reference:
  `canonical/cases/canonical.jsonl` (38 cases).
- No Rattle compilation/proof ran — staged module, occupied checkout;
  that is the landing step, stated in the module header.

## L-02 (Cosmo half) — landing pack

- `landing-pack/MANIFEST.md`: every staged artefact mapped to its
  Cosmo destination with sha256 — 7 kernel modules (14 files) →
  `kernel/core/<name>/`; correspondence harness + 4 case files →
  `kernel/conformance/` (+ `cases/`); 3 models → `docs/logic/`
  (proposed; `docs/` holds only `verification.md` today); skills
  registry (152 entries) → `cosmo_host/priv/skills/commitments-registry.json`
  (beside the `manifest.json` its own `source` field names).
  All 24 hashes in the manifest were mechanically re-verified against
  the staged bytes after writing (22 table entries + 2 sweep files,
  0 mismatches). Landing steps and the one named landing edit
  (HARNESS.md canonical row) are in the manifest §5/§2.
- Out of pack scope, named in the manifest: the supercompute half of
  L-02 (byte-link generator + registry) lands in the supercompute repo.

## Tree check (final, read-only, 2026-12-29)

**STILL OCCUPIED — landing held.** `git branch --show-current` =
`feat/reported-w2-state-writes` (the re-port programme's Wave 2 lane),
112 dirty entries in `git status --porcelain`, HEAD `7c957a63`
("feat(host): restore Wave 2 state-write tools…"). The pack is
ready-to-land the moment the tree frees; per the brief, the landing
itself is re-seated by the coordinator as its own step — it was not
started here.

## Landing outcome (2026-12-29)

Cosmo PR **#346 MERGED** `bf25ffdd` — genuine 5/5, all-green CI.
5 of 7 kernel modules landed proved + QEMU-tested (states,
skill_identity, canonical, continuums, linkcheck); canonical crate
(A3) landed; harness + cases, models, registry landed. graphs +
measures held as the named remainder (see the manifest addendum for
the deviation list and open-goal catalogue). L-03 landed; L-02 landed
with remainder. Tree clean on main.
