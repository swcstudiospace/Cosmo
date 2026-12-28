# v23 milestone audit — Cosmo host (2026-12-24)

Goal: make Cosmo production-grade, with the Quantum Rainforest foundations, a
proved kernel, a native agent engine and continuous improvement.

## Shipped (all on `main`)

| Phase | PR | Commit | Gate |
|---|---|---|---|
| 204 host hardening | #234 | `4eebc9c5` | owner waiver 1 |
| 205 quality gates | #236, #238, close-out | `153d1162`, `ffdf7b44` | owner waiver 1 |
| 206 Quantum Rainforest foundations | #232 | `d8d3bf10` | owner waiver 1 |
| 207 kernel | #233 | `241244a2` | review 5/5 |
| 208 agent engine | #237 | `8baf4023` | owner ruling 2 |
| 209 eternal improvement | #242 | `8127a6b2` | owner ruling 2 |
| 210 data mesh recovery (supersedes #202) | #235 | `742dd115` | owner waiver 1 |
| 210 console T1 | #239 | `12997d14` | owner ruling 2 |
| UTF-8 decoding fix | #240 | `7ab1a08a` | review 5/5 |

Gate records, stated exactly:

- **Waiver 1** (2026-12-24): merge when CI is green and every finding is fixed
  or disproved in a PR reply. It named #232–#236; #238, the second half of
  phase 205, was merged under it too.
- **Ruling 2** (2026-12-24): merge on evidence. The review fix loop repeatedly
  pushed commits that broke builds or behaviour; each was repaired or reverted
  and the findings of independent review agents were fixed.

## Evidence at close

- `mix test` 604 passed (close-out branch); warnings-as-errors, format, Credo
  warnings, Hex audit, Sobelow and Dialyzer exit 0.
- `omp-sandbox` `cargo test` 78 passed; clippy clean.
- Production relaunched per `docs/operations.md`; health and auth smoke checked.

## Open

- After #222 merges: bound the check-then-act window in `dispatch.ex`, replace
  the `kept_tools.ex` stubs (`cargo_unpinned/1` returns `[]`, fixed capacity and
  cron values), and add `cosmo_kernel` to its cargo test and secret scan.
- Board parity: export the board tables with the console's own
  `exportSpaceData` action, then `mix board.import` and
  `cosmo_host/priv/board/parity_check.md`.
- The Muse chat export (`~/muse-chats/`) was never provided, so the build
  prompts in it have not been redone.
- W6 acceptance leg 3: stale CLAIMED dispatches `dsp-6ee51103d0a8` and
  `dsp-360e384f830e` need an owner ruling.
- Dialyzer ignores 11 file/warning pairs present at adoption
  (`cosmo_host/.dialyzer_ignore.exs`); Credo refactoring and readability advice
  is not gated.
- The review pipeline: a provider balance ran out mid-programme, and its fix
  loop pushes without a build check.

## Phase 228 dispositions

| Open entry | Disposition |
|---|---|
| Dispatch window, `kept_tools` stubs, `cosmo_kernel` coverage | Closed: #249 (`2beb9254`, originations run one at a time under a `:global` lock); #252 (`435d97ee`, stubs replaced, all crates covered). |
| Board parity | Open, owner-gated (DP3 consent). Default: board-core tables only. Phase 228.3. |
| Muse chat export | Owner ruling pending. Default: drop it; the prompts it was to redo have since been built. |
| Stale dispatches `dsp-6ee51103d0a8`, `dsp-360e384f830e` | Owner ruling pending. Default: cancel both through the bridge with the operator token. See `phases/228-audit-open-items/228-01-PLAN.md`. |
| Dialyzer ignores; Credo advice not gated | On `main` one of the 11 pairs is left: `event_currents/checkpoint.ex` `:pattern_match` line 1. Kept: a compiler-generated boolean branch reported without a source line; anything new fails CI. Not re-run in phase 228. A `desk_core.ex` entry on the PR #332 branch belongs to that PR. Credo refactoring and readability advice stays advisory (default ruling; CI gates warnings). |
| Review pipeline: provider balance, fix loop without a build check | Outside this repo. Default ruling: closed here; CI on the PR is the build check and merge needs it green (v24 override rule). |
