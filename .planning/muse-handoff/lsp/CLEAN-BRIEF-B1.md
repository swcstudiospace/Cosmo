# LSP B1 — clean build brief

## Lane facts

- Repo: swcstudiospace/Cosmo. Work happens in the clone at `/data/administrator/scratch/cosmo-lsp-b1/Cosmo`, branch `feat/cosmo-lsp-b1-broker`, created from origin/main @ `101bb8bdc7072db76af7399890d463ec245c59db`, tree clean at creation. Nothing inside the clone has been run, built, tested or edited yet.
- Canonical folder `/home/administrator/src/repos/Cosmo` is read-only for this lane until the reconcile step at the end.
- Realm: run the binding probe for the Cosmo workspace and file a fresh receipt before coding (a PASS never carries forward). An earlier receipt for this lane sits at `~/workspace/programmes/sota-realm-bound/evidence/Cosmo-binding-receipt-2026-12-29-lsp-b1-delta.json`.
- Scratch shells on Texas need `export PATH="$HOME/.cargo/bin:$PATH"`.

## Build spec — broker core (CosmoHost.Lsp)

- One GenServer per (workspace, server) pair, running the language server over an Erlang Port, under a DynamicSupervisor.
- Content-Length framing for the LSP wire protocol.
- Server registry adopted 1:1 from omp-polyglot (server ids, commands, language mapping). The 9 servers: typescript-language-server, pyright, rust-analyzer, ElixirLS, ELP, rattle-lsp, antt, intelephense, csharp-ls. csharp-ls is missing on Texas — its row stays adopted but disabled. PHP/C# rows adopted but disabled in v1.
- Lazy start on first request for a (workspace, server) pair. Warmup gating: requests during server warmup return a structured `warming_up` result, never a hang or a crash.
- Idle timeout 600s per server process.
- ETS diagnostics cache keyed by (server, URI, version).
- Crash handling: a dead server restarts and the broker replays the open-document set to it.
- The broker MUST answer server→client requests from the language server (workspace/configuration and similar). A broker that only forwards client→server traffic hangs pyright-class servers — this is the known trap the design closes.
- Write path: full-content didOpen/didChange hook with monotonic document versions, a stat-guard resync, and ~250ms debounce.
- rust-analyzer must be pinned with `RUSTUP_TOOLCHAIN=nightly-2026-12-14` (the component exists in exactly one of the seven Texas toolchains).

## Tool surface (v1)

- `lsp_diagnostics`, `lsp_definition`, `lsp_references`, `lsp_hover`, `lsp_symbols`, `lsp_status`.
- `lsp_rename` returns the WorkspaceEdit unapplied; it is approval-gated and out of B1 scope unless the design record says otherwise.
- No `lsp_format`, no completion in v1.
- Language order for B1 on the B0 measurement evidence: Rust → TypeScript → Python. Elixir is a later wave.
- LSP results are advisory only — never landing evidence, never a substitute for the gates.

## Acceptance

- Host tests prove: a planted Rust type error is observed in the diagnostics cache at the correct document version.
- Host tests prove: the server process killed mid-test restarts and the open set replays (diagnostics recover).
- T3/T6 live receipts are quoted in the PR body.

## Landing sequence

1. Fresh Realm PASS for the Cosmo workspace.
2. Build and test in the clone per the spec above.
3. Leverage pass: `qua_gates_run` plus task-relevant roster calls through the Cosmo connector helper; attach the receipts to the result.
4. PR under the gate law: review continuum runs, findings return to the originating session, final score recorded on the PR as achieved, merge on all-green CI.
5. Reconcile the canonical folder: fetch, bring `/home/administrator/src/repos/Cosmo` to the merged main, HEAD verified == origin/main, tree state accounted for, reconciliation recorded in the programme record. First-merged-first among the parallel lanes; if the tree is held at merge time, record the reconcile as owed and execute it when the tree frees. Disposition the clone afterwards.
6. Write-backs: B1-RECORD.md completion section, programme state file, `.planning/STATE.md`, Space task 148 logupdate, Plane COSMO-185 moved only when the build has landed, tracked B1 item ticked only after the reconcile.
