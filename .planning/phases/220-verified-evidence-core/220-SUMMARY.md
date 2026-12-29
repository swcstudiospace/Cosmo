# Phase 220 — Verified evidence core

Shipped in PR #328 (merge `345961b1`).

- `kernel/core/evidence`: lowercase-hex decode, SHA-256, byte equality, the delivery relation and
  strict JSON member lookup and unescaping, with proofs; `kernel/core/verify_port` frames it.
- Rust twin: `cosmo_host/native/cosmo_kernel/src/verify/`, binary `cosmo_verify_port`.
- Evidence: proofs build (`bazel build //...`), `toolchain/test.sh`, `kernel/conformance/verify.jsonl`
  on both ports (CI `kernel conformance`).

## Phase 227 dispositions (2026-12-28)

Against `main` `62fb624c`; full census: `.planning/phases/227-code-quality-census/227-SUMMARY.md`.

- CQ227-48 v25: not deployed: **fixed** — live release d2747e4d7b05 contains 345961b1 and ships `cosmo_verify_port`.
- CQ227-49 v25: `content` bytes equal to the unescaped JSON member, and SHA-256 vs its standard, not proved: **refused** — accepted limit; both are tested.
