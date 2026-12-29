# Cosmo SOTA Cleanup — programme record

Programme `cosmo-sota-cleanup`, repo `swcstudiospace/Cosmo`. Commissioned
2026-12-24. Goal: census the post-rename repo, bring every living language
surface to SOTA conformance, remove only re-proven dead files, apply the
safe Cosmo rename classes, verify the Bazel bootstrap, and land the open
PR train — without touching history (`.planning/`, `.receipts/`,
CHANGELOG, ADRs, migrations) and without renaming load-bearing
identifiers on a cleanup wave.

Programme record on the Muse side:
`~/workspace/programmes/cosmo-sota-cleanup/` (census, wave receipts,
merge-train scope/prep/fixes/results, close-out).

## Per-wave record

## W1 — Census & audit: COMPLETE

Read-only census from the Texas checkout (1,742 tracked files). Every
top-level and second-level area classified KEEP / REMOVE-CANDIDATE /
RENAME-CANDIDATE; rename census R1–R16 with risk classes; language
inventory (Elixir/Phoenix the production language; zero first-party
`.erl`; Rust = host NIF crate + omp-sandbox; Rattle = spike only, no
codebase; TS = three disjoint surfaces; living Python = session-provider
only). Bazel found to exist only as open PR #177 — nothing on main.
Record: `census.md`.

### The owner's two sightings, answered

- **TypeScript Eventstream — PARTIALLY-LIVE.** `packages/eventstream-ts/`
  is a CI-gated library (the `eventstream-ts` job in `ci.yml` runs its
  typecheck/tests) with **zero in-repo importers and no running process**.
  The host's live flow is NATS JetStream; the similarly named
  `omega-eventstream-leaf.service` was the shelved Python CLI, retired
  2026-12-23 (disabled/inactive). Its generated schema file's generator
  was shelved with the Python build. Keep-vs-remove is an owner switch
  (S2 in the remainders register).
- **The Console folder — LIVE, and not the host's console.** Top-level
  `console/` is the TypeScript/Bun **source of record for the Agent
  Tasks Space app** (slug `agent-tasks`), with its own path-filtered CI
  and a documented deploy route. The console the production Phoenix host
  serves is LiveView code inside `omega_host/` at `/console*`. The
  folder is kept; only its cosmetic naming was swept in W4.

## W2 — Language conformance: COMPLETE — PR #212, merged `dd75d0e9`

- Elixir/Phoenix FIXED: `mix format --check-formatted` fail (67 files) →
  exit 0; `mix compile --warnings-as-errors` 9 first-party warnings →
  exit 0; `mix test` 249 passed before and after.
- Erlang/OTP CONFORMING, no changes (no first-party `.erl`; supervision
  tree textbook).
- Rust `omega_native` NIF CONFORMING, zero defects (fmt/clippy/test green).
- Rust omp-sandbox FIXED: fmt applied to 7 crate sources, 1 clippy
  warning fixed; clippy/fmt/test green (8 passed).
- Rattle: spike verified (corpus test 6 passed); no codebase exists to
  conform.
- Leverage receipts: `qua_gates_run` ok (mix_test 0, cargo_test 0),
  `qua_secret_scan` ok, findings [].
  Record: `receipts/w2/w2-report.md`.

## W3 — Cleanup: PR #213 HELD (see remainders S6)

41 files changed, 6,986 deletions, each candidate re-proven dead at
deletion time: `deploy/pulsar/`, `.github/workflows/omega-ci-smoke.yml`,
`deploy/ci-runner-controller/` + `deploy/ci-runner-desktop/`,
`omp-sandbox/scratch/host-stage.ts`, 8 wave proof scripts,
`.muse-review-artifacts/shadow-1.json` (untracked),
`session-provider/tests/*-REPORT.json` (removed + gitignored),
`docs/ci-runners*.md`. Kept on probe: the grokbot environment record
(live GitHub environment exists — owner switch S3) and the two non-wave
proof scripts. Texas hygiene: untracked `erl_crash.dump` deleted on disk.
All code CI green on every head. The review leg served failure verdicts
whose 7 findings were each verified false against the tree (they cite
`omega_prime/tests/ci_runners/*` files that do not exist on main —
`git ls-tree -r origin/main | grep -c '^omega_prime/'` = 0). A served
failure is never overridden under the merge law; the PR is held for an
owner ruling or a reviewer-side correction. Record:
`receipts/w3/w3-report.md`, merge-train results part 2.

## W4 — Rename consistency: COMPLETE — PR #214, merged `445649ae` at genuine 5/5

Safe classes only (census R14 + the safe half of R10): 17 files, 28
string replacements — living docs, repo-facing text, `console/space.json`
`name` → "Cosmo" (slug `agent-tasks` unchanged), console UI strings,
asset label, two doc comments. No identifier renamed (`:omega_host`,
`OmegaHost`, crate `omega_native` untouched). Post-rebase head
`926af33a`: all 7 checks PASS; verdict comment "Muse Code Review:
5/5 · Driver score 5/5 · 0 outstanding findings" — the train's one
genuine 5/5. Stopped items (social-card pair, `docs/omp-*`) and all
owner-gated classes R1–R16 are in the remainders register.
Record: `receipts/w4/w4-report.md`.

Supporting fix — PR #215, merged `c896dc26`: restored two imports in
`console/server/src/actions.ts` dropped by bad merge resolutions,
curing the pre-existing console typecheck baseline failure (64 error
lines on unmodified main → typecheck exit 0, 27 tests pass) that had
been blocking #214's gate. Record: `receipts/w4/console-typecheck-fix.md`.

## W5 — Bazel: VERIFIED — PR #177 HELD (see remainders S5)

Independent verification on Texas of PR #177's current head `d39b3845`
(detached worktree, production tree untouched): `bazel build //...`
exit 0; `bazel test //...` exit 0 (2/2 smoke targets), reproduced warm,
under `--config=ci`, and cold from an empty repository cache over live
Bazel Central Registry network (~30 s); `--lockfile_mode=error` held
(lockfile unmodified); hermetic Python 3.13.18 resolved and exercised.
Scope stated plainly: a verified Bazel 9 bootstrap with two smoke
targets — the host (Mix/Cargo), the Rust crates, the TypeScript
surfaces and `session-provider/` are **not** Bazel-driven.
Record: `receipts/w5/w5-bazel-verification.md`.

## W6 — Merge train: LANDED with held remainders

Merge law throughout: merge only on all-green CI for the current head;
5/5 claimed only where genuinely served for that head; otherwise
score-skip with no 5/5 claimed. Nothing weakened.

| PR | Outcome | Merge sha | Basis |
|---|---|---|---|
| #215 console typecheck baseline | MERGED | `c896dc26` | all-green CI |
| #214 W4 rename | MERGED | `445649ae` | **genuine 5/5** on merged head |
| #199 reviewer pin `c197f778` | MERGED | `9403c1cf` | score-skip, no 5/5 claimed |
| #204 capability pack (4 SKILL.json) | MERGED | `9a5ca13e` | score-skip, no 5/5 claimed |
| #203 Event Currents Continuum | MERGED | `99a7fb61` | score-skip, no 5/5 claimed |
| #213 W3 cleanup | HELD | head `a4fe9b64` | served review failure, findings verified false — S6 |
| #177 Bazel bootstrap | HELD | head `d39b3845` | substantive CI green incl. Bazel; review driver 0/5 after 3 fix rounds — S5 |
| #201 Ultrathink key off argv | HELD | head `9df741e5` | substantive CI green; review driver 3/5, findings ledger frozen on superseded code — S5 |
| #202 Data Mesh Continuum | HELD | head `9f431fe4` at train close | review fix-loop bot not converging, suite red on its heads — S7 |
| #190 self-hosted runners | HELD | — | largely obsolete vs current main — S1 |
| #193 artifact retention (stacked on #190) | HELD | — | only its `ci.yml` retention port is portable — S1 |

Fix-lane evidence: `merge-train-fixes-177-201.md` (3 rounds each on
#177/#201; #177's remaining findings are impossible/false on the final
head except the genuine minor F-13, `.bazelignore` missing Cargo
`target/`/`build/`; #201's ledger never re-evaluated findings against
new heads) and `merge-train-fixes-202-203.md` (structural compile
repairs: #202 `certifier.ex` missing `end` + `config_env()` misuse —
local suite 325/325 on the `f058543b` lineage; #203 `checkpoint.ex`
spurious `end` — local suite 315 passed on the merged lineage).

**Final main: `99a7fb6118e766f758ea136328fcf0127ca4e691`.** Production
was relaunched after each host-code merge (fast-forward, beam restart
via `mix phx.server` under the estate toolchain, `/health` HTTP 200,
connector roster + `skill_read` verified). Final production state
verified on `99a7fb61`.

## WZ — Close-out: COMPLETE (this PR)

Close-out document, this `.planning` record, final-state verification,
and the Plane tracking leg (below). This PR is docs-only; merging it
needs **no production relaunch**.

## PR / merge ledger (programme PRs)

- #212 W2 conformance — merged `dd75d0e9`.
- #213 W3 cleanup — OPEN, held (S6).
- #214 W4 rename — merged `445649ae`, genuine 5/5.
- #215 console typecheck baseline — merged `c896dc26`.
- Train merges from the pre-existing open set: #199 `9403c1cf`,
  #204 `9a5ca13e`, #203 `99a7fb61` (all score-skip, no 5/5 claimed).
- Held at close: #177, #190, #193, #201, #202, #213.
- This close-out PR — see the close-out document for its number and
  merge sha (recorded there after merge).

## Gate receipts (references)

- W2: `qua_gates_run` ok, `qua_secret_scan` ok / findings [] —
  `receipts/w2/`.
- W4: local gates on the changed tree (mix test 249 passed, cargo test
  1 passed, console SDK verify + 27 tests pass) + connector leverage
  receipts — `receipts/w4/`.
- W5: Bazel build/test exit codes, warm + CI-config + cold —
  `receipts/w5/w5-bazel-verification.md`.
- W6: per-PR check run ids and review verdicts —
  `merge-train-prep.md`, `merge-train-fixes-177-201.md`,
  `merge-train-fixes-202-203.md`, `merge-train-results.md` (parts 1–2).
  All under `~/workspace/programmes/cosmo-sota-cleanup/` on the Muse VM.

## Tracking leg — Plane (Linear/Notion retired by owner ruling 2026-12-24)

Materialised under the plane-tracking-system programme's conventions in
Plane workspace `swcstudiospace`, project **COSMO**
(`6c09dc45-e03b-4a27-9eef-e7304295d137`): one Task
**COSMO-1** `f2623980-6ca9-41bc-b8e4-1d0105fd9c71`
("cosmo-sota-cleanup — Cosmo SOTA cleanup, rename consistency & merge
train") with Waves as Sub-Issues: W1 `5f22f784-3bd4-42b8-b5ed-c2da1e4fc808`,
W2 `b8e5d265-b096-4e98-a3bc-a2d40a36aeef`,
W3 `27ea2b46-d0a8-4509-b79c-6b9553f24af3`,
W4 `26dbb6ee-9273-4fc3-80b1-d9ef39a45958`,
W5 `a47b8b29-10d6-49a0-a661-144a1998fd8d`,
W6 `675d20a5-9738-42f4-b97a-e6e266bec533`,
WZ `dd91c746-096e-4ef3-b287-4e7e3efb40db`. Verified live at close-out.

## Remainders register

### Owner switches (one decision each)

- **S1 — #190 / #193.** #190 (self-hosted runner switch): rebuild
  against current main, or close. Five of its eleven target workflows
  were deleted on main; the estate CI flip to GitHub-hosted runners is
  landed. #193: only its `ci.yml` retention-days port is portable to
  current main; the rest targets deleted files.
- **S2 — Eventstream TS package.** `packages/eventstream-ts` is
  runtime-dead but CI-live (census §2.1). Remove the package + its
  `ci.yml` job + README/CONTRIBUTING mentions, or keep it (and rename
  `@omega-prime/eventstream` → Cosmo scope, census R8).
- **S3 — grokbot image publish.** A live GitHub environment named
  `grokbot-image-publish` exists and `.github/grokbot-image-publish-environment.json`
  is its config record. Delete both, or keep both.
- **S4 — Org-level ci-pool runners.** Repo-level runners: 0, and no
  workflow targets them; org-level registrations (ci-pool-1..9 et al.)
  remain. Deregister at org level, or leave registered.
- **S5 — #177 + #201 review override.** Both are substantively green
  (incl. the Bazel job on #177) with served review failures the fix
  lanes could not clear in 3 rounds: on #177 the ai-security stage
  generates a fresh bypass hypothesis per round (impossible/false on
  the final head; genuine minor F-13 `.bazelignore` excepted); on #201
  the findings ledger stayed frozen on superseded code (0 addressed
  across 3 rounds). Owner: override on green CI (score-skip), or hold.
  Optionally land #177's F-13 first.
- **S6 — #213 review override or reviewer-side correction.** All 7
  findings on the final head verified false against the tree (they cite
  shelved-Python test files absent from main). Owner: override, or
  direct a reviewer-side correction.
- **S7 — #202.** The review fix-loop bot is not converging on this
  branch (32 bot commits; suite red on its recent heads). Owner:
  freeze `muse-code-review[bot]` on the branch, or reset the branch
  to the last-green `f058543b` lineage (local suite 325/325) and re-run.

### Owner-gated rename remainders (census §3 — none touched by this programme)

R1 Texas checkout dir; R2 OTP app `:omega_host`; R3 `OmegaHost*`
modules; R4 host directory/file names; R5 `omega_native` crate; R6
credential file paths (names only — dual-read migration as its own
programme, never a cleanup wave); R7 provisioned Databend/NATS/systemd
identities; R8 npm package name (rides on S2); R9 `priv/skills`
manifest incl. `omega-*` command files; R10 gated half — console
registries folder + registry schema/pin strings; R11 `console/` folder
rename; R12 retired-service file names (removal class, see W3); R13
`OMEGA_*` env vars; R14 remainder — social-card pair (SVG↔PNG
regeneration decision) and `docs/omp-*` actor naming; R15
`session-provider/contracts/assembled-logic/OMEGA_PRIME.xml`
living-vs-historical call; R16 stale local VM clone.

### Continuation — owned by sibling programme `cosmo-superlean-deepening`

- #204's four new SKILL.json files are in the tree but **not registered
  in `omega_host/priv/skills/manifest.json`** (count 111, pre-#204
  carry), so `skill_read` does not serve them yet.
- Skills depth; TypeScript/Python residue beyond this census; the
  Quantum Rainforest spec; Bazel deepening beyond the bootstrap (host,
  Rust and TS builds are not Bazel-driven).

### Standing fragilities

- **Production host has no systemd supervision** — it runs as a manual
  `mix phx.server`; a future unit should pin the `/data/dev` OTP 29
  toolchain.
- **P-1 / P-2** (capacity allowlist / seat registry) remain
  prepared-not-performed from the Cosmo Tool Manipulation programme.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-09 S1: #190 / #193 held: **fixed** — both merged: b52dadfe (#190), 4fd7e876 (#193).
- CQ227-10 S2: `packages/eventstream-ts` keep or remove: **fixed** — retired in f7d40451 (#219).
- CQ227-11 S3: `grokbot-image-publish` environment and config record: **open** — GitHub environment and `.github/grokbot-image-publish-environment.json` both still exist, no workflow reads them. Owner ruling; recommended default: delete both.
- CQ227-12 S4: org-level ci-pool runners: **fixed** — the org runner list has no ci-pool-* registration (only mac-mini-1, vps-1); repository runners: 0. Changed outside the repo.
- CQ227-13 S5: #177 + #201 held on review; #177 F-13 `.bazelignore`: **fixed** — merged 2ff7d7ca (#177), 0f0ac74b (#201); `.bazelignore` lists `**/target`.
- CQ227-14 S6: #213 held on review: **fixed** — merged 5bd64f67 (#213).
- CQ227-15 S7: #202 not converging: **fixed** — #202 closed; rebuilt and merged as 742dd115 (#235).
- CQ227-16 R1-R5, R15: checkout dir, OTP app, modules, directories, NIF crate, assembled-logic XML: **fixed** — #221 8310f074, #223 4290d5bf, #224 98200e2c, #225 64b9ee28; checkout is `repos/Cosmo`.
- CQ227-17 R6, R7, R13: `~/.omega-host` paths, `omega_plane` identities, `OMEGA_*` env names: **open** — still on main. Owner-gated rename; recommended default: keep (external contracts; a rename needs a dual-read migration programme).
- CQ227-18 R8, R10, R11: npm package name, console registries, `console/` folder: **refused** — moot: the package (#219) and `console/` (33d8ebcb) no longer exist.
- CQ227-19 R9, and #204's four skills unregistered in the manifest: **fixed** — 1e8f4b3f (#216) converted and de-prefixed the carry; `mix skills.build` registers every SKILL.json (115 at W2, 140+ since #232).
- CQ227-20 R12, R14: retired-service files, social card, docs/omp-*: **fixed** — no omega service file on main; social card rebranded in efdaddd8 (#331); docs/omp-* removed by #329.
- CQ227-21 R16: stale local VM clone: **refused** — outside this repository.
- CQ227-22 Continuation: TypeScript/Python residue: **refused** — what is left is deliberate: the Python session-provider and the one Node shim for TypeScript-only agentOS libraries (`omp-sandbox/package.json`).
- CQ227-23 Continuation: host, Rust and TS builds not Bazel-driven: **refused** — not a code-quality defect and no requirement asks for it; Mix and Cargo gates cover the builds.
- CQ227-24 P-1 / P-2: capacity allowlist and seat registry prepared, not performed: **open** — operator acts, not code. Holder: owner; recommended default: register in 230.
