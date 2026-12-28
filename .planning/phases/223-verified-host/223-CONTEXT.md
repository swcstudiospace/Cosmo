# Phase 223: Verified host integration — context

## Specification

docs/verification.md is the specification. Requirements: `.planning/milestones/v25-REQUIREMENTS.md`.

## Goal

The host runs no tool call and loads no skill without a verdict, records it in the journal, and ships the verifier through CI and release.

## Depends on

221, 222. Default mode is :enforce. The host can run either binary via :agent_verify_binary.

## Files

- cosmo_host/lib/cosmo_host/agent/verifier.ex, session.ex, supervisor.ex, frame.ex, tools.ex, tools/builtin.ex, workspace.ex
- cosmo_host/lib/cosmo_host/skills.ex
- cosmo_host/lib/mix/tasks/verify.carried.ex
- cosmo_host/test/agent/verifier_test.exs, session_verify_test.exs, test/skills_verify_test.exs
- .github/workflows/host-ci.yml, kernel.yml
- cosmo_host/deploy/release.sh
- docs/kernel.md, kernel/README.md

## Guards

- Never touch trading code: cosmo_host/native/trading_core, witness_program, lib/cosmo_host/trading, priv/trading, priv/skills/trading.
- Preserve Continuum invariants (SPEC §6 write order, evidence-guarded LAND), CognitiveOS exact arithmetic, generated Quantum Rainforest skills.
- The verifier knows no tool or skill by name; every request carries its descriptor. Gates are never weakened.
