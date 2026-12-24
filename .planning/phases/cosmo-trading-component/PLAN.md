# Cosmo Trading Component — Phase Plan

**Programme:** Cosmo Trading Component
**Status:** W0 + W1 + W2 landed; W3 built on its branch, awaiting gate (2026-12-25)
**Spec:** `COSMO-TRADING-COMPONENT-BUILD-PLAN.md` (programme build plan, 2026-12-24) — §§1, 2, 6, 9, 12 are normative for this record.
**Normative safety spec:** `docs/trading/CHARTER-AND-SAFETY-SPEC.md`
**Machine-readable limits:** `cosmo_host/priv/trading/risk_limits.json`, `cosmo_host/priv/trading/egress_allowlist.json`

## Purpose (plan §1)

A **paper-first trading component inside Cosmo** — market data in, signals computed, trades simulated against a hard risk governor, every outcome ledgered, and the learning continuum examined on whether it can record, recall and apply lessons from the run.

It is deliberately two things at once:

1. **The foundation of a rebuilt trading stack** — data, backtesting, paper execution, risk, and PnL, done properly this time.
2. **A learning-continuum examination** — a real, bounded domain where "Cosmo learned something" is measurable: lessons taken during the run must be recallable and applicable afterwards, with receipts.

## Hard lines (plan §2 — non-goals)

- **No live trading and no real funds** anywhere in this programme. Live execution is a separate, future owner decision.
- **No PumpDesk restart.** PumpDesk stays down (taken down 2026-12-22 at Ove's order; final realised −14.458 SOL). Its *lessons* enter this programme as requirements; its code enters only if a later audit explicitly admits a piece.
- **No token, no public mainnet chain.** The SOON lane is devnet/testnet only.
- **No TypeScript or Python in the Cosmo host proper** (Cosmo design law): bulk logic in Rust crates, Phoenix/Elixir/OTP for the eternal shell, Rattle where it fits.
- **No self-promotion.** Strategies and forged tools stay in shadow/quarantine until gates + owner ruling promote them.
- **Paper trading only.** The component holds **no wallet keys and no exchange credentials**; network egress in paper mode is data-sources only, allowlisted (see the charter & safety spec).

## Waves (plan §9) and acceptance criteria

| Wave | Content | Acceptance (receipts required) |
| --- | --- | --- |
| **W0 — Charter & safety spec** | Build plan ratified; paper capital + limits (§6) fixed; egress allowlist; no-keys attestation | Spec merged; `qua_secret_scan` clean on the plan's repo changes |
| **W1 — Data foundation** | Ingestion continuum; SQD/Plume + DIA + Pyth + one reference-price adapter; normalised schema; archive + replay | Archive rebuild from sources reproduces identical event count/hash; data-quality gates demonstrated on a corrupted-feed fixture |
| **W2 — Backtest & paper broker** | Backtest engine; paper broker; PnL ledger | Reproducibility: same inputs ⇒ identical run hash, twice; worked example (PLUME history) end-to-end |
| **W3 — Risk governor** | All §6 limits, breakers, kill switches | Fault-injection suite: stale feed, disagreement, daily-loss and drawdown halts each fire and receipt |
| **W4 — Learning continuum test** | Bridge + lesson schema + recall/apply exams (§7) | Exam report with the three-part verdict, evidence-linked |
| **W5 — Cosmo integration** | Skills as `SKILL.json`; structured-output hook coverage; status/report surfaces; leverage pass (`qua_gates_run` + roster) | Gates green (mix + cargo); every served output sampled and schema-checked |
| **W6 — SOON witness lane** | §8 S1–S2 | SOON devnet chain live on Texas; anchor + inclusion proof verified on both chains |
| **W7 — Hardening & evaluation** | Chaos runs (source outage, gap storms), cost/latency profile, docs | Evaluation report: what the component can and cannot honestly do |
| **WZ — Close-out & decision gate** | `.planning` completed; Plane task closed; remainders registered | Owner decision point: extend, productise, or park — with the evidence pack attached |

## Sequencing law

- **W3 gates W4** — no learning test on an ungoverned broker.
- **W6 never blocks W1–W5** — the SOON witness lane is parallel, never blocking.

## Deconfliction

- This programme works **only** in its own worktree inside the Cosmo folder: `.wt/trading-component` on branch `feat/cosmo-trading-component`. It never touches the main checkout's working tree or other `.wt/*` worktrees.
- The cosmo-superlean-deepening programme is mid-flight in the same repo; this programme keeps its own worktree and its own file namespace (`.planning/phases/cosmo-trading-component/`, `docs/trading/`, `cosmo_host/priv/trading/`) to avoid collisions.

## Realm binding

- Realm binding pre-flight passed (fresh muse-ssh PASS) before coding in the Texas Cosmo checkout.
- Receipt: `evidence/Cosmo-binding-receipt-2026-12-24-provision.json`
- Continuation coordinator (2026-12-24): fresh muse-ssh PASS re-proven before W2 coding (the earlier PASS does not carry across seats). Probe verdict `pass`, checked 2026-12-24T12:52:04Z, same receipt file. The first hold attempt timed out at the hold stage; the designated session was then found live and the re-run passed hold + probe cleanly.

## Status

- **W0 — Charter & safety spec: DONE** (2026-12-24). PR #245 merged at `ba29f223` with a genuine 5/5. Charter & safety spec, fixed §6 risk limits, egress allowlist, no-keys attestation, machine-readable config (`risk_limits.json`, `egress_allowlist.json`).
- **W1 — Data foundation: DONE** (2026-12-24). PR #246 merged at `763974b5` under the owner's score-skip ruling on fully green CI (ruling comment 8033445173, 2026-12-24 23:49 AEDT). **No 5/5 is claimed for W1.** Receipt: `W1-RECEIPT.md`; gate record: the programme's `w1-gate-escalation.md`.
- **W2 — Backtest & paper broker: DONE** (2026-12-25). PR #247 merged at `aaa31572` under the owner's score-skip ruling on fully green CI (ruling comment 8036340395, 2026-12-25 01:32 AEDT). **No 5/5 is claimed for W2.** Receipt: `W2-RECEIPT.md` (incl. gate disposition); gate record: the programme's `w2-gate-escalation.md`.
- **W3 — Risk governor: BUILT, awaiting gate** (2026-12-25). Governor module with all §6 limits, kill switches and halt receipts; F-1 fully disposed — ExecutionPermit issuance moved to the governor and the backtest engine runs as a governed session (no governor bypass remains). Receipt: W3-RECEIPT.md (incl. the leverage-pass host outage note).
- W4–W7, WZ: not started.

## Registered remainders

- **W3-CARRY-F1** — PR #247 finding **F-1** (paper broker is a public unrestricted execution API with no risk governor) carries whole to **W3 — Risk governor** under the owner's 2026-12-25 score-skip ruling for PR #247: W3 delivers the risk governor and ExecutionPermit issuance. The W2 interim mitigation (crate-internal ExecutionPermit, backtest-only minting) stays in force until W3 lands.
- **W7-HARDENING-F2-F5** — PR #247 findings **F-2 residual** (fixed-point truncation semantics of the Decimal type; charge paths already round conservatively) and **F-5** (backtest_demo working-set bounds family, successor to the addressed F-3/F-4) are registered as a hardening remainder owned by **W7 — Hardening & evaluation**, alongside W7-HARDENING-F26-F36. Registered under the owner's 2026-12-25 01:32 AEDT score-skip ruling for PR #247. Evidence: the programme's `w2-gate-escalation.md`.
- **W7-HARDENING-F26-F36** — PR #246 review findings **F-26..F-36** are registered as a hardening remainder owned by **W7 — Hardening & evaluation**, as a mirror-parity hardening pass on the Elixir `CosmoHost.Trading.Manifest` mirror and the sample builder surface they concern. Registered under the owner's 2026-12-24 23:49 AEDT score-skip ruling for PR #246. Evidence: the programme's `w1-gate-escalation.md` (round-by-round ledger, rebuttal comment 8032973003 for the stale carries F-1/F-2/F-3/F-7/F-8).
