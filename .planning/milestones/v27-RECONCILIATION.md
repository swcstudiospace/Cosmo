# v27 reconciliation of worktrees, branches and scratch clones (2026-12-30)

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

## Scratch clones under `/data/administrator/scratch` (kept, per the HTIL card default)

| Clone | Verdict |
| --- | --- |
| `storefront-w3/cosmo` | present: its 11 dirty files equal `68476161` (PR #354) |
| `cosmo-lsp-b1/Cosmo` | present; the untracked probe test and `lsp_verify_fixture/` are junk |
| `50-upgrades-w4-seatC/Cosmo` | **missing**: L-02 `total_mass` proof-route research, ported to `.planning/muse-handoff/50-logic-upgrades/w2/l02-research/` (unproven; `BUILD.bazel` renamed `.held`) |
| `continuum-edge-w1..w6`, `books-*`, `50-upgrades-w2/w3/w4`, `cosmo-held-kernel`, others | present, superseded or junk (run logs and proof drivers only) |

Open docs PRs on `main` at the time: #436 and #437 (register markings), #439 (held kernel source).

## Optional hardening noted, not ported

- Real `rust-analyzer` checks for LSP definition, references, hover and symbols results.
- The guest test for a file larger than the workspace limit (in `8f031f7c`).
