---
name: test-driven-development
description: Test-driven development — RED-GREEN-REFACTOR, tests before code.
bots: [bot-00-omega-prime]
---
<skill name="test-driven-development" version="1">
# Test-Driven Development

## L1 — Summary

Write the test first. Watch it fail. Write the minimal code to pass.
If you did not watch the test fail, you do not know whether it tests the
right thing.

Ported from Hermes Agent's `test-driven-development` skill (MIT, © 2025
Nous Research), itself adapted from obra/superpowers.

## The iron law

**No production code without a failing test first.** Code written before
its test is deleted and implemented fresh from the tests — not kept as
"reference", not "adapted" while writing tests.

## When to use

Always for new features, bug fixes, refactoring and behaviour changes.
Exceptions are the user's call, not the agent's: throwaway prototypes
(use the `spike` skill), generated code, configuration files.

## The cycle

### RED — one minimal failing test

One behaviour per test, a name that describes the behaviour (an "and" in
the name means split it), real code over mocks unless a mock is truly
unavoidable. A test that asserts a mock's behaviour tests nothing.

### Verify RED — mandatory

Run the specific test and confirm it fails for the expected reason (the
feature is missing), not with a typo or import error. A test that passes
immediately is testing existing behaviour — fix the test.

### GREEN — minimal code

The smallest change that makes the test pass. No speculative generality,
no neighbouring improvements.

### Verify GREEN, then REFACTOR

All tests green, then clean up with the suite as the net: rename,
deduplicate, extract — behaviour unchanged, tests untouched. Repeat with
the next behaviour.

## Rationalisations to refuse

"Skip TDD just this once", "I'll add the tests after", "the manual test
was enough", "deleting the code is wasteful". Each one trades a known
small cost now for an unknown large one later. The desk's verification
rules (PD-1: no completion claim without a receipt) are the same law at
programme scale — this skill is that law at function scale.
</skill>
