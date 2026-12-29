# B0 RECORD — LSP measurement spike (measured 2026-12-29, Texas)

Executor: B0 subagent, 2026-12-29 ~12:26–13:01 AEDT. Method: a small Python
LSP client (`hidden_files/lsp_client.py`, copy on Texas at
`/data/administrator/lsp-b0/lsp_client.py`) driving each server over stdio
under the estate env (`source /data/dev/env.sh`), raw outputs
`/data/administrator/lsp-b0/out-*.json`. Bad edits were sent as in-memory
`didOpen` content (disk untouched) except the second ElixirLS compiler test,
which planted the edit on disk **inside the scratch copy only**.

**Load context (applies to every number below):** Texas load average was
**168–252 on 48 cores** (≈4–5× oversubscribed) at the start of every run —
recorded per server in the table. Load never dropped materially during the
spike, so no idle-host re-measure was possible. Treat all times as
load-crushed upper bounds, not idle-host figures.

## Measured table (replaces SCOPE §5 estimates)

| Server (version resolved) | Surface | Load at start | Cold start → initialize | Index time (ready − initialize) | Total spawn → ready | Steady RSS (server tree) | Diagnostics latency (known-bad edit) |
|---|---|---|---|---|---|---|---|
| rust-analyzer **1.102.0-nightly (a27f10b 2026-12-13)**, spawned with `RUSTUP_TOOLCHAIN=nightly-2026-12-14` | Scratch copy of release-checkout `cosmo_host/native/cosmo_kernel` at `/data/administrator/lsp-b0/rust-cosmo_kernel` | 200.15 / 230.10 / 236.28 | **0.31 s** | **27.8 s** | **28.1 s** | **974 MB** (977 MB final) | Warm rerun: **0.08 s** (E0308 "expected i32, found &'static str"). Cold run: the E0308 diagnostic *was* published within the 180 s window but exact latency was not captured (see method note) |
| ElixirLS **0.31.1** | Scratch copy of release-checkout `cosmo_host` at `/data/administrator/lsp-b0/elixir-cosmo_host`, plus `deps/` copied read-only from the canonical checkout (release checkout has no `deps/`; `mix.exs`/`mix.lock` verified identical) | 226.15 / 213.17 / 222.15 (first run); 233.13 and 207.15 for later runs | **11.6–19.0 s** across 4 runs | **Not measurable — no readiness signal exists** (see below). Nominal progress-quiet figure 20.1 s is a client grace floor, not build completion | Nominal 31.6–39.1 s (grace-bound, **not** build-complete) | **296–332 MB** with deps + build server (129 MB in the earlier no-deps parse-only run) | Parse/syntax error (TokenMissingError): **0.65 s**. **Compiler-grade diagnostic (undefined function): never delivered** — none within 300 s of `didOpen` after a 300 s build wait (build still growing: 52 beams at ~40 s → 1,134 beams at ~640 s in `.elixir_ls/build`), and none within 420 s of `didOpen` in a second run with the bad edit planted on disk in the scratch copy and a warm build cache (session ~8.7 min, no `publishDiagnostics` for the file at all) |
| typescript-language-server **6.1.0** (workspace TypeScript 5.7.3) | `~/src/repos/desklanes` in place (41 TS files, tsconfig at root, `typescript` installed in its `node_modules`); bad edit in-memory only, no disk writes | 168.22 / 197.42 / 221.65 | **0.47 s** | **20.0 s** (grace-bound — see method) | **20.5 s** | **372 MB** at nominal ready; **747 MB** after the first file open forced tsserver's real project load | **25.1 s** (`Type 'string' is not assignable to type 'number'`, TS2322) — includes first-open project load, under load ~170–220 |
| pyright **1.1.414** (`pyright-langserver --stdio`) | Scratch copy of `~/src/repos/code-actions` at `/data/administrator/lsp-b0/py-code-actions` (`.git`/`.gsd` excluded) | 171.58 / 193.33 / 218.85 (first run); 252.14 / 216.00 / 223.32 (successful rerun) | **0.84 s** (2.00 s on rerun) | **20.1 s** (grace-bound — see method) | **20.9 s** (22.1 s on rerun) | **78–92 MB** settled; **225 MB** after diagnostics run | **6.75 s** (`reportAssignmentType`: `"Literal['hello']" is not assignable to "int"`) at load ~252 |

Estimate-vs-measured vs SCOPE §5: rust-analyzer landed inside its estimate
band (30 s–3 min cold, 1–4 GB — measured 28.1 s / ~1.0 GB, under heavy load).
TypeScript and pyright "index" figures are at/above the top of their estimate
bands only because of the grace-floor artefact described below. ElixirLS blew
through its estimate band where it matters: §5 guessed 60 s–3 min+ to ready;
compiler-grade readiness on cosmo_host was **not achieved at all within
~10 minutes** under estate load.

## Per-server method, readiness criterion, surface notes

**Common method.** Spawn under estate env → `initialize` (workspace root =
surface) → readiness wait → RSS from `/proc` summed over the server process
tree after a 2 s settle → `didOpen` with a planted type/compile error →
time to the `publishDiagnostics` containing that error → `shutdown`/`exit`.
Every server shut down cleanly (`rc=0`); a final `ps` sweep showed no stray
rust-analyzer / elixir-ls / typescript-language-server / pyright processes.
No tracked files were modified anywhere: canonical `~/src/repos/Cosmo` was
only read (its `cosmo_host` git status is clean); the release checkout was
only copied from (its pre-existing `kernel/core/*.rt` modifications are not
from this spike — no server ever ran with the release checkout as root);
desklanes / omp-polyglot were never written to by the client.

**Readiness criteria — and their limits (important).** rust-analyzer was the
only server that emitted real indexing signals: readiness = `$ /progress`
activity seen, then no active progress for 4 s (its
`experimental/serverStatus` quiescent notification never fired before the
progress criterion). **ElixirLS, typescript-language-server and pyright
emitted no `$/progress` and no quiescent signal at all** in these runs, so
their "ready" is my client's fallback: 20 s post-initialize grace + 4–6 s of
quiet. Their index/total figures are therefore **floors set by the client,
not server-reported completion** — proven by two facts: tsserver's RSS
nearly doubled (372 → 747 MB) when the first file open forced its real
project load *after* "ready", and ElixirLS's build output was still growing
long after its nominal ready point. A broker must not treat
initialize-response + quiet as "indexed" for these three servers.

**rust-analyzer.** Toolchain trap confirmed and handled exactly as SCOPE §3
says: spawned with `RUSTUP_TOOLCHAIN=nightly-2026-12-14`, the serverInfo in
the initialize response resolved to `1.102.0-nightly (a27f10b 2026-12-13)`.
Warm rerun (cargo caches warm in the scratch copy): initialize 0.11 s,
ready 18.3 s, diagnostics 0.08 s, RSS 963 MB. Method note on the cold run:
my expected-substring was "mismatched types" but rust-analyzer's actual
E0308 wording is "expected i32, found &'static str", so the cold diagnostic
latency was not timed even though the diagnostic arrived; the 0.08 s figure
is the warm rerun with the corrected matcher. RSS ~1 GB for one small crate
(cosmo_kernel) is the real steady cost to budget.

**ElixirLS.** Four sessions run. (1) No-deps scratch: initialize 11.6 s,
RSS 129 MB, parse diagnostics work. (2) With `deps/` present: initialize
19.0 s, RSS 296 MB, a second BEAM (build server) present, syntax-error
diagnostic in 0.65 s — but `.elixir_ls/build` held only 52 beams when shut
down: the project build had barely started. (3) Build-focused run: 300 s
post-ready wait, then an in-memory undefined-function `didOpen` — no
matching diagnostic in 300 s; build output reached 1,134 beams / 23 MB by
shutdown (~640 s of server life) and was still growing. (4) Disk-planted
run (bad edit written into the scratch copy's
`lib/cosmo_host/application.ex`, warm `.elixir_ls` cache, 60 s wait +
420 s diagnostic window): **no `publishDiagnostics` for the file at all**.
Whether the blocker is build duration under load, rustler/NIF deps in the
build, or a build-diagnostics trigger this client didn't perform (e.g.
`didSave`), the measured fact stands: **compiler-grade ElixirLS diagnostics
on cosmo_host were not obtained in ~19 cumulative minutes of server time**,
while parse-level diagnostics are instant and RSS is modest.

**typescript-language-server.** First attempt against
`~/src/repos/omp-polyglot` **failed at initialize**:
`Could not find a valid TypeScript installation` — that workspace has no
`typescript` dependency installed (Bun-types project), so the registry's
TS row silently has no service there; recorded as a registry caveat, not a
server failure. Re-measured against desklanes (typescript 5.7.3 installed):
fast initialize, diagnostics correct, but the 25.1 s diagnostic latency
includes tsserver's first-open project load and the RSS doubling shows the
real steady state is ~747 MB for this small (41-file) project, not 372 MB.

**pyright.** First run produced no diagnostics at all — a bug in *my
client* (it never answered the server's `workspace/configuration`
request); fixed and rerun successfully. Disclosed because the same trap
applies to the broker: pyright blocks analysis on client-configuration
answers. After the fix it was the best-behaved lightweight server: ~90 MB
settled, 225 MB working, correct diagnostic in 6.75 s at the worst load
of the day (252).

## LANGUAGE-ORDER CONSEQUENCE (finding, stated plainly)

**ElixirLS-on-cosmo_host measures as the weak leg — not RSS (fine at
~0.3 GB) and not parse diagnostics (0.65 s), but readiness and
compiler-grade diagnostics: it exposes no readiness signal, its project
build was still incomplete after >10 minutes under current Texas load,
and a planted undefined-function error produced no diagnostic in two
separate attempts totalling ~19 minutes of server time.** Shipping the
D1 order (Rust + Elixir first) would put the broker's first Elixir
diagnostics feature on a server whose core promise — "what are this
file's compile errors now?" — B0 could not demonstrate once on the host's
own codebase.

**Recommended reordered sequence for B1+:**
1. **Rust first** — the only fully proven pairing: real progress
   signalling, 28.1 s cold ready and 0.08 s warm diagnostics under load
   ~200, ~1 GB RSS budgeted per workspace.
2. **TypeScript second** (promoted from the second pair) — proven
   end-to-end (25.1 s first diagnostic including project load); broker
   must treat first-open, not initialize, as its load event.
3. **Python (pyright) alongside / third** — cheapest and well-behaved
   (6.75 s diagnostics, ~0.2 GB); no reason to wait for a later wave
   beyond B1 scope discipline.
4. **Elixir demoted to a later wave, not dropped** — gated on a dedicated
   ElixirLS investigation B0 did not have the runway for: whether a
   pre-warmed `.elixir_ls` build, `didSave`-triggered build diagnostics,
   or different build settings (e.g. excluding rustler NIF deps) make
   compiler diagnostics land in bounded time on cosmo_host, measured on
   a less-loaded Texas or with a longer build window. Until that lands,
   Elixir support in the broker should be scoped to what B0 proved:
   parse-level diagnostics and navigation on an already-built tree —
   never sold as compile-grade.

Caveat on all four: every measurement was taken at load 168–252 / 48
cores. On an idle Texas these numbers would very likely improve
substantially; if a future run catches load < ~50, re-measuring the
ElixirLS build-completion time is the single most valuable B0 follow-up.
