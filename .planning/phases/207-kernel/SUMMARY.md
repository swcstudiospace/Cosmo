# Phase 207 — Rattle kernel and Rust twin

Milestone v23 (Cosmo Super Intelligence). No issue tracking, by owner ruling.

## Delivered
- `kernel/`: Rattle core copied from swcstudiospace/forge-bot (commit in
  `kernel/FORGE_COMMIT`): protocol, turn machine, edit planner, port; plus new
  proved crates `core/phase` (continuum phase machine) and `core/cycle`
  (superposition: observe, reflect with truth/power veto, collapse by choice or
  single >0.92 surge, emit, archive) and `core/kernel_port`.
- `cosmo_host/native/cosmo_kernel`: Rust twin of the turn, phase and cycle
  kernels with the same wire protocol; NIF `CosmoHost.Native` exposes phase and
  cycle steps and `Continuum.Machine` takes its transitions from it.
- `.github/workflows/kernel.yml`: proves and tests the Rattle kernel on the
  ci-pool runners and runs the same conformance files against the Rattle and
  Rust ports; host CI runs `cargo test` for the twin.

## Verified (local, this CPU has no AVX2 so Rattle runs under QEMU)
- `bazel build //core/...` with proofs: success; Rattle tests 25/25.
- Conformance: turn 28/28 and phase+cycle 16/16 on both Rattle and Rust.
- `cargo test`, `cargo clippy -D warnings` (cosmo_kernel, cosmo_native).
- `mix test`: 339 passed.
