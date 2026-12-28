# Phase 220 — Verified evidence core

Shipped in PR #328 (merge `345961b1`).

- `kernel/core/evidence`: lowercase-hex decode, SHA-256, byte equality, the delivery relation and
  strict JSON member lookup and unescaping, with proofs; `kernel/core/verify_port` frames it.
- Rust twin: `cosmo_host/native/cosmo_kernel/src/verify/`, binary `cosmo_verify_port`.
- Evidence: proofs build (`bazel build //...`), `toolchain/test.sh`, `kernel/conformance/verify.jsonl`
  on both ports (CI `kernel conformance`).
