# SCOPE — LSP for Cosmo

Commissioned by Ove 2026-12-29 11:39 AEDT. Scoping only — no build, no coding.
All Texas facts verified first-hand 2026-12-29 via `~/workspace/vps-ssh/texas-ssh.sh`
(read-only). Estimates are labelled as estimates; nothing below presents a
planning figure as a measurement.

## Owner's lean (recorded)

Ove, 2026-12-29 11:41 AEDT: *"maybe we'd benefit from the real LSP's built
into our Cosmo."* The native route — real language servers brokered inside
Cosmo's host — is therefore the primary design in this scope (§4). The
omp-polyglot route (§2) is developed as the comparison he asked for. The
recommendation (§7) weighs both against the lean and says plainly where the
evidence points.

---

## 1. The pattern that exists: LSP in Omp

Two distinct pieces, often conflated. Separating them is the single most
important fact in this scope.

### 1a. Omp core has a native LSP client

The `omp` binary (`/home/administrator/.local/bin/omp`, Bun-compiled ELF, not
stripped) contains a complete LSP client. Evidence from its string table:

- Config keys: `lsp.enabled`, `lsp.diagnosticsOnEdit`,
  `lsp.diagnosticsOnWrite`, `lsp.diagnosticsDeduplicate`,
  `lsp.formatOnWrite`.
- Client-pool behaviour: `lsp acquire: client disconnected`, `lspBatchId`,
  `lspFlush` — clients are acquired from a pool per workspace and flushed /
  released, not spawned per query.
- Protocol surface actually implemented: `textDocument/didOpen`,
  `didChange`, `didSave`, `didClose`, `publishDiagnostics`, `hover`,
  `definition`, `typeDefinition`, `declaration`, `implementation`,
  `references`, `documentSymbol`, `codeAction`, `formatting`, `rename`,
  `diagnostic` (pull diagnostics).
- Agent-facing action vocabulary (string counts in the binary):
  `diagnostics` (16), `hover` (25), `rename` (31), `references` (13),
  `implementation` (11), `definition` (5), `code_actions` (4),
  `formatting` (5), `symbols` (6), `type_definition` (3),
  `declaration` (3).
- Its config file is `~/.omp/agent/lsp.json`, verified first-hand:
  `{"servers": {}, "idleTimeoutMs": 600000}` — Omp core ships **no** server
  definitions of its own; servers idle out after 600 s (10 min).

So the working LSP experience in Omp — diagnostics on edit/write, hover,
definition, references, rename — is **Omp core's** client, with a 600 s idle
timeout and diagnostics refreshed on edit and on write.

### 1b. omp-polyglot supplies the server registry (and runners)

The plugin is a *declaration*, not the client. Full treatment in §2. Its
`lsp.json` is what Omp core loads to learn which servers exist (plugin
README: "OMP loads `lsp.json` plus the `omp.extensions` module").

**Design consequence:** the estate already has a proven behavioural spec for
an agent-facing LSP client (Omp core's), and a proven server registry
(polyglot's). Cosmo's native broker should mirror the behaviour and adopt
the registry — it needs to invent neither.

---

## 2. THE POLYGLOT ROUTE

### 2.1 Where it lives and what it is

Hunted across Texas; found in three places:

| Location | What it is |
|---|---|
| `~/src/repos/omp-polyglot/` | Canonical source repo (part of the `swcstudiospace/repos` monorepo remote). Latest commit `5b29c2ba` "feat(omp): add omp-polyglot language servers…". |
| `~/.omp/plugins/cache/plugins/polyglot___omp-polyglot___1.1.0/` | Installed copy, registered in `~/.omp/plugins/installed_plugins.json` as `omp-polyglot@polyglot`, scope `user`, version **1.1.0**, installed 2026-12-25T00:17:55Z; also in `omp-plugins.lock.json`. |
| `~/.omp/plugins/cache/plugins/polyglot___omp-polyglot___1.1.0/{lsp.json,.lsp.json}` | The server registry (`.lsp.json` is the Grok Build variant, generated from `lsp.json` by `bun run lsp:grok`, adding `extensionToLanguage`). |

It is **an Omp extension/plugin**: a TypeScript module
(`src/index.ts`, 169 lines) written against the pi-coding-agent
`ExtensionAPI`, plus data files. It is **not** bundled with the omp binary,
**not** an MCP server, and **not** a standalone daemon. Licence: MIT
(`plugin.json`).

What the plugin module itself does (read first-hand, `src/index.ts`):

- Registers exactly **one** agent tool: `run_code` — one-shot snippet/file
  runners for TypeScript, Python, Rust, Elixir, PHP, C# (`src/runners.ts`,
  411 lines). This is a *runner*, not an LSP feature.
- On `session_start`, reports how many of the 9 configured servers resolve
  on PATH (fail-open; missing servers simply stay disabled).
- Registers one command, `/polyglot-lsp`, printing server/runtime PATH
  status.
- Ships one real language server of its own: `src/rattle-lsp.ts`
  (537 lines) — a from-scratch LSP server for Rattle (`.rt`) reporting
  front-end and borrow errors only, not proof obligations (README).

The 9 servers it declares (`lsp.json`, identical in both copies):

| # | Server | Command | Files | Root markers | Warmup |
|---|---|---|---|---|---|
| 1 | typescript-language-server | `typescript-language-server --stdio` | .ts .tsx .js .jsx .mjs .cjs | package.json, tsconfig.json, … | — |
| 2 | pyright | `pyright-langserver --stdio` | .py .pyi | pyproject.toml, setup.py, … | — |
| 3 | rust-analyzer | `rust-analyzer` | .rs | Cargo.toml, … | — |
| 4 | ElixirLS | `elixir-ls` | .ex .exs .heex .eex | mix.exs, mix.lock | **60000 ms** |
| 5 | ELP (Erlang) | `elp server` | .erl .hrl | rebar.config, .elp.toml, … | 30000 ms |
| 6 | rattle-lsp | `rattle-lsp` | .rt | MODULE.bazel, BUILD.bazel, … | — |
| 7 | antt | `antt lsp --stdio` | .antt | antt-project.json, … | — |
| 8 | intelephense (PHP) | `intelephense --stdio` | .php | composer.json, … | — |
| 9 | csharp-ls | `csharp-ls` | .cs | *.sln, *.csproj, … | — |

The warmup figures are estate-tuned knowledge worth adopting as-is:
ElixirLS gets 60 s, ELP 30 s, everything else defaults.

### 2.2 What surface it exposes

**Omp-internal only.** The plugin's addressable surfaces are:

- the `ExtensionAPI` inside Omp's process (`registerTool`, `pi.on`,
  `registerCommand`) — callable only by code loaded into Omp;
- the registry *files* (`lsp.json` / `.lsp.json`) — data, read by whatever
  host loads them (Omp core; Grok Build);
- the servers it names are ordinary stdio JSON-RPC processes — but they are
  spawned and owned by Omp core's client, inside Omp's session, tracking
  Omp's buffers.

There is **no MCP endpoint, no socket, no stdio service, no HTTP API** by
which anything outside Omp's process can ask the plugin (or Omp's client)
a question. The LSP sessions are bound to Omp's own editing session: their
document state is Omp's view of the files, their lifecycle is Omp's
acquire/idle pool.

### 2.3 Can Cosmo consume it through the Harness / Session Provider bridge?

The architecture as it stands, from the host's own code
(`cosmo_host/lib/cosmo_host/session_provider.ex`, moduledoc, verified
first-hand):

> "Muse is the session underneath. This module holds **no** model
> provider: no provider API credentials, no host CLI, no local model
> server. It asks for an agent turn through the estate's existing session
> surface — the KanbanOS bridge (`POST /dispatch`, provider
> `muse-session-provider`, async store-and-forward) — and polls the same
> surface until the dispatch completes."

And the standing rule (MEMORY.md, Session Provider architecture, Ove
2026-12-22): Muse provides the session underneath; Cosmo and KanbanOS own
their tools/skills; agents exchange tool calls through the bridge — **the
bridge connects a frontend, it does not do the work; no fallback across
tool surfaces.**

Applied to the polyglot route, three independent reasons close it:

1. **There is nothing to connect to.** The bridge carries *agent-turn
   dispatches* (store-and-forward work orders). Omp's LSP client exposes
   no dispatch-addressable endpoint; a bridge can only deliver a prompt
   to an Omp session and receive its reply. "Consume the plugin via the
   Harness" would in practice mean *asking an Omp session to do Cosmo's
   code intelligence for it* — the bridge doing the work by proxy, which
   the rule forbids in terms.
2. **Wrong direction of ownership.** Cosmo's served tools are Cosmo's own,
   run by Cosmo's host on its own resources (Provider-in-Reverse: the
   host holds no model-provider wires; Muse is the session provider).
   An `lsp_*` tool whose answer depends on a second agent runtime's
   in-process state is a fallback across tool surfaces — also forbidden
   in terms.
3. **Wrong state even if it worked.** LSP answers are only valid against
   the document versions the server has been fed. Omp's servers track
   Omp's buffers. Cosmo's edits would be invisible to them (and vice
   versa), so diagnostics/references could be silently stale — worse
   than absent, because they would arrive looking authoritative.

### 2.4 Verdicts per route

| Route | Verdict | Evidence |
|---|---|---|
| Consume omp-polyglot as-is via a connector / the Harness | **No — not connectable.** | §2.2 (no external surface exists), §2.3 (bridge carries dispatches, not tool surfaces; standing rule forbids the proxy pattern). Building a socket/MCP shim *inside Omp* to expose its client would be new work in Omp, not a connection — and would still fail reason 3. |
| Adopt its server definitions/config into a Cosmo-native broker | **Yes — recommended.** | `lsp.json` is plain JSON data (command, args, fileTypes, rootMarkers, warmupTimeoutMs), MIT-licensed, and 7 of its 9 servers are fully installed on Texas, with rust-analyzer available inside one pinned toolchain (§3). The registry ports 1:1 into broker config; the estate-tuned warmups (ElixirLS 60 s, ELP 30 s) come with it. Nothing is curated from scratch. |
| Treat the plugin itself as Cosmo's LSP layer | **No.** | It contains no client at all — the client is Omp core's (§1a). There is nothing to reuse except the registry and the bundled `rattle-lsp` server binary, both covered by the adoption route. |

---

## 3. The servers

Verified live on Texas 2026-12-29. **Critical operational fact:** on a bare
SSH PATH *none* of the 9 resolve. Under the estate environment
(`/data/dev/env.sh`, which prepends `/data/dev/bin`,
`/data/dev/npm-global/bin`, `$CARGO_HOME/bin`, `/data/dev/rattle/bin`, …),
**7 of 9 are fully present, 1 (rust-analyzer) is present only inside a
non-default toolchain, and 1 (csharp-ls) is missing**:

| Language | Server | On Texas | Licence / maturity | Known weaknesses |
|---|---|---|---|---|
| Rust | rust-analyzer | ⚠️ **Shim only on the default toolchain** — `/data/dev/cargo/bin/rust-analyzer` is a rustup proxy symlink; the component is installed in exactly **one of seven** Texas toolchains (`nightly-2026-12-14`). Spawned naively it fails: "Unknown binary 'rust-analyzer' in official toolchain 'stable-…'". | Apache-2.0/MIT; the official Rust project server; very mature | Cold index of a large workspace is the slowest of the four majors; memory-hungry (see §5). And the Texas arrangement adds a sharper skew: the broker must pin the spawn to the toolchain that actually carries the component (`RUSTUP_TOOLCHAIN=nightly-2026-12-14`) or the estate installs the component per-repo-toolchain — a naive broker has *zero* Rust service while believing it has one. |
| Elixir | ElixirLS | ✅ `/data/dev/bin/elixir-ls` (install tree `/data/dev/elixir-ls/`) | Apache-2.0; the community standard server | The weak leg, as expected: it *compiles the project* to build its index — slow cold start (hence polyglot's 60 s warmup), diagnostics can lag or go stale on large umbrella apps, HEEx/template support is the least complete part. Cosmo's own host is the biggest Elixir codebase it would serve — budget for this. |
| TypeScript | typescript-language-server | ✅ `/data/dev/npm-global/bin/` | MIT; mature wrapper over tsserver | tsserver memory on large monorepos; answers only as good as the repo's tsconfig. |
| Python | pyright | ✅ `/data/dev/npm-global/bin/pyright-langserver` | MIT (Microsoft); mature, fast | Type-checking strictness is config-dependent; it is a checker, not a runtime — import resolution follows its own config, not the venv's, unless pointed at it. |
| Erlang | ELP | ✅ `/data/dev/bin/elp`, version `1.1.0+build-2026-12-14` | Meta's Erlang Language Platform, open source; young but production-used at Meta scale | Smaller ecosystem; included because the estate is OTP — it serves `.erl` in deps and tooling. |
| Rattle | rattle-lsp | ✅ `/data/dev/bin/rattle-lsp` (also shipped in the plugin) | Estate's own (Rattle toolchain) | Front-end and borrow errors only — no proof obligations (plugin README). That is fine: proofs stay with the kernel gates. |
| Antt | antt | ✅ `/data/dev/rattle/bin/antt` | Estate's own toolchain | Estate-internal maturity; same adoption cost as rattle-lsp (zero — it's a config row). |
| PHP | intelephense | ✅ `/data/dev/npm-global/bin/intelephense` | **Proprietary freemium** — full features need a paid licence key | Licence decision if PHP ever matters; not in the first-four languages. |
| C# | csharp-ls | ❌ **MISSING** on Texas | MIT | Absent — adopting the registry row is free, but the server needs installing before the row can fire. Not in the first-four languages. |

Server versions pinned in a follow-up probe (2026-12-29, later the same
morning; an earlier probe hung on a server that waits on stdin — itself
a small lesson: these are stdio daemons, not CLIs): **ELP
1.1.0+build-2026-12-14, ElixirLS 0.31.1 (estate install VERSION file),
typescript-language-server 6.1.0, pyright 1.1.414.** rust-analyzer has
no version to pin on the default toolchain — see its table row above.

Licences/maturity above are from project knowledge, not re-verified
against upstream in this pass; the build phase should confirm the
intelephense licence position before any PHP row is enabled.

---

## 4. The Cosmo fit: a native broker in the host

### 4.1 Where it sits in the host's shape

The host's tool architecture (verified first-hand in
`~/src/repos/Cosmo/cosmo_host`):

- `CosmoHost.KeptTools` is the single served surface: a tool registry
  (`@tools`), `run/2` dispatch, every invocation wrapped in the structured
  JSON + XML-tagged envelope with telemetry written before return.
- Work lives in domain modules behind the registry: `CosmoHost.DeskCore`
  (re-port W1, 18 tools), `CosmoHost.StateWrites` (W2, 9 tools),
  `CosmoHost.Trading.*` (the Trading domain precedent). Approval-required
  tools refuse without `"approved" => true` — a structured refusal, never
  a silent drop.
- External OS processes are already owned safely: `CosmoHost.Agent.Core.Port`
  is a GenServer owning one OS process over an Erlang Port, with explicit
  crash containment (the port is owned by a dedicated process so an
  `:epipe` cannot take the session down), a frame protocol, and call
  timeouts. Supervision trees exist at `CosmoHost.Supervisor`,
  `CosmoHost.Agent.Supervisor`, and a `DynamicSupervisor`
  (`CosmoHost.Continuum.NodeSupervisor`).
- NIFs (Rustler, `native/cosmo_native`) carry the pure/bounded compute;
  the re-port W3 branch adds `compute.rs` — tree-sitter parsing with
  ast-grep-style pattern matching for Python/Elixir/JavaScript/Rust.

**The broker is therefore a new domain module, not a new architecture:**
`CosmoHost.Lsp` beside DeskCore/StateWrites, its tools registered in
KeptTools under the same envelope/telemetry discipline, riding the
connector allowlist the same way the desk tools did (allowlist widening
is an owner ruling per tool tier — see decision D5, §6).

### 4.2 Broker design

- **Process model.** One GenServer per (workspace root, server) pair —
  `CosmoHost.Lsp.Server` — owning the server process over an Erlang Port
  with stdio framing, under a new `CosmoHost.Lsp.Supervisor`
  (DynamicSupervisor) beside `Agent.Supervisor`. The GenServer speaks
  JSON-RPC: `Content-Length` header framing (note: *not* the `packet: 4`
  framing `Agent.Core.Port` uses — LSP framing is HTTP-like headers +
  JSON body; a small pure-Elixir framer suffices, JSON via the host's
  existing Jason).
- **Env discipline.** Servers are spawned with the estate environment
  (the `/data/dev/env.sh` PATH set). §3's finding — bare PATH finds
  nothing — makes this a correctness requirement, not a nicety: spawn
  with the wrong PATH and the broker silently has zero servers.
- **Registry.** The adopted polyglot `lsp.json` (§2.4) becomes broker
  config data: server name → command/args/fileTypes/rootMarkers/
  warmupTimeoutMs. Workspace root = nearest ancestor carrying a root
  marker, exactly as the registry declares.
- **Lifecycle.** Lazy start on first query touching a workspace; the
  `initialize` handshake advertises **full document sync** (see §4.4);
  warmup gate per server (adopted values: ElixirLS 60 s, ELP 30 s)
  during which queries return a structured `warming_up` result rather
  than blocking or lying. Idle shutdown at **600 s**, mirroring Omp
  core's `idleTimeoutMs`. Crash → supervisor restart → the broker
  replays its open-document set (it holds the bytes; see §4.4) and marks
  diagnostics stale until the server re-publishes.
- **Diagnostics cache.** `publishDiagnostics` notifications land in an
  ETS table keyed by (server, URI) with the document version they were
  computed against. `lsp_diagnostics` reads the cache — it never blocks
  waiting for a server.

### 4.3 The `lsp_*` tool surface

Diagnostics first (owner's stated value order), then navigation, then
mutation-class actions. All tools take an explicit `path` (file, inside a
Texas project checkout) and return the standard envelope; positions are
0-based LSP line/character.

| Tool | Inputs | Outputs | Notes |
|---|---|---|---|
| `lsp_diagnostics` | `path`, optional `wait_ms` (bounded freshness wait after an edit) | diagnostics[] {severity, range, message, source, code}, `version`, `stale` flag | Reads the ETS cache. If `wait_ms` given, waits for a publishDiagnostics at the current document version, else answers with `stale: true` — never fabricates freshness. |
| `lsp_definition` | `path`, `line`, `character` | locations[] {path, range} | textDocument/definition; typeDefinition/declaration/implementation as `kind` variants of the same tool rather than separate tools. |
| `lsp_references` | `path`, `line`, `character`, `include_declaration` (default false) | locations[] | The "what breaks if I change this" query. |
| `lsp_hover` | `path`, `line`, `character` | hover text (markdown flattened), range | Type/signature truth at a point. |
| `lsp_symbols` | `path` (document) or `query` (workspace) | symbols[] {name, kind, path, range, container} | documentSymbol / workspace/symbol behind one tool. |
| `lsp_rename` | `path`, `line`, `character`, `new_name` | the WorkspaceEdit, **not applied** | Mutation-class: returns the edit set for the caller to apply through the host's file tools (which is what keeps §4.4's sync invariant true). Approval-gated like the desk writes (decision D3). |
| `lsp_code_actions` | `path`, `range`, optional diagnostic | actions[] {title, kind} | v2 candidate; in/out is decision D3. |
| `lsp_status` | — | per-server {workspace, state: cold/warming/ready/idle/crashed, open_docs, diag_age} | The `/polyglot-lsp` equivalent — the operator's proof surface. |

Deliberately absent: no `lsp_format` in v1 (formatting already has estate
tooling; Omp's `formatOnWrite` is a behaviour to consider separately —
decision D4), no completion (agent has no use for keystroke completion),
no server-side apply of edits (see `lsp_rename`).

### 4.4 Buffer sync — the hard part, and why Cosmo has it easy

The classic failure: the server's document state drifts from disk, and
every answer is quietly wrong. Cosmo avoids the general problem by
construction, because **in Cosmo, agent edits already flow through the
host's own file tools** (the `fs_*` NIF surface and the W3 edit/compute
tools). There is exactly one write path to hook. The discipline:

1. **Disk is the source of truth; the broker is a write-path hook.**
   Whenever a host file tool writes a file inside a workspace with a
   live (or configured) server, the broker is notified with the path.
2. **Full-content sync only.** The broker reads the post-write bytes
   from disk and sends `textDocument/didOpen` (first touch) or
   `didChange` with the *entire* new content and a monotonically
   increasing version per URI. Full sync is supported by all 9 adopted
   servers and deletes the entire class of incremental-range drift
   bugs. Cost: the server reparses the file per edit — irrelevant at
   agent edit rates (edits per minute, not keystrokes per second).
3. **External-change guard.** Other lanes and git operations write
   files outside the host's tools. Before answering any query, the
   broker stats the file: if mtime/size differ from the synced
   version's, it resyncs (`didClose` + `didOpen` with current bytes)
   before the query is sent. A query never rides on a known-stale
   document.
4. **Rename flow preserves the invariant.** `lsp_rename` returns the
   edit; the caller applies it through the file tools; rule 1 fires;
   the server sees the new world through the same single path.
5. **Crash recovery.** On server restart the broker replays `didOpen`
   for every document in its open set with current disk bytes and
   bumped versions, and marks cached diagnostics stale until
   republication.

What this deliberately does *not* attempt: tracking unsaved buffers
(Cosmo has none — its edits are tool calls that land on disk), or
watching the filesystem with inotify (rule 3's stat check covers the
query path; a watcher is a v2 optimisation, not a correctness need).

### 4.5 Layering over the W3 syntax layer — who answers what

The re-port W3 branch (`feat/reported-w3-nif-compute`, checkpoint
`15a16c36`) adds `compute.rs`: tree-sitter grammars (Python, Elixir,
JavaScript, Rust) + ast-grep-style structural pattern match/rewrite in
`cosmo_native`. That layer and the LSP layer are complements, not
rivals; the broker never does text search and the NIF never guesses
types:

| Question | Answered by | Why |
|---|---|---|
| Find/rewrite this syntactic pattern across the repo | W3 ast-grep NIF | No server, instant, no index, works on unparseable-by-compiler code |
| Does this file compile — what are its errors *now*? | LSP diagnostics | Compiler-grade, type-aware; the NIF cannot typecheck |
| Where is this function *actually* defined (through traits/macros/behaviours)? | LSP definition | Follows the language's own resolution; pattern match cannot |
| What breaks if I change this signature? | LSP references/rename | Semantic reference graph, not textual occurrences |
| What is the type of this expression? | LSP hover | Only the server knows |
| Structural codemod over 200 files | W3 ast-grep rewrite | LSP rename is per-symbol and interactive; the NIF is the batch tool |

---

## 5. Costs and risks, honestly

**Warm-up / index time (planning estimates — NOT measured; unit B0 in
§6 exists to measure them on Texas before any build commitment):**

| Server | Cold start + index, Cosmo-sized repo (est.) | Steady memory (est.) |
|---|---|---|
| rust-analyzer | 30 s – 3 min (workspace with build scripts at the slow end) | 1–4 GB |
| ElixirLS | 60 s – 3 min+ (it compiles the project; polyglot's 60 s warmup is a floor, not a ceiling) | 0.5–2 GB (BEAM) |
| typescript-language-server | 5–60 s | 0.5–2 GB |
| pyright | 2–15 s | 0.2–1 GB |

Texas has 48 cores and 247 GiB, of which ~99 GiB was available at check
time (148 GiB already in use by the estate) — ample *per server*; the
real cost is multiplication, one server set per active workspace. The
600 s idle timeout and lazy start are what keep the steady state small;
both are adopted from the proven Omp behaviour.

**Version skew.** rust-analyzer must match the repo's rustc era — and
on Texas it currently exists only inside `nightly-2026-12-14` (§3), so
the broker's spawn env must pin that toolchain (or the component gets
installed into the repo's toolchain as a B0 action); this is the single
most likely silent-failure in the whole design, and `lsp_status`
reporting the server's resolved toolchain is the mitigation. ElixirLS is sensitive
to Elixir/OTP versions (Texas: Elixir 1.18.3 / OTP 27, and ElixirLS is
installed from the estate's own `/data/dev/setup.sh` — the skew is
managed by whoever manages `/data/dev`, which is the estate itself).
Per-repo toolchains (a repo pinning a different rustc) can still skew;
the broker reports server version in `lsp_status` so skew is visible,
not silent.

**Statefulness failure modes.** (a) Server crashes mid-index → restart
+ open-set replay (§4.4.5); answers during warmup say `warming_up`.
(b) Diagnostics computed against an older document version → the cache
carries versions; `lsp_diagnostics` flags `stale` rather than passing
old answers off as current. (c) A server that hangs → GenServer call
timeouts (the `Agent.Core.Port` precedent: bounded calls, `{:error,
:lost}` rather than a hung caller). (d) didChange storms from batch
rewrites → the broker coalesces notifications per URI (debounce ~250 ms)
before sending.

**What LSP does NOT replace.** The gates stay the proof standard:
`qua_gates_run` and CI are what LAND requires. LSP diagnostics are an
*advisory, earlier* signal — a clean rust-analyzer pass is not a build
pass (build scripts, feature flags, cfg gates, and link steps are
outside its view), and ElixirLS silence is weaker still. The honest
claim is narrower and still valuable: detection moves from minutes
(gate run) to seconds (edit-time), and navigation stops guessing.
Nothing in this design lets an LSP result stand as landing evidence.

**Other risks.** ElixirLS on the Cosmo host's own codebase is the
least-proven pairing in the plan (largest Elixir tree, slowest server)
— B0 measures it first, before the broker build is committed. The
intelephense licence (§3) is a real, if minor, commercial wrinkle.
csharp-ls is absent and would need installing.

---

## 6. Build plan (for the commissioning decision, not yet commissioned)

**B0 — Measurement spike (no host code).** Start each of the 4 major
servers against the real Texas checkouts (Cosmo for Rust+Elixir, one TS
repo, one Python repo) under the estate env; record cold-start-to-ready,
index time, steady RSS, and diagnostics latency after a known-bad edit.
*Acceptance evidence:* a measured table replacing §5's estimates,
filed in this programme's record. **This spike is the gate for
everything below** — if ElixirLS on cosmo_host is unusable, the
language order changes before money is spent on the broker.

**B1 — Broker core.** `CosmoHost.Lsp` domain module: registry (adopted
polyglot config), `Lsp.Server` GenServer + Port framing, supervisor,
lazy start, warmup gating, idle timeout, ETS diagnostics cache,
write-path hook with full-sync + stat guard (§4.4).
*Acceptance:* host tests — spawn rust-analyzer against a fixture
workspace, introduce a type error via a host file write, observe the
diagnostic arrive in the cache with the right version; kill the server
mid-test and observe restart + replay.

**B2 — Read surface.** `lsp_diagnostics`, `lsp_definition`,
`lsp_references`, `lsp_hover`, `lsp_symbols`, `lsp_status` registered
in KeptTools; Rust + Elixir enabled.
*Acceptance:* leverage pass (`qua_gates_run` + roster receipts) plus a
scripted end-to-end: definition/references answers on a real Cosmo
symbol verified against `grep`/compiler ground truth on a sample.

**B3 — Second language pair.** TypeScript + Python rows enabled
(same broker, config only, plus per-server capability quirks).
*Acceptance:* same end-to-end pattern on a TS and a Python checkout.

**B4 — Estate servers.** ELP, rattle-lsp, antt rows enabled.
*Acceptance:* diagnostics from rattle-lsp on a `.rt` fixture with a
planted borrow error; ELP hover on an `.erl` fixture.

**B5 — Mutation class (only if D3 says yes).** `lsp_rename` (+ maybe
`lsp_code_actions`), approval-gated.
*Acceptance:* rename of a Cosmo-internal function applied through the
file tools, gates green afterwards.

### Decision points that are Ove's

- **D1 — Language order.** Recommended: Rust + Elixir first (Cosmo's own
  stack, the owner's lean), TS + Python second, estate servers third.
  Alternative: diagnostics-value order would still put Rust first but
  might swap Elixir (weakest server) for TypeScript (strongest).
- **D2 — Proceed past B0.** The spike's measured numbers are the input;
  the broker build (B1+) is a separate commission on those numbers.
- **D3 — Mutation scope.** Is `lsp_rename` (and code actions) in v1,
  or read-only intelligence first? Recommended: read-only first;
  rename in B5 once the sync discipline is proven.
- **D4 — Formatting.** Adopt an Omp-style `formatOnWrite` behaviour, or
  leave formatting to existing estate tooling? Recommended: leave it —
  out of v1.
- **D5 — Connector allowlist.** New `lsp_*` tools reach the served
  surface only via the COSMO_CONNECTOR_ALLOW widening mechanism, as
  with the desk tools (Tier ruling precedent, 2026-12-29). Which tier
  the read set lands in is his call at build time.
- **D6 — PHP / C#.** intelephense is proprietary freemium and
  csharp-ls isn't installed. Recommended: registry rows adopted but
  disabled; revisit only if a PHP/C# workload actually arrives.

---

## 7. Recommendation

Build it natively, and adopt rather than connect: the evidence closes
the Harness route completely — omp-polyglot exposes nothing outside
Omp's process, the Session Provider bridge carries agent-turn dispatches
and by standing rule does not do work or fall back across tool surfaces,
and Omp's LSP state tracks Omp's buffers, not Cosmo's — while everything
worth having from the polyglot side (the 9-server registry with its
estate-tuned warmups, 7 of 9 servers fully installed on Texas plus
rust-analyzer inside a pinned toolchain, Omp
core's proven client behaviour of pooled acquire, 600 s idle, and
diagnostics-on-edit) transfers into a Cosmo-native broker at config
cost, inside a host whose KeptTools/DeskCore pattern, Port-owning
GenServer precedent, and single file-write path make even the hard part
— buffer sync — a write-path hook with full-content sync rather than a
sync engine. This matches the owner's stated lean toward real LSPs built
into Cosmo, and the one place the evidence counsels patience is
sequencing, not direction: run the B0 measurement spike first, because
ElixirLS against the host's own codebase is the one unproven pairing,
and let its numbers — not this scope's estimates — set the language
order before the broker build is commissioned.
