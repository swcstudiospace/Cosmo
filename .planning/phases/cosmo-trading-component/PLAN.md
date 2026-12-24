# Cosmo Trading Component — Phase Plan

**Programme:** Cosmo Trading Component
**Status:** W0 in progress (2026-12-24)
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

## Status

- **W0 — Charter & safety spec: IN PROGRESS** (2026-12-24). Charter & safety spec, fixed §6 risk limits, egress allowlist, no-keys attestation, and machine-readable config (`risk_limits.json`, `egress_allowlist.json`) authored in this wave.
- W1–W7, WZ: not started.
