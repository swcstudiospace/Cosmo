# W7 — Rust bulk-up + eternal shell verification — phase record

Programme: cosmo-superlean-deepening (Space task 103) · Wave 7
Executed: 2026-12-31 (AEDT), seat 83254ca3, third in the owner's ruled order
(2026-12-31 13:18 AEDT).

## Scope as commissioned

Thin modules deepened into Rust crates; the Phoenix/Elixir shell stays thin
and is verified end to end. (The W1 design also parked the W3 console
migration design here as tranche T1; dispositioned below under its own
recorded defaults.)

## Finding: the bulk-up already happened — the census premise is seven days stale

The W1 census (2026-12-24) measured Rust at **82 lines, 0.34% of the host
proper**. On current main (census measured on main @ 40613c41) the native
tree carries **41,870 lines of Rust across 12 crates**, every one of them complete for its domain and wired into
the host (NIF modules, port binaries, or the executor protocol):

| Crate | LOC | Carries |
|---|---|---|
| trading_core | 22,775 | Trading domain core (paper-first engine) |
| cosmo_executor | 6,593 | Tree-confined fs/exec/search/jobs executor (port protocol) |
| cosmo_kernel | 5,090 | Turn core, cycle/phase machinery, verify/distro/turn port binaries |
| cosmo_native | 2,562 | NIF surface: turn, phase/cycle steps, edit_check, fs, journal, ast_search/rewrite, anchors, checkpoints, mob_* scans |
| storefront_margin | 1,341 | Storefront margin logic |
| cosmo_redact | 991 | Secret redaction |
| books_compose | 659 | Books composition |
| storefront_compliance | 585 | Storefront compliance |
| storefront_upsell | 510 | Storefront upsell |
| storefront_match | 467 | Storefront matching |
| storefront_tags | 268 | Storefront tagging |
| witness_program | 29 | Solana witness program — **complete by design**: it accepts any instruction, logs the data, stores nothing ("the chain witnesses, it does not hold"). 29 lines is its entire correct scope, not thinness |

The bulk arrived through the domain programmes (Trading, Storefront, Books,
the tool re-port, the distro/executor line) — the same absorption pattern as
W5 and W6. Deepening any of these crates from this wave would be make-work.

The Elixir side totals ~112k LOC, and its largest files are what a shell
should be: session conduction over the Rust turn core (`agent/session.ex`),
dispatch, the tool catalogue, LiveViews and components. No large stranded
compute core was found sitting in Elixir that belongs in Rust.

## Dispositions

- **R-W6-4 closed — `chat/diff.ex` assessed, NOT ported.** 551 lines: an
  LCS-based renderer producing HTML diff tables for the chat surface, with
  its own test suite. The bulk of the module is Phoenix.HTML rendering,
  which belongs in Elixir; the LCS core is bounded (250k-cell cap with a
  delete-all/add-all fallback) and UI-paced, not a compute bottleneck.
  Splitting it across a NIF seam would add fragility, not leanness. It stays
  Elixir, on the record, by judgement — not by omission.
- **Console migration tranches (W3 design): NOT started, per the design's
  own defaults.** DP1's recorded default is "Space stays canonical through
  W7; decide the cutover on T3's parity table" — the host-board cutover (T4)
  is owner-gated on DP1 and T1's import tranche belongs to that programme of
  work, not to this wave. Recorded here so the parking is a disposition,
  not a disappearance; it is carried to the W8 register as R-W7-1 with the
  W3 design record as its home.

## Shell verification performed (scratch clone, current main)

| Check | Result |
|---|---|
| `mix compile --warnings-as-errors --force` | **Exit 0, zero warnings** — the full Elixir/Phoenix shell compiles clean under the strict setting |
| Targeted spec/skills suites (W5) | 25 tests, 0 failures |
| `mix verify.carried` (W5) | 363 skills, 39 tools, 0 failed |
| `mix test test/agent` (W6) | 645 tests, 1 pre-existing failure (R-W6-1, JobsTest NUL-command — agent-harness lane), 2 excluded |

## Remainder (named)

- **FP-W7-1 (FLIP-PROOF, for W8):** live end-to-end shell verification —
  production relaunch, `/health`, `/ready`, and the full served tool roster
  answered by the *running* host — cannot be performed from this wave: the
  production host is down mid-flip under the Continuum Harness flip lane.
  Booting a rival instance from a scratch clone against the production data
  plane is not a verification, it is an incident. The live proof rides the
  flip's landing and is recorded as a W8 close-out row, unclaimed here.
- **R-W7-1:** console migration tranches T1–T9 remain with the W3 design
  record and its DP defaults (above).

## Leverage pass

Attempted through custom.cosmo (`lead_roster_status`, `qua_gates_run`):
"estate SSH transport failed" — host down mid-flip. No connector gate pass
claimed; the local verification table above substitutes, and the records
PR's CI runs the estate's own gates.
