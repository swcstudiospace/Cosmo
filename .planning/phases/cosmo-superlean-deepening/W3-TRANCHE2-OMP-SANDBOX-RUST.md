# W3 tranche 2 — omp-sandbox TS core → Rust: phase record

Programme: cosmo-superlean-deepening, wave W3 (unsupported-code migration),
tranche 2 (design §2 W3.3). PR: swcstudiospace/Cosmo#220, branch
feat/w3-omp-sandbox-rust. Behaviour parity is the contract.

## What landed

- New crate crates/omp-sandbox-core (~6.6k lines Rust) mirroring the TS
  module shape; bins omp-sandbox-core (NDJSON server) and omp-sandbox (CLI).
- Launch seam is now Rust→Rust: the Anda wrapper (core_child.rs) spawns the
  core binary (OMP_SANDBOX_CORE_BIN / sibling / target dir / PATH) instead of
  node src/core/server.ts.
- Removed: all of omp-sandbox/src/ (2,712 TS lines incl. cli.ts), the four TS
  test files (1,533 lines), tsconfig.json, and the dead scratch/host-stage.ts
  (census proof: no import, no package.json script, no CI reference).

## The vm.ts boundary decision

vm.ts wrapped @rivet-dev/agentos-core / @rivet-dev/agentos-sandbox, which are
TypeScript-only: no Rust crate, native library, or language-agnostic protocol
exists for agentOS library mode. Per the design (keep the wrapped library call
behind the Rust seam, or replace it), the call stays behind a thin named seam:
crates/omp-sandbox-core/src/vm-shim.mjs (68 lines), a single Node script
hosting the agentOS libraries, driven by vm.rs over newline-JSON on stdio.
It is the only JS left in the core; package.json survives only as the shim's
dependency manifest. The sandbox tiers only ever spawn the native
sandbox-agent binary; they never used the JS client.

## Test parity

The four TS suites were ported to Rust integration tests driving the same
external behaviour (same fake-omp fixture, same mapped-fake-tier technique,
real git/tar/sh underneath): core 3, paths 12, guards 34, ops 18, plus the
pre-existing Anda wrapper suite 8 — 75 tests. Gate: cargo build --locked
exit 0; cargo test --workspace --locked exit 0, 75 passed / 0 failed.
One TS test could not be ported 1:1: the vmRoundTrip unit test, whose fake
was the agentOS VM object itself; behind the shim the round trip is exercised
live by up/e2e instead of a unit fake.

## CI fixes during the PR (both test-harness, no test weakened)

1. Anda signed-access stub: written as core-stub.mjs with a CommonJS body
   (require undefined in ESM scope); it had silently skipped locally because
   OMP_SANDBOX_NODE was unset, while CI sets OMP_SANDBOX_REQUIRE_NODE=1.
   Renamed to core-stub.cjs (c9f04070).
2. Fake-omp spawn (381eded0): core/guards/ops tests spawned the literal
   "node" with env_full (cleared child env), so Rust resolved the bare name
   against the default search path only — /usr/bin/node exists on dev hosts
   (local pass) but CI Node lives in the hostedtoolcache, so core_test
   failed fast with spawn NotFound (cargo stops at the first failing target,
   hiding the same latent bug in the other two suites). Tests now spawn
   config::node_bin() (OMP_SANDBOX_NODE, set by the workflow to the absolute
   node path) — the same resolution the product code uses. Verified locally
   under CI conditions (OMP_SANDBOX_REQUIRE_NODE=1, OMP_SANDBOX_NODE
   pointing outside the default path): 75 passed / 0 failed.

## Left in TS/JS, with reasons

- vm-shim.mjs — the agentOS boundary above (TS-only libraries).
- tests/fake-omp.mjs — the omp test double, driven by the Rust suites.
- tests/e2e.py — local-only live driver (named external harness glue,
  excluded from hermetic CI by design).
