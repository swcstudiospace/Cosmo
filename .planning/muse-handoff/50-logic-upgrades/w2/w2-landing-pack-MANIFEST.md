# Landing pack — Cosmo logic upgrades, Cosmo half (L-02 Cosmo half + L-03)

Assembled 2026-12-29 (Cosmo 50 Logic Upgrades W2). **Ready to land;
not landed.** The canonical checkout
(`/home/administrator/src/repos/Cosmo` on Texas) was occupied by
another lane at assembly time — see the tree check in the W2 record.
When it frees, the landing is: one branch, copy each file below to its
destination, run the landing steps, PR under the programme's merge
rule. Every staged file below was verified present at assembly time;
sha256 is of the staged bytes.

Staged roots:
- `P1` = `~/workspace/programmes/cosmo-logic-upgrade-2026-12-29/` (prior programme)
- `P2` = `~/workspace/programmes/cosmo-logic-50-upgrades-2026-12-29/` (this programme)

Destinations are repo-relative to the Cosmo repo root.

## 1. Kernel modules → `kernel/core/<name>/`

Repo evidence: `kernel/core/` holds one crate per directory
(`phase`, `cycle`, `edit`, …), each `src/lib.rt` + `BUILD.bazel` in
exactly this shape; none of the seven names below exists there yet
(verified read-only at assembly time).

| Staged file | sha256 | Destination |
|---|---|---|
| `P1/w4/kernel/measures/src/lib.rt` | `7eb4bfe7246961e069d524f53daa266c85d76548ed851038b31ce96c4977a41e` | `kernel/core/measures/src/lib.rt` |
| `P1/w4/kernel/measures/BUILD.bazel` | `2e35795692170a0cd0508ce45c3d6db7dc7e8de0fc24f238f2fbb53e272d59b7` | `kernel/core/measures/BUILD.bazel` |
| `P1/w4/kernel/states/src/lib.rt` | `dd275d264adfbe227e82104eddd5f024119a003ccfb16d62ee20eb3a540b6b6b` | `kernel/core/states/src/lib.rt` |
| `P1/w4/kernel/states/BUILD.bazel` | `f095b8dae0188f6ef5929d28eba08c9abf0bf7693e94856c6d460113d88b687f` | `kernel/core/states/BUILD.bazel` |
| `P1/w4/kernel/continuums/src/lib.rt` | `68b5ceaa749dd67fbdbe79f07ec78cdfc82c7054e8f14df8866a344fd232d703` | `kernel/core/continuums/src/lib.rt` |
| `P1/w4/kernel/continuums/BUILD.bazel` | `b152fff4eb2872130e635872b6521626fde225ca470cf15664a01ee541da27a9` | `kernel/core/continuums/BUILD.bazel` |
| `P1/w5/kernel/graphs/src/lib.rt` | `e389cb1c3cc9e058b448cb7752ed49d9c36ac9abb1964d4d13031602c07fa373` | `kernel/core/graphs/src/lib.rt` |
| `P1/w5/kernel/graphs/BUILD.bazel` | `a3b37f3240c297806c681a4efb59dae7e28eb827b16f845c89532d7357fb9162` | `kernel/core/graphs/BUILD.bazel` |
| `P1/w5/kernel/skill_identity/src/lib.rt` | `0a73f26b8196d60003692e965df17c414d379e35e4a0b94795ba62f158d635ff` | `kernel/core/skill_identity/src/lib.rt` |
| `P1/w5/kernel/skill_identity/BUILD.bazel` | `321905b529e3dcd4fb0f6bfb39eb361f9ea41d4d2e80a30c1a63c4d5237d21c6` | `kernel/core/skill_identity/BUILD.bazel` |
| `P1/w5/kernel/linkcheck/src/lib.rt` | `a2e7dc9c32df0786e74ca544ffbf970973f9aa850198f8d0724bdc3ab291f369` | `kernel/core/linkcheck/src/lib.rt` |
| `P1/w5/kernel/linkcheck/BUILD.bazel` | `d80b9b44c83e204e0d80c03ba3615a08c8baac3b1b7453096f66578e3c7f85ee` | `kernel/core/linkcheck/BUILD.bazel` |
| `P2/w2/canonical/kernel/canonical/src/lib.rt` | `2d072502a44e1075f906e38060bd1be89c7e6f4b7de059640687191627957f94` | `kernel/core/canonical/src/lib.rt` |
| `P2/w2/canonical/kernel/canonical/BUILD.bazel` | `a065d87382fe9bf549bfadf3e223579593ff6f5f36a59c62bb9303294b372e4f` | `kernel/core/canonical/BUILD.bazel` |

## 2. Correspondence harness → `kernel/conformance/`

Residence per the harness's own statement (HARNESS.md, "CI residence"):
on landing it runs as the crates' `rattle_test` targets plus "a
conformance replay step alongside the existing
`kernel/conformance/run.exs` invocations, replaying `cases/*.jsonl`".
The repo's `kernel/conformance/` (verified read-only) holds
`run.exs` + flat `*.jsonl` files; the cases therefore land in a
`cases/` subdirectory there, named by the harness's own path wording,
and HARNESS.md lands beside `run.exs`.

| Staged file | sha256 | Destination |
|---|---|---|
| `P1/w4/correspondence/HARNESS.md` | `eb8a2ce9d43dda4aed91438f9f5303d22d6db6d75e701d95e4d86b21dc76de06` | `kernel/conformance/HARNESS.md` |
| `P1/w4/correspondence/cases/measures.jsonl` | `a2c3aaf0fbead95d770d8b4cee0fd725c4eb191a53354fafd59c6071758fb680` | `kernel/conformance/cases/measures.jsonl` |
| `P1/w4/correspondence/cases/states.jsonl` | `caa65397a88797f6756beea14d5137b5b21983b06252aeab8c678f54277dd29e` | `kernel/conformance/cases/states.jsonl` |
| `P1/w4/correspondence/cases/continuums.jsonl` | `5421cb1326dd3a886336f21684b2b677fa6153da9f8d6fa3c0afd8c9a1a5e4a1` | `kernel/conformance/cases/continuums.jsonl` |
| `P2/w2/canonical/cases/canonical.jsonl` (new in W2, 38 cases in harness format, generated from the sweep's reference — never hand-typed) | `65414267cad051baad50ad7867c9a7aadbab824bfd38b7cf3931232b06be0d2b` | `kernel/conformance/cases/canonical.jsonl` |

**Landing edit (named, not done here):** add the `canonical` row to
the landed HARNESS.md pairs table — kernel module `canonical`,
counterpart `CosmoHost.Cognitiveos.Canonical` (Elixir, inert),
standing **SWEPT** (36/36 value cases + D-1 refusal divergence;
sweep record in `P2/w2/canonical/sweep/SWEEP-RESULTS.md`).

## 3. Models → `docs/logic/`

Repo evidence: `docs/` exists and holds a single reference document
(`docs/verification.md`); there is no logic-reference directory yet.
`docs/logic/` is proposed as the models' home — they are repo logic
reference, cited by the kernel modules' headers, and belong beside
`verification.md` rather than under `cosmo_host/priv/spec/` (which
holds the normative SPECs the models derive from, a different class).

| Staged file | sha256 | Destination |
|---|---|---|
| `P1/w2/STATES-MODEL.md` | `a5528f291fccfc9b11bfb703e86f3eba2a824b8a7d9efb8248ac07d539b6ec1e` | `docs/logic/STATES-MODEL.md` |
| `P1/w3/GRAPHS-AND-SUPERPOSITIONS-MODELS.md` | `f51025ba64e52e8ebad0965e232f50bac1b1f361b75c9f0f51408e79819b3eeb` | `docs/logic/GRAPHS-AND-SUPERPOSITIONS-MODELS.md` |
| `P1/w3/PHASES-AND-CONTINUUMS-MODELS.md` | `d28feccc8be0df4e45e81eed4b64da06cd17897c38d8a799a951753e20b681b5` | `docs/logic/PHASES-AND-CONTINUUMS-MODELS.md` |

## 4. Skills registry → `cosmo_host/priv/skills/commitments-registry.json`

Justification: the registry's own `source` field names
`cosmo_host/priv/skills/manifest.json` — the host's skill manifest
lives in `cosmo_host/priv/skills/`, and the registry is the commitment
table *over that manifest* (152 entries, 152/152 resolve, per the W6
record). It lands beside the manifest it commits to, under a name that
cannot be confused with the manifest itself. The `skill_identity`
kernel module (§1) is the decision rule this file is consumed under.

| Staged file | sha256 | Destination |
|---|---|---|
| `P1/w6/skills-registry.json` | `5eafea473017cff81bd1b2ed736ec990171a3a4961231a64edc7d54ce5f76002` (staged; **superseded at landing** — see the landing-status addendum: the landed file was regenerated over current main's manifest, sha256 `a9b47db3960ffcd9fc427b76874f4bb2c67868dc330187da1fabedf87e21fe60`) | `cosmo_host/priv/skills/commitments-registry.json` |

## 5. Landing steps (executed by the landing seat, not here)

1. Branch from `main` in the project folder (no worktree).
2. Copy §§1–4 to their destinations; apply the §2 HARNESS.md edit.
3. Rattle proof runs for all seven crates under the standing scope
   (panic-freedom, termination, written ensures) — including the
   `measures` proof, which discharges BP U-05 (register L-02).
4. Conformance replay alongside `kernel/conformance/run.exs` for
   `cases/*.jsonl`; re-run both sweeps (measures 43/43, canonical
   36/36 + D-1) against the Elixir counterparts.
5. `qua_gates_run` via the Cosmo connector; PR; merge under the
   programme's merge rule (all-green CI; a red leg blocks).

## Out of this pack's scope (named, not silently dropped)

- The supercompute half of L-02 (byte-link generator + 55-entry
  registry, `P1/w5/bytelink/`) lands in the **supercompute** repo —
  a separate PR in a separate tree, not this pack.
- The canonical sweep harness itself (`P2/w2/canonical/sweep/`,
  sha256: sweep `b92e89088176c212842538fb55c2433c15d5fff4aa00e4b52bd167eb22298289`,
  reference `0b208d7e95886b6e52bad2d68879cba248fa4721b398e1ea93f0b51c32aea56d`)
  stays programme-side evidence, like W4's `w4/sweep/`; its cases land
  via §2's `canonical.jsonl`.

## Landing status (updated 2026-12-29 by the landing seat)

- **Supercompute half of L-02 — LANDED: PR
  [swcstudiospace/supercompute#52](https://github.com/swcstudiospace/supercompute/pull/52)
  MERGED 2026-12-28T23:37:28Z, merge commit
  `dff8c051dc538991d4d22c833531485a4cf1ff36`** (branch
  `feat/logic-bytelink-registry`): review continuum ran 2 rounds;
  final score recorded as achieved on the PR — incumbent 5/5,
  driver 5/5, 0 outstanding findings; the remaining red CI family
  dispositioned as repo baseline with evidence on the PR. Detail: the staged generator +
  registry were verified byte-identical to commit `e8bbed4`
  (sha256 85aaaeb2… / 7599ba5b…), then review round-1 fix-ups
  `635c539` + `531e2b4` landed from the originating lane. Review
  finding **F-1** (minor, security: v1 Merkle fold forgeable — no
  domain separation, no path binding) was **fixed** in `d60b24b`:
  tree leaves and nodes are now sha256 over differently tagged,
  path-bound preimages; registry regenerated at version 2, entries
  byte-identical, **new Merkle root
  `e6439b5e43085dadf78cbfd0f0bf5d5039e3495ed2225d67b3a9deb89006ded9`**,
  independently re-folded from the published rule strings; the
  original forgery was reproduced against the v1 root and closes at
  0 of 55 paths under v2. The fold SHAPE is unchanged, so §1's
  linkcheck module stands; its staged header now cites the v2 root
  as a supersession note (hence its updated sha256 in §1 — header
  comment only, no code change). The staged P1 bytelink copies stay
  as the prior programme's historical record; the branch is the
  artefact of record.
- **Cosmo half — landed 2026-12-29** on branch
  `feat/logic-programme-landing` from main `4b1fe7ac` (after #337
  merged and the re-port lane yielded the tree on the owner's
  directive). All §§1–4 files verified in-tree against this
  manifest's sha256 table (HARNESS.md differs only by the §2 named
  landing edit). Three deviations from the pack as assembled, each
  evidenced in the landing PR:
  1. **The 147→152 skills-manifest change was NOT landed.** The
     uncommitted working-tree manifest (preserved byte-identical at
     Texas `/data/administrator/scratch/manifest-152-preserved.json`,
     sha256 12913ae4…) was a stale regeneration: current main
     already carries its own 152-entry manifest (166b0440…) whose
     entries match the actual SKILL.json blobs on main, while the
     preserved copy — and with it the staged registry — is stale on
     21 entries (post-#331 naming-sweep bytes). A first landing
     commit incorporating it (`b01df036`, based on stale local main)
     was dropped before any push.
  2. **The commitments registry (§4) was regenerated at landing**
     over current main's manifest, by the registry's own
     construction. Acid test: the construction reproduces the staged
     registry exactly (root `f1729785…51d8e`, entries identical)
     from the preserved manifest. Regenerated: 152 entries, all
     resolve against origin/main blobs, new root
     `23601539042166664c17c3658ba01547c66a87c87c610af1f57bd8c0b974f666`,
     landed file sha256 `a9b47db3…e60`. The staged file above stays
     as the prior programme's record.
  3. **Tree-yield preservation:** 23 files belonging to other lanes
     (cognitiveos lane's in-flight sources/tests, the spec
     SKILL.json/SPEC originals, phase-224 planning files) were
     preserved byte-identical at Texas
     `/data/administrator/scratch/landing-preserve/` (hash record
     `SHA256.json` there) to clear the switch to main, then restored
     byte-identical; no lane content was overwritten or committed
     by this landing.
  PR number recorded here when the landing PR opens.

## Landing-status addendum — W2 landing executed (2026-12-29)

- **Realm PASS**: provision verdict PROVEN; receipt
  `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-29-provision.json`.
- **Copy step**: 22/23 files byte-identical to this manifest; HARNESS.md
  differs by exactly the named §2 edit. 0 unexplained mismatches.
- **PR**: swcstudiospace/Cosmo **#346**, merged 2026-12-29T03:14:35Z,
  merge commit `bf25ffdd4517a1220d4bb5a0dbacea2ffb5fd756`; review
  **5/5 genuine** (1 round, 0 findings); CI all green.
- **Deviations 4–8 (this landing, all named in PR #346)**: (4) missing
  `src/tests.rt` authored for the 5 landed crates from case evidence;
  (5) `proofs/Lib.antt` boilerplate added + canonical
  `proofs/Invariants.antt` (escaped_len loop-i invariant); (6) staged
  ensures respelled per the checker's contract language; (7) all
  `while` loops converted to `for`, documented preconditions encoded
  as `requires` (hex_digit, escaped_len), index-loop restructures
  (confluent, key_precedes, escaped_len) and div/mod + counter-derived
  forms (level_len, depth, u64_digits) — semantics-preserving,
  case-test-verified; (8) **graphs + measures held back** (files
  remain in this pack): total_mass and the measures weight functions
  need a per-element bound — `EachItem` is checker-generated and not
  nameable in source contracts (verified in the Rattle library and
  compiler sources) — and measures' ln_two pin ensures needs an ln
  result-bound chain the series invariant cannot carry. Open goals:
  graphs total_mass overflow_add-total; measures fx_mul
  overflow_mul/div, ln_from_z series-loop goals, ln_two
  returns-clause-pin, plus the neff_micro/h_micro weight-bound chain.
- **Test evidence**: Texas (no AVX2) via kernel/toolchain/test.sh's
  QEMU path — states 3/3, skill_identity 1/1, canonical 7/7,
  continuums 2/2, linkcheck 3/3. Direct `bazel test` on this host
  runs the harnesses natively and every test "panics" (SIGILL) —
  verdicts are only valid through the QEMU wrapper.
- **Leverage pass**: qua_secret_scan ok (0 findings),
  qua_supply_chain_check ok, qua_gates_run ok:false on pre-existing
  production-checkout legs only (cargo_test_executor 3 failures,
  mix_test timeout — the estate condition recorded in BW2; the
  landing's own legs are the bazel/QEMU results above).
