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

## Optional hardening noted, not ported

- Real `rust-analyzer` checks for LSP definition, references, hover and symbols results.
- The guest test for a file larger than the workspace limit (in `8f031f7c`).
