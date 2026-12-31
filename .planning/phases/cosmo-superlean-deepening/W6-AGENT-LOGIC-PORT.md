# W6 — Agent-logic port — phase record (absorption map + programme boundary)

Programme: cosmo-superlean-deepening (Space task 103) · Wave 6
Executed: 2026-12-31 (AEDT), seat 83254ca3, second in the owner's ruled order
(2026-12-31 13:18 AEDT: "W5 first — Quantum Rainforest spec, then the port").

## Scope as commissioned

Omp, Evot, Hermes Agent and Prime-Agent logic rewritten as Rust crates under
`cosmo_host/native/`, NIF-wired into continuums; agent loop redesigned as a
modular continuum. Coordinated with the Cosmo 50 programme's A-series: absorb
what it lands, port only the genuine remainder, record the boundary.

## Finding: the port's substance was absorbed by the intervening programmes

A current-main census (scratch clone at f02176aa → 5746d067) against the W1
design's porting order shows every lean-value item already landed — by the
v23–v27 phase lines (212–224), the tool re-port programme, and the distro line:

| W1 design item (source) | State on current main | Evidence |
|---|---|---|
| Evot tool core — read/write/edit/exec/search/jobs, tree-confined | **Landed in shape** | `native/cosmo_executor` (6,593 LOC: fs.rs, exec.rs, search.rs, jobs.rs; framed protocol, paths cannot leave the tree) + `agent/workspace.ex` read/write/edit tools over it |
| Evot guard modules as gate conditions (doom_loop, budget, guards) | **Landed** | `agent/guards/`: Stall (denies a call that already returned the same result — the doom-loop guard), Budget, PlanMode, PlanOpen, Policy, Verify — all on the `Agent.Hook` behaviour the turn kernel asks |
| Agent loop → modular continuum | **Landed** | Turn core `cosmo_turn_port` (native/cosmo_kernel) with NIF fallback (`agent/core.ex`, `agent/core/nif.ex`, phase 217); continuum kernel + `phase_step`/`cycle_step` NIFs in `native/cosmo_native` |
| Omp hashline edit | **Landed in evolved form** | Hash-anchored edits + shown-lines discipline (phase 217): `workspace.edit/5` takes the content hash and the shown lines; `edit_check` NIF in cosmo_native |
| Omp AST grep/edit | **Landed** | `ast_search` / `ast_rewrite` NIFs (tree-sitter) in `native/cosmo_native`, served via the kept-tools surface |
| Omp diff engine | **Landed in Elixir** | `chat/diff.ex` renders real unified diffs (see R-W6-4 for the Rust-core question) |
| Omp LSP | **Landed (broker reads)** | `lsp_*` broker tool family from the tool re-port (see R-W6-3) |
| Prime-Agent durable sessions / daemon model | **Landed in OTP form** | Journal + session supervision (phases 217/218); durable sessions SI-42; A-01 registry (Cosmo-50, below) |
| Hermes patterns (memory, session recall, skill learning) | **Landed as patterns** | `agent/memory.ex`, `agent/session_search.ex`, host `learning/` + forge machinery; host-feature remainder is A-03/A-11 (Cosmo-50) |
| Verified evidence / tool verification (estate addition) | **Landed** | Phases 220–223: `cosmo_verify_port`, journal evidence, verified host |

Building any of these again would be a divergent duplicate. W6 therefore
builds nothing new; its deliverable is this map, the boundary below, the
verification run, and the named remainders.

## Boundary with the Cosmo 50 programme (explicit; nothing built or counted twice)

Cosmo 50 registry: `cosmo-logic-50-upgrades-2026-12-29`. Its A-series is the
**host agent-layer feature surface** (Elixir modules + served tools). This
programme's W6 is the **crate/engine layer**. The A-series items are Cosmo
50's; this programme builds none of them and counts none of them:

| Item | Owner | State at this record |
|---|---|---|
| A-01 host session registry + resume-by-ID | Cosmo 50 (its W11) | **Landed during this wave** — PR #473 "feat(agent): session registry + fork tree — A-01/A-08" merged 2026-12-31T02:37:47Z (2669dacc). (Their registry node #w11 still read `proposed` when checked — registry lag on their side, noted, not edited by this seat.) |
| A-02 AgentOS scratch reach | Cosmo 50 | **Superseded** by the owner's 2026-12-31 10:19 AgentOS reversal |
| A-03 memory provider interface | Cosmo 50 | In their W11 scope; the Hermes-pattern memory layer already in the host is baseline, not counted by either programme as new |
| A-04 delegation auto-resume + dispatch receipts | Cosmo 50 | Theirs (host layer over the landed journal) |
| A-05 goal continuation driver | Cosmo 50 | Theirs (host `agent/goals.ex` is baseline) |
| A-06 compaction supervision + auto-refine gate | Cosmo 50 | Theirs — this is also where the Prime-Agent `/refine` pattern lives; W6's design step 3 defers to it entirely |
| A-07 tool-output spill + reference re-injection | Cosmo 50 | Theirs (host layer) |
| A-08 agent-session tree/fork navigation | Cosmo 50 | **Landed with A-01** — PR #473 |
| A-09 session rescue diversion | Cosmo 50 | Theirs (verify-then-build) |
| A-10 cron missed-run catch-up + incidents | Cosmo 50 | Theirs (verify-then-build); adjacent to R-W6-1 below, which sits in the same jobs seam — flagged for their coordinator, not fixed here |
| A-11 idle background learning review | Cosmo 50 | Theirs — the Hermes idle-learning pattern's host-feature side |
| A-12 conversation checkpoints with undo | Cosmo 50 | Theirs (host layer over the landed `ckpt_*` NIFs) |

Rule applied: where a W6 design item and an A-item touch the same surface,
the A-item owns the feature and this programme owns nothing there; where the
crate layer already exists (table above), neither programme rebuilds it.

## Verification performed

- `mix test test/agent` in the scratch clone (current main + the CI port
  binaries): **645 tests, 1 failure, 2 excluded**. The suite exercises the
  absorbed surfaces end to end (workspace read/edit/write, guards, core,
  shown-lines, jobs, sessions).
- The one failure is R-W6-1 below — pre-existing on unmodified main code,
  reproduced identically across two runs.

## Remainders (named, with owners)

- **R-W6-1 (baseline defect, agent-harness lane):** `CosmoHost.Agent.JobsTest`
  "a command that cannot be launched leaves nothing behind"
  (test/agent/jobs_test.exs:192) — `Jobs.start` accepts a command containing a
  NUL byte and returns `{:ok, job_id}` where the test expects `{:error, _}`.
  Present on main independent of this programme (no W5/W6 code exists to cause
  it). Not fixed here: the jobs seam is inside the agent-harness phase files
  other lanes are merging today (PRs #480/#482 in flight) and adjacent to
  Cosmo-50's A-10 verification area; a third lane editing it now invites
  collision. Carried to the W8 register.
- **R-W6-2 (deferred by design):** Omp DAP debugger — only `dap_stop` exists
  on the served surface. The W1 design staged DAP behind LSP ("lands what it
  proves and registers the rest"); the full DAP port stays unbuilt, no
  consumer named. Carried to the W8 register.
- **R-W6-3 (sibling territory):** LSP op-parity depth — the broker serves
  reads; full 14-op parity with Omp's LSP client is unverified. Belongs to
  the tool re-port line's records, not rebuilt here.
- **R-W6-4 (carried into W7):** the unified-diff producer is Elixir
  (`chat/diff.ex`). Under the design law (bulk logic in Rust) a Rust diff
  core is a W7 bulk-up candidate, assessed there against its real load.
- **Not ported, on the record:** Omp `predict` and `iso` crates — no named
  consumer in the host; they fail the design's invocation-value test and are
  dispositioned as not-ported rather than left as silent gaps.

## Leverage pass

Attempted through custom.cosmo (`lead_roster_status`, `qua_gates_run`):
"estate SSH transport failed" — the Cosmo host is down mid-flip. No connector
gate pass is claimed. Substituted verification: the test run above in the
scratch clone and the records PR's own CI.
