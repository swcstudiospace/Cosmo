# Receipts — bot-00-omega-prime (historical record)

This directory holds 130 JSON execution receipts from the Omega Prime-era build of what is now Cosmo (December 2026; 129 files dated 2026-12-22, one dated 2026-12-23). They are **evidence, not documentation**: they are cited by path from 204 files under `.planning/`, they are never edited, and gaps are named rather than filled.

The `bot-00-omega-prime` name is the historical name of the seat that produced them. It is retained deliberately — renaming the folder would break the `.planning` citation chain and falsify the record. (Omega Prime was retired as a name on 2026-12-24; the receipts predate that ruling and belong to the era they record.)

## Contents by group

- **Phase planning & execution** — phases 97–115: `phase97-*` … `phase114-*`, `phase103-planning.json`, `phase-103-*`, `phase-104-*`, `phase-105-*`, `phase110-*` … `phase113-*`, plus the task series `00025-phase106-*`, `00035-phase-115-*`, `00050-phase-120-plans.json`, `105-02/03/04*`, `105-command-center*`.
- **Review rounds (Greptile era)** — `00050-pr87-greptile-r1/r2/r3.json`, `greptile-pr-48-r1.json`, `pr-46-greptile-round-1.json`, `greptile-pr49-round1…round4`, `greptile-pr50-round-1/3`, `greptile-pr51-round1…4`, `greptile-pr52-round1…5`, `fix-greptile-pr52-round2.json`, `greptile-round1/2-task-dashboard.json`, `gsd-00065-attach-identity-greptile.json`.
- **CI & runners** — `00053-ci-public-fork-guard.json`, `00054-ci-org-wildcard.json`, `00055-ci-runner-workdir.json`, `00056-ci-runner-image.json`, `00057-omega-ci-runners.json`, `00058-ci-runner-image-followups.json`.
- **SPE tickets** — `SPE-17041.json`, `spe-52563-w2-substrate-bridge.json`, `spe-52567-gpsl-fsm.json`, `SPE-52572-w2-substrate-leverage-tools.json`, `SPE-52573-w3b-owner-switch-specs.json`, `SPE-52573-w3-solana-anchor.json`, `SPE-52574-w4-*.json`.
- **Substrate / swarm / stack** — `substrate-leverage-w1-architecture.json`, `substrate-leverage-w1-census.json`, `00046-105-01-eventstream-contract.json`, `swarm-fanout-20261220.json`, `swarm-fanout-fix-round-20261220.json`, `stack-opt-w4-w7-delta-20261220.json`, `resolve-wiring-p2-shared-memory-rebase.json`, `wave-75-vendored-registries.json`.
- **Three-agent port** — `three-agent-port-w3-*`, `three-agent-port-w4*`, `three-agent-port-w5.json` (see Known gap), `three-agent-port-w6.json`, `three-agent-port-w7.json`, `wave9-three-agent-port-closeout.json`, `wave9-followup-149-corpus.json`, `wave9-followup-150-providers.json`, `wave-phases-80.json`.
- **Console / dashboard / hardening / misc** — `console-wave74-1*.json`, `dashboard-jobs-model-fixes.json`, `FixSchedulerServiceTests.json`, `sota-hardening-phase1-purple-roe-fix.json`, `sota-hardening-phase2-v21-audit.json`, `00059-redteam-zod-pin.json`, `00065-redteam-npm-audit.json`, `bump-pillow-13-pip-audit.json`, `qua-gates-venv-interpreter.json`, `pilot-u1-shell-chrome.json`, `P10504-brokerconfig.json`, `pr143-gitignore-rule-removal.json`, `ut-mvf5uq6p-aa6c2043.json`, `w3-ult-session-reads.json`, `gsd-plan-phase-100.json`, `reviewer-pin-c197f778.json` (2026-12-23).

## Coherence (verified 2026-12-29)

- 130 files on disk, 130 tracked in git; no duplicate names, no untracked additions.
- 129 of 130 files parse as valid JSON.

## Known gap

`three-agent-port-w5.json` is a 1-byte file (a single newline), not valid JSON — an empty placeholder receipt. Wave 5's substance is evidenced by the w4/w6/w7 receipts and `wave9-three-agent-port-closeout.json`. The gap is recorded here rather than repaired: a receipt written after the fact would not be evidence.
