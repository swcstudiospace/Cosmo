# v26 Open remainders — requirements

Planned, not yet built. Finishes what is left of superlean deepening (COSMO-9: W5, W6, W7, WZ), SI Waves W4 (COSMO-30), the v23/v24 audit open items and the trading paper run.

## Guards

- Never touch trading code; phase 229 records owner-gated items only.
- Preserve Continuum invariants, CognitiveOS exact arithmetic and generated Quantum Rainforest skills.
- Gates are never weakened.

## Phases

| Phase | Tracker | Scope |
| --- | --- | --- |
| 224 | COSMO-14 | Quantum Rainforest full spec (superlean W5) |
| 225 | COSMO-15 | Agent-logic port (superlean W6) |
| 226 | COSMO-16 | Rust bulk-up (superlean W7) |
| 227 | COSMO-30 | SI Waves W4 code-quality phases |
| 228 | new issue | v23/v24 audit open items |
| 229 | new issue | Trading hardening record and paper run (owner-gated) |
| 230 | COSMO-17 | Close-out (superlean WZ) |

## Requirements

| ID | Phase | Requirement |
| --- | --- | --- |
| QRS-01 | 224 | Every normative CognitiveOS clause is present in carried JSON/XML-tagged skill data, served sha256-verified by skill_read. |
| QRS-02 | 224 | Each clause maps to an implementing function and a test, with exact arithmetic preserved. |
| ALP-01 | 225 | A porting inventory in the repo gives each source behaviour one disposition with evidence. |
| ALP-02 | 225 | Open behaviours are Rust crates reached through NIFs or ports; the agent loop stays a continuum with no host loop. |
| ALP-03 | 225 | No code is copied from a source without a licence. |
| BULK-01 | 226 | A census names which modules move to Rust and why; each move keeps behaviour. |
| BULK-02 | 226 | Console tranches T2 (full Board.Logic, write API, one-way mirror) and T3 (LiveView reader parity) meet the acceptance tests of W3-CONSOLE-MIGRATION-DESIGN.md §3. |
| BULK-03 | 226 | A release of main is verified end to end. |
| CQ-01 | 227 | Each recorded open finding or unrun verification is dispositioned against current main with evidence. |
| CQ-02 | 227 | Fixes ship only as directed PRs with green gates; SOTA Hardening is not touched. |
| AUD-01 | 228 | The live host has a model bridge on 127.0.0.1:18743. |
| AUD-02 | 228 | The two flaky tests are deterministic without weakening them. |
| AUD-03 | 228 | The board parity check runs on a real export. |
| AUD-04 | 228 | Owner-only items have a recorded ruling; closed items are recorded in the audits. |
| TRD-01 | 229 | paper_only binds: no real funds, live trading or wallet keys. |
| TRD-02 | 229 | P3 starts only after the owner's run-start ruling (CHARTER §7.1). |
| TRD-03 | 229 | No trading code changes are planned by this phase. |
| CLO-01 | 230 | Every v26 issue has a state backed by evidence. |
| CLO-02 | 230 | Production runs the closing main commit and is verified. |
| CLO-03 | 230 | A remainders register names each holder and next step. |

## Phase 224: Quantum Rainforest full spec (superlean W5)

Already landed: Phase 206 (#232) landed the generated `quantum-rainforest` skill pack (mix qr.bundle) and docs/quantum-rainforest.md. CosmoHost.Cognitiveos cites CognitiveOS SPEC 1.0.0 sections, but no such spec file is in the repo, and Cognitiveos.Runtime is off by default and not wired into the supervised host.

Goal: The complete Quantum Rainforest / CognitiveOS spec is served to the SI as JSON/XML-tagged data and the Elixir implementation meets it.

Steps:

- [ ] 224.1 Clause-by-clause gap map of pack and Elixir (accept: a table lists every SPEC section cited by the code and by the pack with present, missing or diverging; the source of the missing normative text is named)
- [ ] 224.2 Normative spec as carried data (accept: every gap-map clause is readable with skill_read; the pack is regenerated, never hand-edited; mix skills.build output is deterministic)
- [ ] 224.3 Elixir brought to the spec (accept: every gap-map row has a passing test; no diverging row remains)
- [ ] 224.4 Owner decision on wiring Cognitiveos.Runtime (accept: the decision (wire it or keep it off by default) is recorded and docs/continuum-map.md matches)

Out of scope: Hand-editing generated skills; Enabling the runtime without the owner decision.

## Phase 225: Agent-logic port (superlean W6)

Already landed: v23 207-209 landed the proved turn kernel with a Rust twin, the agent engine (ideas from oh-my-pi, prime-agent, hermes-agent, MIT) and the eternal-improvement loop on continuums; v24 212-218 added approvals, durable journal, recovery, edit safety, compaction and history search. Nothing was copied from Evot (no licence). The W1 19-row porting table is not in the repo.

Goal: Every row of the agent-logic porting table is landed, ported as a Rust crate wired by NIF into continuums, or refused with a reason.

Steps:

- [ ] 225.1 Porting inventory (accept: each row of the W1 table (obtained from the programme record, or rebuilt from the source census) is marked landed (with PR), open or refused)
- [ ] 225.2 Port the open rows (accept: each open row has a Rust implementation with tests, wired into the host; cargo test, clippy and mix test pass)
- [ ] 225.3 Modular-continuum check of the agent loop (accept: a record maps each turn stage and the learning, improvement, tooling and suggestion logic to its continuum, with no unrecorded transition)

Out of scope: Copying Evot code; Re-porting behaviour v23 and v24 already landed.

## Phase 226: Rust bulk-up (superlean W7)

Already landed: Rust crates cosmo_native, cosmo_kernel and cosmo_executor (and trading_core) exist; console tranche T1 (read-only board mirror) landed as phase 210 (#239). The W3 design assigns T2 and T3 to W7; the live parity run is still open (228).

Goal: Thin modules are deepened into Rust crates, the board core reaches T3, and the Phoenix/Elixir/OTP shell is verified end to end.

Steps:

- [ ] 226.1 Thin-module census and Rust moves (accept: each listed module is moved with its tests passing unchanged, or kept with a reason)
- [ ] 226.2 Console T2 (accept: full logic suite and write round-trip pass; live mirror parity reports zero mismatches; Databend write latency is recorded)
- [ ] 226.3 Console T3 (accept: recorded side-by-side table agrees; LiveView tests pass; a mirrored write appears without reload; auth follows DP2)
- [ ] 226.4 End-to-end verification of the eternal shell (accept: release.sh builds and restarts main; health, auth and one agent turn pass on the host)

Out of scope: T4 write cutover and later tranches (owner decisions DP1, DP4, DP5); Trading crates; Changes under console/.

## Phase 227: SI Waves W4 code-quality phases

Already landed: SI Waves W1-W3 (worktree census, consolidation, prevention) are completed on the board; v23 205 landed zero-warning and security gates. The record defines W4 by its title and by COSMO-31: SOTA Hardening stays with Ove's lane and W4 acts only on directed PRs.

Goal: Every open code-quality finding of the Cosmo milestones has a disposition against current code.

Steps:

- [ ] 227.1 Census of open findings and verifications (accept: a list cites each source record and its current-code status)
- [ ] 227.2 Disposition each item (accept: each item is fixed already (commit), still open (owner of the fix) or refused (reason), written back to its record)
- [ ] 227.3 Directed fix PRs (accept: each PR the owner directs merges with green CI)

Out of scope: SOTA Hardening (owner lane); Undirected refactors; Trading code.

## Phase 228: v23/v24 audit open items

Already landed: Already closed in code: the dispatch check-then-act window (originations serialised with a global lock), the kept_tools stubs and twin-crate coverage (#252), and all but one Dialyzer ignore. release.sh now restores `current` when a restart fails.

Goal: Every Open entry of the v23 and v24 audits is done, ruled on, or recorded as closed.

Steps:

- [ ] 228.1 Model bridge on the live host (accept: the bridge service is installed and serving; a live agent turn gets a provider reply instead of ending provider_failed)
- [ ] 228.2 Flaky tests (accept: the causes of `output_past_its_limit_is_dropped_and_said_so` and `a job killed right after it starts never stays running` are fixed and both pass repeated runs under load)
- [ ] 228.3 Board parity run (needs DP3 export consent) (accept: parity_check.md run on a real export with zero mismatches or each one named; /console/board captured)
- [ ] 228.4 Owner rulings and inputs (accept: rulings recorded for stale dispatches dsp-6ee51103d0a8 and dsp-360e384f830e; the Muse chat export is provided or dropped by the owner)
- [ ] 228.5 Audit write-back (accept: each Open bullet carries a disposition with PR or ruling; the remaining Dialyzer ignore is removed or justified)

Out of scope: The accepted ledger-rollback limit; Changing the provider, its address or retry window; Trading code.

## Phase 229: Trading hardening record and paper run (owner-gated)

Already landed: Trading W0-W6 landed and the registered W7 hardening findings merged (#275, #276, #277, #280). Paper-run P1 and P2 landed (#326). P3 is GATE-HELD on the owner's run-start ruling; P4 is queued behind it. The repo holds no W7 evaluation report and no P2-RECEIPT.md, though the paper-run plan cites the latter.

Goal: The owner-gated trading items are recorded, and the bounded paper run and its evaluation happen only on the owner's ruling.

Steps:

- [ ] 229.1 Complete the repo records (accept: the P2 receipt exists or its absence is stated; the W7 evaluation report is linked from the programme record or registered as missing)
- [ ] 229.2 P3 bounded live paper run (owner-gated) (accept: the owner's ruling is recorded before the run; session reports and witness root are recorded)
- [ ] 229.3 P4 evaluation and lessons close-out (accept: the run is judged against the charter's pass bar and the result recorded)
- [ ] 229.4 Register remaining owner acts (accept: W6-R1 (public-testnet settlement and AltDA) and the real LessonKeyring key are recorded with their owner)

Out of scope: Live trading, real funds, wallet keys, token or public mainnet; Code changes in trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.

## Phase 230: Close-out (superlean WZ)

Already landed: COSMO-9 waves W1-W4 are completed on the board.

Goal: Plane matches the repo, .planning is complete, production is verified and the remainders are registered.

Steps:

- [ ] 230.1 Plane and .planning reconciliation (accept: each issue state matches a PR, record or ruling)
- [ ] 230.2 Production verification (accept: the released commit is recorded with health and auth checks)
- [ ] 230.3 Remainders register (accept: every unfinished or owner-gated item has holder and next step)

Out of scope: New implementation work.

## Waves

```mermaid
graph LR
  A224[224 QR spec] --> C230[230 close-out]
  A225[225 agent logic] --> B226[226 Rust bulk-up]
  A228[228 audit items] --> B226
  B226 --> C230
  A227[227 code quality] --> C230
  A229[229 paper run] --> C230
```
