# Phase 229: Trading hardening record and paper run (owner-gated) — context

## Specification

Requirements and steps: `.planning/milestones/v26-REQUIREMENTS.md`, Phase 229.
Programme records: `.planning/phases/cosmo-trading-component/`, `.planning/phases/cosmo-trading-paper-run/PLAN.md`.

## Goal

The owner-gated trading items are recorded, and the bounded paper run and its evaluation happen only on the owner's ruling.

## Depends on

The owner: the P3 run-start ruling (paper-run CHARTER §7.1), the W6-R1 decision and the real LessonKeyring key.

## Files

- .planning/phases/229-trading-records/** (records only)

## Guards

- `paper_only` binds: no real funds, no live trading, no wallet keys (TRD-01).
- P3 starts only after the owner's run-start ruling (TRD-02).
- No code change in cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading (TRD-03).
