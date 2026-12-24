# Phase 210 — Console migration T1 (board foundation, read-only mirror)

Milestone v23, design: cosmo-superlean-deepening W3 tranche 3, section 3 T1.
No issue tracking, by owner ruling. Stacked on 204 (operator auth).

## Delivered
- `board_*` DDL, `CosmoHost.Board` (strict, idempotent `exportSpaceData`
  import that refuses to empty the mirror), `Board.Logic` status derivation,
  the console's thread hash chain ported, read-only `/console/board[/:id]`,
  `mix board.import`.
- Logic vectors from `logic.test.ts` (F-6, F-7, F-9); the F-110 write
  sanitiser is left to T2 (writes).

## Verified
`mix test` 407 passed, including fixture parity and tamper detection.

## Open (needs DP3 consent)
The live parity run against a Space export and the Texas `/console/board`
capture; confirm `omega_plane` may create tables in `kanbanos_bridge`.
