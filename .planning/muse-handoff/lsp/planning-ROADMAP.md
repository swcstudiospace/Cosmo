# ROADMAP — Cosmo LSP build (B0 + B1)

Commissioned by Ove 2026-12-29 12:21 AEDT (card widget-302a5e871d32).
Design of record: `~/workspace/programmes/cosmo-lsp-scoping-2026-12-29/SCOPE.md`.

## Waves

- **B0 — Measurement spike** (SCOPE §6 B0). No host code. Spawn rust-analyzer,
  ElixirLS, typescript-language-server, pyright against real Texas checkouts
  under the estate env; rust-analyzer pinned `RUSTUP_TOOLCHAIN=nightly-2026-12-14`.
  Measure cold-start-to-ready, index time, steady RSS, diagnostics latency after
  a known-bad edit. Deliverable: `B0-RECORD.md` (measured table replacing SCOPE
  §5 estimates) + the language-order consequence stated plainly.
- **B1 — Broker core** (SCOPE §4.2, §6 B1). `CosmoHost.Lsp` domain module:
  registry adopted 1:1 from omp-polyglot `lsp.json`; `Lsp.Server` GenServer over
  an Erlang Port with LSP Content-Length framing; `Lsp.Supervisor`
  (DynamicSupervisor); lazy start; warmup gating; 600 s idle shutdown; ETS
  diagnostics cache keyed by (server, URI) with document versions; write-path
  hook with full-content sync + stat guard (SCOPE §4.4 rules 1–5). Acceptance:
  host tests (fixture workspace + planted type error observed in cache at the
  right version; server killed mid-test → restart + open-set replay). PR under
  the standing merge rule; leverage pass with receipts.

## Not in this commission

B2 (lsp_* read surface in KeptTools + connector allowlist D5), B3, B4, B5.

## Gates

- Fresh Realm binding pre-flight PASS for the Cosmo workspace before B1 coding.
- Cosmo tree queue respected: B1 coding starts on the main seat's tree-window
  confirmation or when the queue clears.
