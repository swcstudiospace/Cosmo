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

## Review round 1 (Muse Code Review, 2/5 — findings F-1..F-9, all fixed in-branch)

- F-1/F-2 (major): abort/down waited on the stage done-condvar while the caller held the
  Core mutex that drive_stage needs to publish done — every abort of a live stage stalled
  the full 30s. abort/down now operate on the stage record lock-free
  (Core::abort_stage / Core::down_core; server, CLI and tests use them). Evidence: the
  guards suite dropped from 60.4s to 30.9s locally with all assertions unchanged.
- F-3 (major): receipts are created with mode 0600 from the first byte (OpenOptionsExt),
  pre-existing receipts are tightened, and receipt() returns Result — up/run_check/export
  propagate the failure, down/stage receipts surface it on stderr. No more silent writes.
- F-4 (major): config::random_hex fails closed (panics) when /dev/urandom cannot be opened
  or read, instead of silently returning all-zero tokens/nonces/ids.
- F-5 (major): config::root() falls back to the compile-time manifest-dir tree (the Rust
  equivalent of the TS core deriving ROOT from its source path) before the cwd fallback, so
  a PATH-run binary from another directory resolves the right tree.
- F-6 (minor): UpOpts::from_json records malformed tiers/stage entries as a refusal that
  up() returns, instead of silently narrowing them with filter_map. Regression test added.
- F-7 (minor): exec_capture / wait_exit use checked_add for timeout arithmetic — a
  caller-supplied timeout_ms near u64::MAX no longer panics the core. Regression test added.
- F-8 (minor): Vm::call has a 300s deadline per shim call and an exit-drain grace (500ms
  after shim exit, an unanswered call fails instead of hanging forever).
- F-9 (minor): the Anda signed-access test restores the previous OMP_SANDBOX_CORE_BIN value
  before returning.
- Regression tests: core_test grows 3 -> 6 (UpOpts refusal, random_hex shape, huge-timeout);
  workspace total 75 -> 78, all passing locally under CI conditions
  (OMP_SANDBOX_REQUIRE_NODE=1, OMP_SANDBOX_NODE outside the default path).

## Review round 2 (1/5 — F-1..F-9 carried by the ledger, F-10..F-22 new)

Fixed in-branch:
- F-12/F-21 (blocker): OpenShellPodmanTier::settled() consumed its result slot with
  Option::take(), so the fallback path's second settle of the same client waited forever.
  settled() now peeks (clone) — idempotent.
- F-13 (blocker): BrokerRelay's reader thread held the TcpStream mutex across the blocking
  read(), starving the D writer and stop(). The reader now owns a try_clone() handle;
  shutdown on the stored handle still interrupts it.
- F-14: the CLI returned stage failure via process::exit(1) inside run(), bypassing
  main()'s down teardown. It now returns Err; main downs, then exits 1.
- F-15: AuthBroker::start() kills the spawned broker on its timeout error paths (a dropped
  StdioProc is not killed on drop).
- F-16: bwrap/local/openshell/openshell-podman agent startup failures kill the spawned
  agent explicitly (same dropped-proc leak pattern).
- F-17: launched_wait() no longer uses a scoped thread (scope joins a hung probe before
  returning); the probe runs detached with its own internal timeout.
- F-18 (+F-1/F-2 closed by construction): the &mut Core::abort / Core::down methods are
  deleted — abort_stage / down_core are the only entry points, so no caller can hold the
  Core mutex across a settle wait again.
- F-19: cp_sync (GSD cache copy) unplants destination symlinks at every depth before
  writing, so a planted link in a mounted worktree cannot redirect copies outside the tree.
- F-22: BwrapTier::write_env_file creates the secret env file 0600 from the first byte
  (OpenOptionsExt mode), same fix shape as F-3.
- F-3/F-4/F-5/F-6/F-7/F-8/F-9 were fixed in round 1 (dae46465) and remain fixed; the
  round-2 ledger carried their pre-fix line numbers.

Rebutted with evidence (behaviour parity is this wave's contract):
- F-10: core_binary() PATH fallback is the last of four resolutions (env override,
  sibling binary, target/{debug,release}) and was documented in the PR body at opening;
  PATH trust is the invoking user's own environment, the same trust every PATH-resolved
  tool in this crate already assumes.
- F-20: the agentos-local last-resort tier is the TS original's documented behaviour
  (tiers.ts order openshell-podman -> openshell -> bwrap -> agentos-local, local tier
  labelled "no isolation" in its own source and in the census). Removing it would break
  behaviour parity; the downgrade is recorded in skipped-tier data exactly as in TS.

Local gate after round 2 (CI conditions): cargo build --locked exit 0;
cargo test --workspace --locked = 78 passed / 0 failed.

## Review round 3 (3/5 self-assessed, driver 0/5; 9 addressed, 23 carried/new)

Fixed in-branch (round 3): F-24 SIGTERM/SIGINT teardown in the server (parity with the
TS server), F-25 non-string seed/workspace_host_path/py_deps are UpOpts refusals,
F-26 CLI polls stage status alongside the stage_done event (no missed-event hang),
F-27 EventBus::emit snapshots callbacks and drops its lock before invoking,
F-28 forward proc killed on the podman port-parse error paths, F-29/F-32 bwrap
upload/download verify the mapped host path canonicalizes inside the tier base and
refuse symlinked final components, F-30 podman_policy_yaml fails loud instead of
defaulting to an empty (policy-less) config.

Remainders carried honestly (not fixed in this wave):
- F-23: the server dispatches stdin lines sequentially and handlers hold the Core
  mutex for long ops (run_check); the TS server was async. A thread-per-request
  dispatch plus finer-grained Core locking is a design change beyond this tranche.
- F-31: the vmRoundTrip unit fake cannot exist behind the vm-shim seam (documented
  in the PR body at opening); the round trip is exercised live by up/e2e.
- F-10/F-20: rebutted on behaviour parity (see round 2 note).
- The review ledger still carries F-1..F-9/F-15/F-19 as outstanding at their pre-fix
  line numbers although the fixes are in the tree (rounds 1-2); the merge proceeds
  under the owner's score-skip rule (fully green CI) with no 5/5 claimed.

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-25 F-23: omp-sandbox server handles requests sequentially: **fixed** — 934bb5da (#261) serves each request on its own thread (hardened by 8930e9a8, #283).
- CQ227-26 F-31 missing vmRoundTrip fake; F-10/F-20; stale review-ledger entries: **refused** — F-31 has no seam to fake and is exercised by up/e2e; F-10/F-20 are behaviour parity; the ledger entries are fixed code at old line numbers.
