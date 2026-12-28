# Phase 221: Tool-call verifier — context

## Specification

docs/verification.md is the specification. Requirements: `.planning/milestones/v25-REQUIREMENTS.md`.

## Goal

Every tool event (`LOAD`, `GATE`, `CALL`, `EFFECT`) is decided byte for byte by the proved Rattle machine and by its Rust twin, identically.

## Depends on

220. Tool descriptors come from the running tool list at run time; a new tool needs no verifier change. Shares verify_port and verify.jsonl with phase 222.

## Files

- kernel/core/tool_call/**
- kernel/core/verify_port/** (tool machine)
- cosmo_host/native/cosmo_kernel/src/verify/tool.rs
- kernel/conformance/verify.jsonl (tool cases)

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- The verifier knows no tool or skill by name; every request carries its descriptor. Gates are never weakened.
