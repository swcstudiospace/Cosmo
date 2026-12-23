# Omega Prime Rust core

Engine mechanics for Omega Prime in Rust — the loop turn-cycle state
machine (R1) and the in-process event machinery (R3) — bound to Python
through one thin PyO3 shim, behind the contract types landed by PR
#149 (`RunHandle`/`PromptQueue`/`RunState`/`AgentEvent`/`StreamDelta`
in `omega_prime/agent/conversation_loop.py`). The binding contract is
`pyo3-contract.md` in the programme record; the design is
`architecture.md` §4:

- `crates/omega-core` — pure Rust `rlib`, zero binding dependencies.
  It compiles and tests with no Python in the room.
- `crates/omega-core-py` — the only crate that knows Python exists.
  A shim: plumbing only, no business logic.
- `omega_prime/native/` — the Python wrapper package. It owns loading,
  typing and the fail-closed fallback to the pure-Python
  implementations (a supported configuration, CI-tested both ways).

## Build and test

Rust side (toolchain pinned by `rust-toolchain.toml`):

```bash
cargo test -p omega-core        # the core's own suite (default member)
cargo build --workspace         # core + shim
```

Python binding (maturin; run from the shim crate directory so the
repo's own `pyproject.toml` is not mistaken for a maturin project):

```bash
pip install maturin             # or: pip install -e '.[native]' at the repo root
cd rust-core/crates/omega-core-py
maturin build                   # an abi3 wheel (cp311+) under target/wheels/
```

For a source checkout, place the wheel's `_native.abi3.so` at
`omega_prime/_native.abi3.so` (git-ignored) — that is the artefact
`omega_prime.native` probes for. (`maturin develop` is *not* the flow
here: in this non-mixed layout it installs a top-level `_native`
package into the venv instead of the `omega_prime._native` submodule.)
With the module present, `omega_prime.native` selects the Rust
implementation and records `native_core: rust` in the capability
fragment; without it — or on a contract-version mismatch — the same
package serves the pure-Python fallback and records
`native_core: python`.

## Conformance

One scenario suite, two engines: `omega_prime/tests/
test_native_loop_conformance.py` runs the same scripted scenarios
against both implementations and diffs outcomes and event streams.
The golden-schema drift check is
`omega_prime/tests/test_native_contract_schema.py`. Both run in the
normal Python suite, in both configurations.

## Wave 4 — the oh-my-pi ports

`omega-core` also carries the oh-my-pi rows of the programme's port
matrix: `turn_cycle` (O-1, the agent loop's model/tool alternation
with boundary steering and abort rules), `pause_gate` +
`live_steer` (O-2, the boundary-polled pause gate and the live
steering claim channel), `dispatch` + `schema_validate` (O-4, tool
dispatch mechanics and argument validation), and `primitives`
(O-5, the diff crate's line-diff core and the edit crate's
exact-match primitive). Every one is mirrored in the Python fallback
and covered by `omega_prime/tests/
test_native_omp_port_conformance.py` in both configurations;
`capabilities()` now reports `dispatch` and `primitives` as served.
