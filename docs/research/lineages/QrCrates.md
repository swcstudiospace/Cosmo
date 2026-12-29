
Paginate.I couldn't submit this through `yield`: the tool was withdrawn at the start of the session, so the report is below as plain text. LOC are from a `grep` last-line probe over every `.rs`. I could not run `wc`, cargo, or git, because `exec` and `read` were denied outside the workspace. Nothing was compiled or tested.

# Summary

- `crates/` holds 13 `qr-*` crates, 23,745 src LOC plus 540 LOC of integration tests in `qr-vector-store`. The workspace manifest is `crates/Cargo.toml`, with `resolver = "2"` and 13 members at lines 10-26.
- There is no root `Cargo.toml`, no `Cargo.lock`, no `rust-toolchain`, and no `rust-version` in any manifest.
- The only third-party dependencies in the whole workspace are `serde` (derive) and `serde_json`, plus path dependencies between the crates.
- SHA-256 is hand-rolled (FIPS 180-4), and the RNG is a hand-rolled SplitMix64. There is no `unsafe`, FFI, network, or GPU code. Each crate carries its own copy of these small primitives.
- Every crate is edition 2021, version 0.1.0, with no `license` field. The repo `LICENSE` is **GNU AGPL-3.0** (`LICENSE:1-2`).
- Each crate is a Rust rewrite of Julia "TOOL" modules from the supercompute repo. The doc headers carry the Julia source path for each port.
- Real logic is calculators, parsers, state machines and data types, all with in-file `#[cfg(test)]` unit tests. Every external boundary is a trait with an `Unavailable*` stub, or an in-memory implementation.
- CI is not wired up for these crates. `.github/workflows/` has no job that touches `crates/` or `qr-` (grep found nothing). The only Rust references are `dtolnay/rust-toolchain@stable` in `ci-cd.yml:289` (Tauri desktop build) and `release.yml:153`.
- The "rust-engine" cargo build in `README.md:410` points at `110_REASSEMBLY/rust-engine`, which is not under `crates/` and is out of scope.
- There is no Rattle code in these crates. They map onto the Elixir/NIF layer, not onto a Rattle kernel.

# Dependency graph

All edges are path dependencies.

- `qr-etd-core` has no dependencies.
- `qr-template-engine` has only serde and serde_json.
- `qr-web3-chains`, `qr-vector-store`, `qr-repo-tools`, and `qr-wasm-kernels` have no workspace dependencies.
- `qr-protocol` → etd-core, template-engine.
- `qr-command-runtime` → etd-core, protocol.
- `qr-defi` → web3-chains.
- `qr-rainforest-core` → template-engine, web3-chains.
- `qr-supercompute-r` → etd-core.
- `qr-warp-revenue` → etd-core.
- `qr-warp-terminal` → protocol, warp-revenue.

Note that `qr-command-runtime` does not depend on `qr-warp-terminal`. `warp_speed_commands.rs:169-178` defines backend traits with `UnavailableWarpBackends` instead, which fails with "qr-warp-terminal not yet available (W3 part C)". That stub is stale now that the crate exists.

# Per-crate findings

Test status below means in-file unit tests were found by grep. None were run.

| Crate | Src LOC | Purpose and public API | Real vs stub | Native/heavy deps | Verdict |
|---|---|---|---|---|---|
| `qr-etd-core` | 1,584 | Canonical formula `etd_value` = (T_trad − T_enh) × rate, with `EtdValue` (`lib.rs:43-66`). `calculator.rs` has `EtdCalculator`, `calculate_etd`, `generate_etd_report`, `project_annual_value`. `foundation.rs` has `calculate_etd_hours`, `create_expchain_transaction`, `generate_blockchain_proof`, `validate_etd_quantum_state`, and the `AustralianStablecoinFoundation` type. `rng.rs` and `sha256.rs` are the shared primitives. | Real. The `lib.rs` test checks the worked examples 5595 / 29850 / 14955. | None | **Reuse** (path or git) or port to the NIF layer. It is pure, dependency-free, deterministic, and the other crates build on it. |
| `qr-template-engine` | 3,464 | Rewrite of 14 template-pattern modules: attractor_detection, boundary_dynamics, context_audit, control_loop, emergence_metrics, field_protocol_shells, prompt_program_template, quantum_context_metrics, recursive_framework, resonance_measurement, scoring_functions, shell_runner, symbolic_residue_tracker, unified_field_engine. Plus `num.rs`, `rng.rs`, `sha256.rs`. | Mostly real: KMeans and a DFT are implemented directly. The embedder is a trait with a deterministic stand-in. `symbolic_residue_tracker.rs:3` is a true stub (symbolic simplification passes expressions through). `scoring_functions.rs:161-164` hard-codes the source's placeholder sub-scores (0.8, 0.85, 0.75, 0.7). `shell_runner.rs:215` runs `sh -c` with unsanitised `{$key}` substitution. | None | **Port selectively** to the NIF layer: the numeric and field-dynamics modules, with a pure-data API. **Leave out `shell_runner`** because of the injection risk. Cosmo has its own execution and approval path. |
| `qr-protocol` | 3,182 | Universal command protocol. `command_interface` has the adapter trait, `parse_universal_syntax`, an ETD and quantum-metrics calculator, and `AdapterRegistry`. `identity_protocol` has "I am this" identities, evolution, fork, merge, entanglement and networks. `unified_router` does alignment routing with boxed closure handlers. `unified_slash_command` has `ConsciousnessLevel` and `UnifiedAdapter`. | Real, in-process logic only. `unified_slash_command.rs:9` delegates `execute_alignment_command` to an external `AlignmentCommand` module that does not exist in the workspace. | None | **Port the concepts** into the Rattle kernel or the Elixir `continuum/` directory, not the code. Slash-command and consciousness-level routing is application semantics, and the closure-based registry does not cross a NIF boundary well. |
| `qr-command-runtime` | 4,166 | `claude_adapter`, `sdlc_types`, `team_protocols`, `enterprise_utils`, `warp_speed_commands`. | The Claude adapter does not call Anthropic: the Python bridge is a stub and reports `python_bridge: false` (`claude_adapter.rs:10-14`). `enterprise_utils.rs:9-19,184,537-586` has mock encryption and fixed-result SOX/PCI/GDPR validators. Notifications are mocks (`team_protocols.rs:10`). | None | **Leave out.** It is mock-heavy enterprise scaffolding and the Claude adapter is not functional. Cosmo's real agent logic is meant to come from oh-my-pi, prime-agent, hermes-agent and evot. |
| `qr-rainforest-core` | 916 | The Rainforest core (`ContextSeed` → `ContextSapling` → `MatureContext`) in `rainforest_core.rs`: mycorrhizal network, nutrients, photosynthesis, `grow_to_maturity`, `similarity`, a graph, and a seeded `Rng`. Also `demonstration_learning` (similarity, KMeans-style clustering, knowledge graph) and `python_bridge`. | The core and learning code are real. `python_bridge.rs` is an honest stub: every call returns `BridgeError::Unavailable` (lines 33-80). The digest at `rainforest_core.rs:10` is an FNV-style **non-cryptographic** stand-in, so do not use it for security. | None | **Best candidate to port.** It is the closest thing here to the "Quantum Rainforest Kernel". The Rattle kernel needs to be designed first, and the crate is small and pure enough to port. Drop `python_bridge`. Replace the digest with a real hash. |
| `qr-vector-store` | 973 + 540 tests | `VectorStoreManager`, a `VectorIndex` trait, `InMemoryIndex` (exact cosine), `Document`, `SearchResult`, `ConsciousnessLevel`, and `WARP_VECTOR_*` env constants (`lib.rs:39-44`). Its own tests directory has `integration_test.rs` and `vector_store_tests.rs`. | `lib.rs:9-16`: the FAISS bridge is not implemented. `initialize_store` checks that the files exist but does not parse the FAISS format. Embeddings are a hash-based placeholder (`lib.rs:22-25`). | None | **Leave out.** An exact in-memory index with fake embeddings is not production-grade. Cosmo should back this with its own store or a real crate such as `hnsw`. |
| `qr-web3-chains` | 1,621 | Ethereum and Polygon clients, `abi.rs`, an `RpcTransport` trait, `rpc_call`, and `ScriptedTransport`. | Request building and response parsing are real. The only transport is `UnavailableTransport` (`rpc.rs:45-52`), so no live RPC. | None (no HTTP client) | **Leave out** unless Cosmo needs chain access. If it does, treat this as a reference only. |
| `qr-defi` | 2,057 | `defi_protocols`, `gateway` (a `ChainGateway` trait), and `nft_manager`. | `gateway.rs:182-188` is an `UnavailableGateway` stub, and `gateway.rs:135` is a placeholder with fixed reserves. `nft_manager.rs:171-175` has a mock Pinata upload. | None | **Leave out.** It is stubs over stubs. |
| `qr-supercompute-r` | 1,664 | `dimensional_monitor`, `etd_validator` (Monte Carlo), `r_integration`, `web_interface`, `xml_transformer`, plus an `EtdModelTrainer` trait. | `r_integration.rs` is an honest stub (the R bridge is unavailable). `UnavailableMlTrainer` is a stub. `dimensional_monitor` uses simulated measurements. `xml_transformer.rs:173` uses a stand-in digest. | None | **Leave out**, apart from maybe the statistics helpers. |
| `qr-warp-revenue` | 1,500 | `production_revenue`, `quantum_etd`, `revenue_science`, `value_maximizer`, `warp_speed_revenue`. | Business-calculation logic, unverified. | None | **Leave out.** It is revenue modelling, not kernel or agent logic. |
| `qr-warp-terminal` | 1,352 | `terminal_mesh`, `dual_terminal_identity`, `pareto_lang_parser`, `warp_speed_terminal`. | `terminal_mesh.rs`: `MeshConfig::placeholder()` (line 51) and an in-memory transport, so no real socket. `warp_speed_terminal.rs:4,87`: GPU tokenisation is a stub, so `tokenize` is the CPU path. The parser is real. | None | **Leave out.** If Cosmo wants a Pareto-lang parser, port `pareto_lang_parser.rs` alone. |
| `qr-repo-tools` | 1,094 | Julia to Rust and "programmer" text-rewriting scripts: `fix_julia_syntax`, `update_readme`, `update_to_programmer`, `verify_*`, `textutil`. | Real and uses `std::fs`. Its tests use `std::process::id()` for temp dirs. | None | **Leave out.** These are one-off migration scripts, not runtime logic. |
| `qr-wasm-kernels` | 172 | Numeric kernels from `minimal_julia_wasm_test.jl`: `simple_math`, `pattern_recognition_kernel` (RMS), `consciousness_multiplier` (2.5^(level−1)), `fibonacci_iterative`. | Real but trivial. `fibonacci_iterative` has unchecked `i64` addition, so it overflows for large `n` (`lib.rs:46-52`) [INFERENCE: panics in debug, wraps in release]. | None | **Leave out.** Trivial, no dependencies, and it adds nothing. |

# Cross-cutting risks

- **Compile risk.** Very low. Edition 2021, serde-only, no `unsafe`, no build scripts and no proc-macros beyond serde derive. [INFERENCE] these should build on any recent toolchain, including the named rust 1.100. This is unconfirmed because nothing was compiled.
- **Missing reproducibility files.** There is no `Cargo.lock` and no pinned toolchain. Pin `serde` and `serde_json` in Cosmo's own lockfile if any crate is pulled in.
- **Licence.** AGPL-3.0 at the repo level. The crate manifests carry no `license` field. If Cosmo (a public GitHub repo, `swcstudiospace/Cosmo`) takes a path or git dependency on this code, the AGPL's network-use copyleft likely applies to the combined NIF. Settle the licence question with the owner before any `Cargo.toml` dependency, or port from scratch.
- **Not NIF-ready.**
  - Nothing here uses `rustler`.
  - The APIs are Rust-native: boxed closures, trait objects, `BTreeMap<String, serde_json::Value>`.
  - Crossing the NIF boundary would need a thin wrapper that exposes plain terms or JSON.
  - Anything that runs long (the Monte Carlo in `etd_validator`, KMeans, DFT) must go on dirty schedulers.
- **No CI coverage.** Nothing builds or tests these crates in CI, so their "tests exist" status is unverified.
- **Simulation and placeholder logic.** Several crates fake results: simulated measurements, placeholder scores, fixed-reserve gateways, mock compliance validators. Do not carry any of that into production without replacing it.

# Recommendation

1. Port `qr-rainforest-core` as the seed of the Cosmo kernel, with the real hash substituted and the Python bridge dropped.
2. Reuse or port `qr-etd-core` for the shared deterministic primitives (SHA-256, RNG, ETD).
3. Port `qr-template-engine`'s numeric modules selectively, and leave out `shell_runner`.
4. Treat `qr-protocol` as a concept source for the Rattle/continuum design, not as code to import.
5. Leave out the other crates: `qr-command-runtime`, `qr-vector-store`, `qr-web3-chains`, `qr-defi`, `qr-supercompute-r`, `qr-warp-revenue`, `qr-warp-terminal`, `qr-repo-tools`, `qr-wasm-kernels`.

# Not covered

- I read only the crate headers, `lib.rs` files, manifests, and targeted greps.
- I did not read the full bodies of the large modules (`enterprise_utils`, `warp_speed_commands`, `team_protocols`, `unified_router`, `identity_protocol`).
- Test counts were approximate from grep, which caps output at 10 matches per file when several files are searched.
- I did not inspect `110_REASSEMBLY/rust-engine` or the two `warp-server` crates, which are non-`qr-*` Rust.
- I did not check git history.Overflow claim confirmed (`lib.rs:48`, unchecked `a + b`, overflows `i64` for n > 92). Now submitting the result.The `yield` tool was withdrawn at the start of the session, so I could not submit this report through it. Every attempt to reach it or any realm tool returned `POLICY_DENIED`. The report below is the full result, with one correction to the earlier version: the `fibonacci_iterative` overflow is confirmed, not inferred. I checked it just now at `qr-wasm-kernels/src/lib.rs:46-52`: the loop does an unchecked `a + b` on `i64`, which overflows for n > 92.

Nothing was compiled or tested. LOC come from a `grep` last-line probe over every `.rs`. `exec`, `read` and `list` were denied outside the workspace, so there was no `wc`, no cargo and no git.

# Summary

- `crates/` holds 13 `qr-*` crates, 23,745 src LOC plus 540 LOC of integration tests in `qr-vector-store`. The workspace manifest is `crates/Cargo.toml`, with `resolver = "2"` and 13 members at lines 10-26.
- There is no root `Cargo.toml`, no `Cargo.lock`, no `rust-toolchain`, and no `rust-version` in any manifest.
- The only third-party dependencies in the whole workspace are `serde` (derive) and `serde_json`, plus path dependencies between the crates.
- SHA-256 is hand-rolled (FIPS 180-4), and the RNG is a hand-rolled SplitMix64. There is no `unsafe`, FFI, network, or GPU code. Each crate carries its own copy of these small primitives.
- Every crate is edition 2021, version 0.1.0, with no `license` field. The repo `LICENSE` is **GNU AGPL-3.0** (`LICENSE:1-2`).
- Each crate is a Rust rewrite of Julia "TOOL" modules from the supercompute repo. The doc headers carry the Julia source path for each port.
- Real logic is calculators, parsers, state machines and data types, all with in-file `#[cfg(test)]` unit tests. Every external boundary is a trait with an `Unavailable*` stub, or an in-memory implementation.
- CI is not wired up for these crates. `.github/workflows/` has no job that touches `crates/` or `qr-` (grep found nothing). The only Rust references are `dtolnay/rust-toolchain@stable` in `ci-cd.yml:289` (Tauri desktop build) and `release.yml:153`.
- The "rust-engine" cargo build in `README.md:410` points at `110_REASSEMBLY/rust-engine`, which is not under `crates/` and is out of scope.
- There is no Rattle code in these crates. They map onto the Elixir/NIF layer, not onto a Rattle kernel.

# Dependency graph

All edges are path dependencies.

- `qr-etd-core` has no dependencies.
- `qr-template-engine` has only serde and serde_json.
- `qr-web3-chains`, `qr-vector-store`, `qr-repo-tools`, and `qr-wasm-kernels` have no workspace dependencies.
- `qr-protocol` → etd-core, template-engine.
- `qr-command-runtime` → etd-core, protocol.
- `qr-defi` → web3-chains.
- `qr-rainforest-core` → template-engine, web3-chains.
- `qr-supercompute-r` → etd-core.
- `qr-warp-revenue` → etd-core.
- `qr-warp-terminal` → protocol, warp-revenue.

Note that `qr-command-runtime` does not depend on `qr-warp-terminal`. `warp_speed_commands.rs:169-178` defines backend traits with `UnavailableWarpBackends` instead, which fails with "qr-warp-terminal not yet available (W3 part C)". That stub is stale now that the crate exists.

# Per-crate findings

Test status below means in-file unit tests were found by grep. None were run.

| Crate | Src LOC | Purpose and public API | Real vs stub | Native/heavy deps | Verdict |
|---|---|---|---|---|---|
| `qr-etd-core` | 1,584 | Canonical formula `etd_value` = (T_trad − T_enh) × rate, with `EtdValue` (`lib.rs:43-66`). `calculator.rs` has `EtdCalculator`, `calculate_etd`, `generate_etd_report`, `project_annual_value`. `foundation.rs` has `calculate_etd_hours`, `create_expchain_transaction`, `generate_blockchain_proof`, `validate_etd_quantum_state`, and the `AustralianStablecoinFoundation` type. `rng.rs` and `sha256.rs` are the shared primitives. | Real. The `lib.rs` test checks the worked examples 5595 / 29850 / 14955. | None | **Reuse** (path or git) or port to the NIF layer. It is pure, dependency-free, deterministic, and the other crates build on it. |
| `qr-template-engine` | 3,464 | Rewrite of 14 template-pattern modules: attractor_detection, boundary_dynamics, context_audit, control_loop, emergence_metrics, field_protocol_shells, prompt_program_template, quantum_context_metrics, recursive_framework, resonance_measurement, scoring_functions, shell_runner, symbolic_residue_tracker, unified_field_engine. Plus `num.rs`, `rng.rs`, `sha256.rs`. | Mostly real: KMeans and a DFT are implemented directly. The embedder is a trait with a deterministic stand-in. `symbolic_residue_tracker.rs:3` is a true stub (symbolic simplification passes expressions through). `scoring_functions.rs:161-164` hard-codes the source's placeholder sub-scores (0.8, 0.85, 0.75, 0.7). `shell_runner.rs:215` runs `sh -c` with unsanitised `{$key}` substitution. | None | **Port selectively** to the NIF layer: the numeric and field-dynamics modules, with a pure-data API. **Leave out `shell_runner`** because of the injection risk. Cosmo has its own execution and approval path. |
| `qr-protocol` | 3,182 | Universal command protocol. `command_interface` has the adapter trait, `parse_universal_syntax`, an ETD and quantum-metrics calculator, and `AdapterRegistry`. `identity_protocol` has "I am this" identities, evolution, fork, merge, entanglement and networks. `unified_router` does alignment routing with boxed closure handlers. `unified_slash_command` has `ConsciousnessLevel` and `UnifiedAdapter`. | Real, in-process logic only. `unified_slash_command.rs:9` delegates `execute_alignment_command` to an external `AlignmentCommand` module that does not exist in the workspace. | None | **Port the concepts** into the Rattle kernel or the Elixir `continuum/` directory, not the code. Slash-command and consciousness-level routing is application semantics, and the closure-based registry does not cross a NIF boundary well. |
| `qr-command-runtime` | 4,166 | `claude_adapter`, `sdlc_types`, `team_protocols`, `enterprise_utils`, `warp_speed_commands`. | The Claude adapter does not call Anthropic: the Python bridge is a stub and reports `python_bridge: false` (`claude_adapter.rs:10-14`). `enterprise_utils.rs:9-19,184,537-586` has mock encryption and fixed-result SOX/PCI/GDPR validators. Notifications are mocks (`team_protocols.rs:10`). | None | **Leave out.** It is mock-heavy enterprise scaffolding and the Claude adapter is not functional. Cosmo's real agent logic is meant to come from oh-my-pi, prime-agent, hermes-agent and evot. |
| `qr-rainforest-core` | 916 | The Rainforest core (`ContextSeed` → `ContextSapling` → `MatureContext`) in `rainforest_core.rs`: mycorrhizal network, nutrients, photosynthesis, `grow_to_maturity`, `similarity`, a graph, and a seeded `Rng`. Also `demonstration_learning` (similarity, KMeans-style clustering, knowledge graph) and `python_bridge`. | The core and learning code are real. `python_bridge.rs` is an honest stub: every call returns `BridgeError::Unavailable` (lines 33-80). The digest at `rainforest_core.rs:10` is an FNV-style **non-cryptographic** stand-in, so do not use it for security. | None | **Best candidate to port.** It is the closest thing here to the "Quantum Rainforest Kernel". The Rattle kernel needs to be designed first, and the crate is small and pure enough to port. Drop `python_bridge`. Replace the digest with a real hash. |
| `qr-vector-store` | 973 + 540 tests | `VectorStoreManager`, a `VectorIndex` trait, `InMemoryIndex` (exact cosine), `Document`, `SearchResult`, `ConsciousnessLevel`, and `WARP_VECTOR_*` env constants (`lib.rs:39-44`). Its own tests directory has `integration_test.rs` and `vector_store_tests.rs`. | `lib.rs:9-16`: the FAISS bridge is not implemented. `initialize_store` checks that the files exist but does not parse the FAISS format. Embeddings are a hash-based placeholder (`lib.rs:22-25`). | None | **Leave out.** An exact in-memory index with fake embeddings is not production-grade. Cosmo should back this with its own store or a real crate such as `hnsw`. |
| `qr-web3-chains` | 1,621 | Ethereum and Polygon clients, `abi.rs`, an `RpcTransport` trait, `rpc_call`, and `ScriptedTransport`. | Request building and response parsing are real. The only transport is `UnavailableTransport` (`rpc.rs:45-52`), so no live RPC. | None (no HTTP client) | **Leave out** unless Cosmo needs chain access. If it does, treat this as a reference only. |
| `qr-defi` | 2,057 | `defi_protocols`, `gateway` (a `ChainGateway` trait), and `nft_manager`. | `gateway.rs:182-188` is an `UnavailableGateway` stub, and `gateway.rs:135` is a placeholder with fixed reserves. `nft_manager.rs:171-175` has a mock Pinata upload. | None | **Leave out.** It is stubs over stubs. |
| `qr-supercompute-r` | 1,664 | `dimensional_monitor`, `etd_validator` (Monte Carlo), `r_integration`, `web_interface`, `xml_transformer`, plus an `EtdModelTrainer` trait. | `r_integration.rs` is an honest stub (the R bridge is unavailable). `UnavailableMlTrainer` is a stub. `dimensional_monitor` uses simulated measurements. `xml_transformer.rs:173` uses a stand-in digest. | None | **Leave out**, apart from maybe the statistics helpers. |
| `qr-warp-revenue` | 1,500 | `production_revenue`, `quantum_etd`, `revenue_science`, `value_maximizer`, `warp_speed_revenue`. | Business-calculation logic, unverified. | None | **Leave out.** It is revenue modelling, not kernel or agent logic. |
| `qr-warp-terminal` | 1,352 | `terminal_mesh`, `dual_terminal_identity`, `pareto_lang_parser`, `warp_speed_terminal`. | `terminal_mesh.rs`: `MeshConfig::placeholder()` (line 51) and an in-memory transport, so no real socket. `warp_speed_terminal.rs:4,87`: GPU tokenisation is a stub, so `tokenize` is the CPU path. The parser is real. | None | **Leave out.** If Cosmo wants a Pareto-lang parser, port `pareto_lang_parser.rs` alone. |
| `qr-repo-tools` | 1,094 | Julia to Rust and "programmer" text-rewriting scripts: `fix_julia_syntax`, `update_readme`, `update_to_programmer`, `verify_*`, `textutil`. | Real and uses `std::fs`. Its tests use `std::process::id()` for temp dirs. | None | **Leave out.** These are one-off migration scripts, not runtime logic. |
| `qr-wasm-kernels` | 172 | Numeric kernels from `minimal_julia_wasm_test.jl`: `simple_math`, `pattern_recognition_kernel` (RMS), `consciousness_multiplier` (2.5^(level−1)), `fibonacci_iterative`, `vector_operations`. | Real but trivial. `fibonacci_iterative` overflows `i64` for n > 92 (`lib.rs:48`, unchecked add). | None | **Leave out.** Trivial, no dependencies, and it adds nothing. |

# Cross-cutting risks

- **Compile risk.** Very low. Edition 2021, serde-only, no `unsafe`, no build scripts and no proc-macros beyond serde derive. [INFERENCE] these should build on any recent toolchain, including the named rust 1.100. This is unconfirmed because nothing was compiled.
- **Missing reproducibility files.** There is no `Cargo.lock` and no pinned toolchain. Pin `serde` and `serde_json` in Cosmo's own lockfile if any crate is pulled in.
- **Licence.** AGPL-3.0 at the repo level. The crate manifests carry no `license` field. If Cosmo (a public GitHub repo, `swcstudiospace/Cosmo`) takes a path or git dependency on this code, the AGPL's network-use copyleft likely applies to the combined NIF. Settle the licence question with the owner before any `Cargo.toml` dependency, or port from scratch.
- **Not NIF-ready.**
  - Nothing here uses `rustler`.
  - The APIs are Rust-native: boxed closures, trait objects, `BTreeMap<String, serde_json::Value>`.
  - Crossing the NIF boundary would need a thin wrapper that exposes plain terms or JSON.
  - Anything that runs long (the Monte Carlo in `etd_validator`, KMeans, DFT) must go on dirty schedulers.
- **No CI coverage.** Nothing builds or tests these crates in CI, so their "tests exist" status is unverified.
- **Simulation and placeholder logic.** Several crates fake results: simulated measurements, placeholder scores, fixed-reserve gateways, mock compliance validators. Do not carry any of that into production without replacing it.

# Recommendation

1. Port `qr-rainforest-core` as the seed of the Cosmo kernel, with the real hash substituted and the Python bridge dropped.
2. Reuse or port `qr-etd-core` for the shared deterministic primitives (SHA-256, RNG, ETD).
3. Port `qr-template-engine`'s numeric modules selectively, and leave out `shell_runner`.
4. Treat `qr-protocol` as a concept source for the Rattle/continuum design, not as code to import.
5. Leave out the other crates: `qr-command-runtime`, `qr-vector-store`, `qr-web3-chains`, `qr-defi`, `qr-supercompute-r`, `qr-warp-revenue`, `qr-warp-terminal`, `qr-repo-tools`, `qr-wasm-kernels`.

# Not covered

- I read only the crate headers, `lib.rs` files, manifests, and targeted greps.
- I did not read the full bodies of the large modules (`enterprise_utils`, `warp_speed_commands`, `team_protocols`, `unified_router`, `identity_protocol`).
- Test counts were approximate from grep, which caps output at 10 matches per file when several files are searched.
- I did not inspect `110_REASSEMBLY/rust-engine` or the two `warp-server` crates, which are non-`qr-*` Rust.
- I did not check git history.Blocked: I could not submit the report through `yield`. The tool was withdrawn at the start of the session, and the only tools that still work are `grep` and `glob` with absolute paths (`report_issue` is also denied). The full report is in my previous message. Nothing was compiled or tested, and I could not run `wc`, cargo or git.

**What I found:** `crates/` holds 13 `qr-*` crates (about 23.7k src LOC, plus about 540 LOC of integration tests in `qr-vector-store`). The only third-party dependencies are `serde` and `serde_json`. There is no native code, no root `Cargo.toml`, no `Cargo.lock`, no pinned toolchain, and no `license` field in any crate manifest. The repo `LICENSE` is AGPL-3.0. Cosmo's public repo would likely be affected if it takes a dependency on this code.

**CI:** nothing builds or tests these crates. The only `cargo` command in `.github` is `README.md:410`, `cd rust-engine && cargo build --release`, which targets `110_REASSEMBLY/rust-engine`, not `crates/`. The only Rust CI steps are the Tauri toolchain setups in `ci-cd.yml:289` and `release.yml:153`.

**What is real versus stub:** the calculators, parsers and data types are real. The external boundaries are stubs behind traits, for example `UnavailableTransport`, `UnavailableGateway`, the Python and R bridges, and the vector store's fake FAISS index.

**Recommendation:**
- Port `qr-rainforest-core` (the closest thing here to the "Quantum Rainforest Kernel") into the kernel, after replacing its non-cryptographic digest.
- Reuse or port `qr-etd-core` for the shared SHA-256, RNG and ETD primitives.
- Port the pure numeric modules of `qr-template-engine` selectively. Leave out `shell_runner`, which runs `sh -c` on unsanitised input.
- Treat `qr-protocol` as a source of concepts, not code.
- Leave out the other nine crates.

I did not read the full bodies of the largest modules or the non-`qr-*` Rust under `110_REASSEMBLY` and `060_applications`.I could not submit this through `yield`. It was withdrawn at the start of the session, and every attempt to reach it returned `POLICY_DENIED`. The full report follows as plain text. I did not compile or test anything, and I could not run `wc`, cargo or git.

# Summary

- `crates/` holds 13 `qr-*` crates, about 23.7k src LOC plus about 540 LOC of integration tests in `qr-vector-store`. The workspace manifest is `crates/Cargo.toml`. There is no root `Cargo.toml`.
- The only third-party dependencies are `serde` and `serde_json`, plus path dependencies between the crates. There is no native code, no `unsafe`, no network and no GPU code.
- There is no `Cargo.lock`, no pinned toolchain, no `rust-version`, and no `license` field in any crate manifest.
- The repo `LICENSE` is AGPL-3.0. A path or git dependency from Cosmo (a public GitHub repo) would likely pull the combined NIF under it. Settle this with the owner before depending on the code.
- CI does not touch these crates. The only Rust steps in `.github` are the Tauri toolchain setups at `ci-cd.yml:289` and `release.yml:153`. The only cargo command is `README.md:410`, `cd rust-engine && cargo build --release`, which targets `110_REASSEMBLY/rust-engine`, not `crates/`.
- Real logic is calculators, parsers and data types. Every external boundary (HTTP, Python, R, chain gateway, vector index) is a trait with an `Unavailable*` or in-memory stub.
- The crates are plain Rust with no `rustler` and no Rattle code. APIs use boxed closures, trait objects and `serde_json::Value`, so they need a thin wrapper to cross the NIF boundary.
- Compile risk is very low: edition 2021, serde-only. [INFERENCE] they should build on rust 1.100, unverified.

# Per-crate findings

LOC are src only.

| Crate | LOC | Purpose and real vs stub | Verdict |
|---|---|---|---|
| `qr-etd-core` | 1,584 | Real, dependency-free ETD formula, calculator and foundation types, plus shared SHA-256 and RNG. The `lib.rs` tests check the worked examples 5595 / 29850 / 14955. | **Reuse or port.** Pure, deterministic, and the other crates build on it. |
| `qr-template-engine` | 3,464 | Fourteen field-dynamics modules, mostly real (KMeans and a DFT are implemented directly). `symbolic_residue_tracker.rs:3` is a true stub, `scoring_functions.rs:161-164` hard-codes placeholder scores, and `shell_runner.rs:215` runs `sh -c` with unsanitised substitution. | **Port selectively.** Take the numeric modules. Leave out `shell_runner` (injection risk). |
| `qr-protocol` | 3,182 | Universal command protocol, identity, router and slash commands. Real in-process logic. `unified_slash_command.rs:9` delegates to an `AlignmentCommand` module that does not exist in the workspace. | **Concepts only.** Take the ideas for the Rattle kernel or the Elixir `continuum/` directory, not the code. |
| `qr-command-runtime` | 4,166 | SDLC and Claude adapter. The Claude adapter does not call Anthropic (Python bridge stubbed, `claude_adapter.rs:10-14`). `enterprise_utils.rs:184,537-586` has mock encryption and fixed-result SOX/PCI/GDPR validators. | **Leave out.** Mock-heavy scaffolding. |
| `qr-rainforest-core` | 916 | The Rainforest core (seed, sapling, mature context, mycorrhizal network), demonstration learning, and a Python bridge that always returns `BridgeError::Unavailable`. The digest at `rainforest_core.rs:10` is a non-cryptographic FNV-style stand-in. | **Best candidate to port.** It is the closest thing here to the Quantum Rainforest Kernel. Drop the Python bridge and replace the digest with a real hash. |
| `qr-vector-store` | 973 + 540 tests | Exact in-memory cosine index. The FAISS bridge is not implemented and embeddings are a hash placeholder (`lib.rs:9-25`). | **Leave out.** |
| `qr-web3-chains` | 1,621 | Real request building and parsing, but the only transport is `UnavailableTransport` (`rpc.rs:45-52`), so no live RPC. | **Leave out.** Reference only if Cosmo needs chain access. |
| `qr-defi` | 2,057 | DeFi and NFT logic over `UnavailableGateway`, a placeholder with fixed reserves, and a mock Pinata upload. | **Leave out.** Stubs over stubs. |
| `qr-supercompute-r` | 1,664 | ETD Monte Carlo validator, simulated dimensional monitor, a stubbed R bridge and ML trainer. | **Leave out.** |
| `qr-warp-revenue` | 1,500 | Revenue modelling, unverified. | **Leave out.** Not kernel or agent logic. |
| `qr-warp-terminal` | 1,352 | A real Pareto-lang parser. The mesh uses placeholder config and an in-memory transport, and GPU tokenisation is a stub. | **Leave out**, or port only `pareto_lang_parser.rs`. |
| `qr-repo-tools` | 1,094 | One-off migration scripts that use `std::fs`. | **Leave out.** |
| `qr-wasm-kernels` | 172 | Trivial numeric kernels. `fibonacci_iterative` overflows `i64` for n > 92 (`lib.rs:46-52`, unchecked add). | **Leave out.** |

# Dependency graph

All edges are path dependencies. `qr-command-runtime` does not depend on `qr-warp-terminal`, so its `UnavailableWarpBackends` stub (`warp_speed_commands.rs:169-178`) is stale.

- `qr-etd-core` has no dependencies.
- `qr-template-engine` has only serde and serde_json.
- `qr-web3-chains`, `qr-vector-store`, `qr-repo-tools` and `qr-wasm-kernels` have no workspace dependencies.
- `qr-protocol` → etd-core, template-engine.
- `qr-command-runtime` → etd-core, protocol.
- `qr-defi` → web3-chains.
- `qr-rainforest-core` → template-engine, web3-chains.
- `qr-supercompute-r` → etd-core.
- `qr-warp-revenue` → etd-core.
- `qr-warp-terminal` → protocol, warp-revenue.

# Recommendation

1. Port `qr-rainforest-core` as the seed of the Cosmo kernel.
2. Reuse or port `qr-etd-core` for the shared SHA-256, RNG and ETD primitives.
3. Port the numeric modules of `qr-template-engine` selectively, without `shell_runner`.
4. Treat `qr-protocol` as concepts for the Rattle or continuum design.
5. Leave out the other nine crates.

Long-running code such as the Monte Carlo, KMeans and the DFT would need dirty schedulers if it ever sat behind a NIF.

# Not covered

- I did not read the full bodies of the largest modules (`enterprise_utils`, `warp_speed_commands`, `team_protocols`, `unified_router`, `identity_protocol`).
- Test counts were approximate from grep, which caps output at 10 matches per file when several files are searched.
- I did not inspect `110_REASSEMBLY/rust-engine` or the `warp-server` crates, which are non-`qr-*` Rust.
- I did not check git history.
