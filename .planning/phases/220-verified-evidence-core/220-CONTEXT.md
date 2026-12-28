# Phase 220: Verified evidence core and wire contract — context

## Specification

docs/verification.md is the specification. Requirements: `.planning/milestones/v25-REQUIREMENTS.md`.

## Goal

The shared evidence layer in Rattle: framing, strict request decoding, error replies, SHA-256 and the delivery relation that both verifiers stand on.

## Depends on

Nothing. Everything in this phase is used by both machines; 221 and 222 add events on top and must not change the framing or error replies.

## Files

- kernel/core/evidence/**
- kernel/core/verify_port/** (frame loop and dispatch)
- cosmo_host/native/cosmo_kernel/src/verify/evidence.rs, mod.rs
- cosmo_host/native/cosmo_kernel/src/bin/cosmo_verify_port.rs, src/frame.rs
- kernel/conformance/verify.jsonl (port and error cases)
- docs/verification.md (contract)

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- The verifier knows no tool or skill by name; every request carries its descriptor. Gates are never weakened.
