# Phase 226: Rust bulk-up (superlean W7) — context

## Specification

`.planning/phases/cosmo-superlean-deepening/W3-CONSOLE-MIGRATION-DESIGN.md` §3 (T2, T3) is the specification for the console work. Requirements: BULK-01..03 in `.planning/milestones/v26-REQUIREMENTS.md`. Discuss is skipped (v26 config); no worktrees.

## Goal

Thin modules are deepened into Rust crates or kept with a reason, the host board core reaches console tranche T3, and the Phoenix/Elixir/OTP shell is verified end to end.

## Depends on

225 and 228 (ROADMAP wave B). 226.4 needs 228.1 (model bridge) for the agent turn.

## Current state (read from the repo)

- Console T1 is phase 210: `cosmo_host/lib/cosmo_host/board.ex`, `board/{ledger,logic}.ex`, `lib/cosmo_host_web/live/board_live.ex`, `lib/mix/tasks/board.import.ex`, `priv/board/`. The design's `omega_host/` paths are `cosmo_host/` now.
- `console/` was removed by PR #327 (commit 33d8ebcb). Read the source of truth from history: `git show 33d8ebcb^:console/server/src/logic.ts` (also `logic.test.ts`, `actions.ts`, `schema.ts`, `console/client/src/App.tsx`). The deployed Space is outside the repo.
- `/console/*` already sits behind `CosmoHostWeb.Plugs.OperatorAuth` (browser mode), so DP2 needs no new plug. `Phoenix.PubSub` (`CosmoHost.PubSub`) is running.
- Rust crates outside trading: `cosmo_native` (NIF), `cosmo_kernel`, `cosmo_executor`, about 6,800 lines. The W1 census figure of 82 lines is obsolete.

## Plans and order

| Plan | Steps | Order |
| --- | --- | --- |
| 226-01 | 226.1 census | any time, independent |
| 226-02 | 226.2 Console T2 | contracts, then 4 units in parallel |
| 226-03 | 226.3 Console T3 | after 226-02 |
| 226-04 | 226.4 pre-release verification | after 01–03 |

## Design rulings made by this plan

- **One canonical side.** The design has the host taking writes (T2) while the mirror import deletes every row absent from the Space export. Both at once would lose host writes and collide ids. So `config :cosmo_host, CosmoHost.Board, canonical: :space | :host`, default `:space`: in `:space` the mirror import works and every host write answers 409; in `:host` writes work and import is refused. Write round trips are proved in tests with `:host`. Production stays `:space` until DP1.
- **Owner replies need the operator token.** A reply carries owner authority, so it is served under the operator pipeline, not the connector token.
- **Connector grants.** The connector token reads by default. Board mirror and board writes each need an operator opt-in (`board_mirror`, `board_write` in `COSMO_CONNECTOR_ALLOW`).
- **Stale exports are refused,** and an unfinished import stays visibly marked, so the mirror degrades to stale, not wrong.
- **`queryEntries` is not ported in T3** (built on F3/T5 analytics; see 226-03, O9).
- **Close-out.** BULK-02 and BULK-03 stay open on fixtures alone; their live checks are owner-gated.
- **Mirror transport.** The in-repo half of the one-way mirror is an authenticated import endpoint; the Muse-side sync hook that calls it is outside this repo.
- **No Ecto, no new dependency** (DP6). `lib/cosmo_host/native.ex` is not edited (open PR #334).

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills. Gates are never weakened.
- Do not edit: lib/cosmo_host/{desk_core,kept_tools,native}.ex, lib/cosmo_host/agent/frame.ex, test/{bounded_surface,desk_core,kept_tools,structured_output}_test.exs, docs/ files of PR #334, README.md, .gitignore, .bazelrc.
- Nothing under `console/` is recreated.
