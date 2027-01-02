# v27 reconciliation of worktrees, branches and scratch clones (2026-12-30; cleanup executed 2027-01-02)

Every unique change outside the project folder, checked against `origin/main` `eef03afc`.
Verdicts: **present** (main has it), **superseded** (main has a better version or the owner
rejected it), **missing** (ported by this milestone), **junk** (probe scripts, logs, build output).

## Worktrees (removed after this check; their branches are kept)

| Worktree | Branch | Verdict |
| --- | --- | --- |
| `~/src/wt-pr319` | `fix/pr319-1` | present (#319); round-2 commit superseded (PR #322 closed by the owner for regressions) |
| `~/src/wt-pr319-fu` | `fix/v24-215-216-review-fixes` | superseded (same patch as closed #322) |
| `~/src/wt-pr320` | `fix/pr320-1` | present (#320); round-2 commit reverted on purpose before merge |
| `~/src/wt-pr321` | `fix/pr321-1` | present (#321); round-2 findings rejected with PR dispositions |

## Branches

| Branch | Verdict |
| --- | --- |
| `fix/revived-session-watch`, `fix/host-test-revived-session-jobs` | superseded (#286, #290) |
| `fix/jobs-demonitor-flush` | present (#290) |
| `origin/feat/reported-w5-stdio-remainder` | superseded (#361, #416) |
| `origin/feat/grokbot-session-provider` | superseded (merged as #438) |

## Scratch clones under `/data/administrator/scratch` (kept 2026-12-30; removed/reconciled 2027-01-02)

| Clone | Verdict |
| --- | --- |
| `storefront-w3/cosmo` | present: its 11 dirty files equal `68476161` (PR #354) |
| `cosmo-lsp-b1/Cosmo` | present; the untracked probe test and `lsp_verify_fixture/` are junk |
| `50-upgrades-w4-seatC/Cosmo` | **missing**: L-02 `total_mass` proof-route research, ported to `.planning/muse-handoff/50-logic-upgrades/w2/l02-research/` (unproven; `BUILD.bazel` renamed `.held`) |
| `continuum-edge-w1..w6`, `books-*`, `50-upgrades-w2/w3/w4`, `cosmo-held-kernel`, others | present, superseded or junk (run logs and proof drivers only) |

Open docs PRs on `main` at the time: #436 and #437 (register markings), #439 (held kernel source).

## Reconcile into the project folder — executed 2027-01-02 (owner instruction)

All 46 Cosmo scratch clones under `/data/administrator/scratch` were re-audited against
`main` `dedc22dc`. 45 were removed; the one active worktree copy
`tool-report-w1p/cosmo` (live processes; its `w1p_absorption_test.exs` was written
2027-01-02) was kept running. Every removed clone was either present/ancestor in main,
superseded, or junk:

- `storefront-w3/cosmo`: 11 dirty files still equal `68476161` (PR #354); main has newer storefront work.
- `console-w3-recon`: sync script is byte-identical to main; branch squash-merged via PR #489.
- `continuum-edge-w5/cosmo`: superseded by `29f66701` (W5, PR #428) and main's newer W3+W5 `docs/continuum.md`.
- `cosmo-docs-reset`: superseded by `d6e37450` (docs reset W5, PR #335).
- `50upgrades-a3/cosmo`: register markings superseded by the later register (40/51 landed).
- `cosmo-s3-grokbot-env`: file removal already present (`08c7f20b`).
- `50-upgrades-w4-seatC/Cosmo`: `kernel/core/graphs` identical to the ported
  `.planning/muse-handoff/50-logic-upgrades/w2/l02-research/graphs/` (`BUILD.bazel.held`);
  `L02-RESEARCH-VERDICT.md` identical to the ported `VERDICT.md`.
- `cosmo-lsp-b1/Cosmo`: untracked probe test and `lsp_verify_fixture/` are junk; its
  unique branch tip was preserved before removal as
  `refs/scratch-reconciled/cosmo-lsp-b1/preserve-lsp-b1-stop-state-2026-12-29` (`0a29fc5e`).
- `cosmo-s3-grokbot-env`: unique tip preserved as
  `refs/scratch-reconciled/cosmo-s3-grokbot-env/chore-s3-remove-grokbot-image-publish-env-record` (`cf3f6a2`).
- `cosmo-b1-forge-intake`: every local branch already exists in the Cosmo repo; untracked `.gsd/`/`.swarm/` are tool state.
- `tool-report-w5/cosmo`: branch `feat/reported-w5-stdio-remainder` already exists in the Cosmo repo.
- `50upgrades-a1/a4/a5/a6/w10`, `50-upgrades-w4-coord/seatA`, `books-*`, `console-baseline/removal`,
  `continuum-edge-w1..w3/w6`, `cosmo-*`, `distro-build`, `fixloop-w4-cosmo`, `gate-base`/`gate-head`,
  `pin-cosmo`, `release-flip-*`, `si-redeploy-w5-build`, `tool-report-w4/w6/w7/w9*`: present or junk
  (logs, proof drivers, test output); empty parent dirs removed.

No Cosmo worktree folders remained (the four in the table above were already removed; `git worktree
list` shows only the main checkout and no worktree marker points at Cosmo).

Workspace pass (same owner instruction, all projects):

- 198 scratch project clones audited: 176 removed (45 Cosmo + 131 other projects), 22 kept
  (2 active, 11 no canonical project/origin, 9 with unique uncommitted work).
- Missing branches/commits from 23 removed clones were fetched into their project repos as
  `refs/scratch-reconciled/<clone>/<branch>` (70 refs across Cosmo 2, agent-substrate 10,
  agent-swarm 3, claude-ultrathink 6, kanbanos 2, supercompute 2, superintelligence 37,
  yakuza 8) before deletion.
- 105 dangling worktree markers audited: 58 clean worktrees removed (tracked state equals a
  branch commit; only cache junk extra), 47 kept (19 with untracked artifacts, 20 unmatched
  branch state, 8 no local base); 5 clean `agent-substrate/.wt-*` clones and empty wt dirs
  removed.
- Disk use dropped from 83% to 75% (about 141G freed).

## Second pass — remaining 22 clones and 47 worktree folders (2027-01-02)

Owner follow-up: reconcile the 22 kept scratch clones and 47 kept worktree folders.

Scratch clones (all 22 now removed):
- Preserved unique work as commits under `refs/scratch-reconciled/` in project repos:
  - Cosmo `tool-report-w1p/w1p-absorption-test` (`104e495c`) — untracked
    `cosmo_host/test/w1p_absorption_test.exs` (sha256 `db7377a6…`).
  - claude-ultrathink `ultrathink-smoothness-w4/review-artifacts` (`604ac98c`) — 10
    PR #740 disposition/evidence files.
  - superintelligence `mission-unpromptable-frontend/apps-frontend` (`66ab3a5e`) — 15
    ReactLynx slice-1 source/config files under `apps/frontend/`.
  - yakuza `yakuza-w10/threshold-unit-11-02` (`f29de433`) — 5 threshold unit files.
  - autonogrammer `ompos-r15/*` — fetched 3 branches (`gsd-r15-validate-phase`,
    `gsd-r15-validate-s2`, `feat-autonogrammer-integration`) + `wt-phase-ignored-work`
    (`35e3f4c4`) preserving `r15-ignored-work.local`.
  - pumpgrok `pumpgrok-wt/*` — 20 refs (103 unique blobs): `sweep-b04-r11` code deltas,
    `phase-13-*` evidence XML/JSON, `phase-18-plan`, workflow/live-mark artifacts,
    `archive` 15 unique files, `readiness-dependency-patch`.
- Safe delete (already in project refs / GitHub remote / generated junk):
  `core40-w6`, `core40-w7`, `anda-db-27d4e16b`, `prfix-forge-bot`,
  `prfix-forge-bot-23`, `prfix-github`, `runners-w5/code-actions`,
  `trex-debug6`, `trex-gate3`, `trex-index-ruling`, `ultrathink-w3/pr633`,
  `ef2-w2/main-41ebb1c1`, `trex-activation/substrate-pilot`,
  `trex-pristine-repro/fix-src`, `trex-run6-substrate`, `w3-checks/workspace`,
  `w3-pin`, `trex-amend2-mergebase/main-wt` (0 unique blobs; Amendment 2 landed in
  claude-ultrathink main as `61efea97`+).
- Total 22 original paths verified absent. 28 new refs under `refs/scratch-reconciled/`
  across Cosmo 1, claude-ultrathink 1, superintelligence 1, yakuza 1, autonogrammer 4,
  pumpgrok 20.

Worktree folders (all 47 kept markers retired; 12 legitimate project submodule markers remain):
- Removed orphaned/marker worktrees: `kanbanos-wt/brand`, `muse-work/.../op139`,
  `muse-work/.../op143` (local ref `dependabot/submodules/redteam-b5cbb46 @ ae0f90bd`
  verified), `wt/gsd-pstack-poteto-readonly` (+ nested submodules; matches
  `feat/duet-poteto-readonly @ b9045c7`), `wt/tool-use` (equals
  `feat/tool-use-enforcement` tree; only generated `events.jsonl`/`.so` extra),
  all 36 `pumpgrok-wt` dirs + `readiness-dependency.patch.txt`.
- Empty parents removed: `wt`, `pumpgrok-wt`, `gsd-pstack/.wt`, `kanbanos-wt`,
  `ultrathink-w3`, `trex-activation`, `mission-unpromptable-frontend`.
- Legitimate submodules kept: `autonogrammer/plugins/agent-realm` (tracked gitlink;
  gitdir metadata missing), `gsd-pstack/{gsd-core,plugins,superpowers}`,
  `kanbanos/connectors/{core,core/gsd-core,core/plugins,cosmo,realm,substrate,swarm,ultrathink}`.
  `kanbanos/connectors/substrate` has pre-existing untracked `driver.py` kept untouched.

Residual not in the 22/47 set, left untouched:
- 3 fresh scratch clones created during this pass and in-flight by other sessions:
  `trex-run7-substrate`, `rattle-w3-closure` (active `gh pr checks` process), `trex-debug7`.
- Legacy untracked `.wt/` snapshot copies inside project repos (`agent-substrate/.wt`,
  `agent-swarm/.wt`, `claude-ultrathink/.wt`, `agent-realm.w2-leftovers-20261223/.wt`,
  ~11.6G) and `agent-realm-wt/_briefs` (1.5M); not `.git`-marker worktrees and not audited
  in this pass — resolved in the third pass below.
- `gsd-pstack` and `claude-ultrathink` pre-existing tracked/untracked working-tree changes
  were not touched.

Verification: all 22 original clone paths `[ -e ]` false; old 55-marker list now shows only
the 12 valid submodule markers and no non-submodule paths; preserved refs resolve and sample
blobs match source sha256 (Cosmo 1 file, claude 10, superintelligence 15, yakuza 5,
autonogrammer 4 refs, pumpgrok 20 refs/103 files); project working trees/indexes unchanged
by this pass.

## Third pass — `.wt` snapshot reconciliation (2027-01-02)

Audited all 48 plain working-tree snapshots (no `.git` inside) across four repos plus loose
files and `agent-realm-wt/_briefs`, using temp-index tree hashing against each project's
reachable refs/history:

- `agent-substrate/.wt` (14 dirs, ~6.9G): all 14 snapshot trees unique vs reachable history;
  preserved all 14 as `refs/wt-reconciled/agent-substrate/<name>` commits on main, force-adding
  `.muse-review-artifacts` shadow artifacts and `fixtures/docs-golden/credentials-redacted.json`
  (the only additions vs audited trees). Loose `f2-edit-config-service.py` and `f2-probe.txt`
  preserved as `refs/wt-reconciled/agent-substrate/loose`. `.wt` removed.
- `claude-ultrathink/.wt` (9 dirs, ~1.7G): all 9 trees unique; preserved all 9 as
  `refs/wt-reconciled/claude-ultrathink/<name>` commits on main, force-adding useful ignored
  planning docs `.planning/{milestones,phases,research}` (15-16 additions each). Unique loose
  `cp02-commit-msg.txt` and `cp02-hook.patch` preserved as
  `refs/wt-reconciled/claude-ultrathink/loose`; other 13 cp02 files already exist in reachable
  history (`6c54493f`, `ebfaf473`). `.wt` removed.
- `agent-swarm/.wt` (21 dirs, ~1.6G): 15 exact tree matches; the other 6 (`p5-e5`, `p5-e11`,
  `p5-e12`, `p5-e15`, `p5-e17`, `pr5`) match existing branches after dropping
  `.mypy_cache/CACHEDIR.TAG` cache junk (`6c2d2aab`, `20d1ec58`, `97a6dbbe`, `0f35885a`,
  `3baee3fe`, `e6a9d4af`); all 21 redundant, no new refs. `.wt` removed.
- `agent-realm.w2-leftovers-20261223/.wt` (4 dirs, ~1.4G): all 4 exact tree matches
  (`feat/bun-bake-in`, `docs/phase-109-bun-bake-in`, `feat/daemon-startup-reconcile`,
  `docs/seed-handover-writeback`). Unique loose `.wt-patch.py`, `.wt-slices.sh`, `typescript`
  preserved as `refs/wt-reconciled/agent-realm/loose`; `agent-realm-wt/_briefs` (283 files,
  864,609 bytes, all unique) preserved as `refs/wt-reconciled/agent-realm/briefs` at
  `_briefs/...`. Both leftover dirs removed.
- Result: 27 refs under `refs/wt-reconciled/` (agent-substrate 15, claude-ultrathink 10,
  agent-realm 2, agent-swarm 0); 158 sha256 content checks, 0 errors; no `.wt`/`*-wt` dirs
  remain in `/home/administrator/src/repos`; base repo working trees/indexes unchanged
  (0 staged; HEADs `207d9c196`, `d92653fb`, `185e5789`, `89f54fd9`); repos-root status
  unchanged (269 lines). `/home/administrator` disk use 1.5T/319G free (83%) → 1.3T/479G
  free (74%).

## Optional hardening noted, not ported

- Real `rust-analyzer` checks for LSP definition, references, hover and symbols results.
- The guest test for a file larger than the workspace limit (in `8f031f7c`).
