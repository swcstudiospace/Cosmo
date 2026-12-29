# B1-PREP — Broker core implementation plan (prep only, no coding)

Prepared 2026-12-29 by the B1 prep seat. Design of record:
`~/workspace/programmes/cosmo-lsp-scoping-2026-12-29/SCOPE.md` §4.1, §4.2,
§4.4, §6 B1. All Texas facts below were read first-hand, read-only, from
`main` @ `03c0f449` in `~/src/repos/Cosmo/cosmo_host` via
`~/workspace/vps-ssh/texas-ssh.sh`. No repo writes, no branch, no Realm
probe, nothing compiled.

---

## 1. Host structure the broker must fit (mapped)

| Piece | File | Shape the broker copies |
|---|---|---|
| Served surface | `lib/cosmo_host/kept_tools.ex` (`CosmoHost.KeptTools`, 1,925 lines) | Tool names are module-attribute lists per family (`@gate_trio`, `@desk_reads`, `@desk_core`, `@state_writes`, …) unioned into `@tools`; `run/2` wraps every served call in telemetry (`CosmoHost.Telemetry.record/4`, gated on `Ledger.enabled?()`) + the structured JSON/XML envelope (`CosmoHost.Dispatch` envelope fns); unknown names get a plain `{:error, binary}` refusal. Work is delegated by private `dispatch/2` clauses, grouped per family (e.g. `dispatch(tool, args) when tool in @desk_core` → approval gate → `dispatch_desk/2` → one-line clauses into `CosmoHost.DeskCore`). **B1 registers no `lsp_*` tools** (that is B2), so KeptTools is untouched in B1 except nothing at all — the broker is exercised through its own Elixir API in tests. |
| Domain module pattern | `lib/cosmo_host/desk_core.ex` (`CosmoHost.DeskCore`, W1, 18 tools), `lib/cosmo_host/state_writes.ex` (`CosmoHost.StateWrites`, W2, 9 tools) | Plain modules (not processes): every public function takes the args map, returns `{:ok, result_map} \| {:error, reason}`; approval semantics live in KeptTools, the module "performs the work"; config seams via `Application.get_env(:cosmo_host, :desk_root)`-style overrides so tests can point at tmp dirs. `CosmoHost.Lsp` follows this exactly. |
| Port-owning GenServer precedent | `lib/cosmo_host/agent/core/port.ex` (`CosmoHost.Agent.Core.Port`, 145 lines) | One GenServer owns one OS process via `Port.open({:spawn_executable, binary}, [:binary, :exit_status, :use_stdio, packet: 4, env: …])`; `Process.flag(:trap_exit, true)`; owner monitored, GenServer stops when owner dies; port `:exit_status`/`{:EXIT, port, _}` → `lost/1` notifies owner `{:agent_core_down, self()}` and stops `:normal`; calls are `GenServer.call(..., @timeout_ms + 5_000)` with `catch :exit, _ -> {:error, :lost}` — a dead/hung core never hangs the caller. Binary path resolved as `Application.get_env(:cosmo_host, :agent_core_binary) \|\| Application.app_dir(:cosmo_host, "priv/native/…")` — the config-override pattern `Lsp.Server` reuses for server commands in tests. **Differences for LSP: see §5 F1.** |
| Supervision | `lib/cosmo_host/application.ex` (`CosmoHost.Application`, root `CosmoHost.Supervisor`, `:one_for_one`); `lib/cosmo_host/agent/supervisor.ex` (`CosmoHost.Agent.Supervisor`, `:rest_for_one`, contains `{DynamicSupervisor, name: CosmoHost.Agent.SessionSupervisor, strategy: :one_for_one, max_restarts: 20, max_seconds: 10}` + a `{Registry, keys: :unique, name: CosmoHost.Agent.Registry}`); `CosmoHost.ContinuumSupervisor` in the same application.ex file (a keeper GenServer that restarts the whole continuum tree with backoff so its crash loops never count against the root supervisor); `CosmoHost.Continuum.NodeSupervisor` is a plain `DynamicSupervisor` child inside that tree | B1 placement in §3. Children are started under a DynamicSupervisor with `DynamicSupervisor.start_child/2` + a child spec (precedent: `CosmoHost.Agent` line ~307, `DynamicSupervisor.start_child(CosmoHost.Agent.SessionSupervisor, spec)`). |
| ETS precedent | `lib/cosmo_host/tracing.ex` (`CosmoHost.Tracing`), `lib/cosmo_host/metrics.ex` | A GenServer owns a `:named_table, :public, write_concurrency: true` ETS table created in `init/1`; readers hit the table directly and rescue `ArgumentError` when it is absent. The diagnostics cache follows this (§3, `Lsp.Cache`). |
| JSON | `mix.exs`: `{:jason, "~> 1.2"}` | Jason is the host's only JSON library; used as `Jason.encode!/1` / `Jason.decode/1` everywhere (DeskCore stores, Core.Port probe frame). The LSP framer uses Jason, no new dep. |
| Config | `config/runtime.exs`, `config/test.exs` | Runtime seams are env-driven in runtime.exs and **not read in `:test`** where they could leak the caller's environment (the `:agent_workspace` block is the model: `if config_env() != :test`). Test config disables live planes (`Ledger/Flow/Reconciler/Connections enabled: false`, `agent_learning: false`). B1 config follows both rules (§3.6). |

### Test layout

- Tests mirror lib loosely: domain tests sit at `test/<domain>_test.exs` or
  `test/<domain>/…` (`test/desk_core_test.exs`, `test/state_writes_test.exs`,
  `test/agent/workspace_test.exs`, `test/cosmo_host/supervision_test.exs`).
  Support modules live in `test/support/` (compiled only in `:test` via
  `elixirc_paths`), fixtures are built inline in `setup` blocks under
  `System.tmp_dir!()` with `System.unique_integer([:positive])` names and
  `on_exit` cleanup — there is no static fixture directory convention.
- Process-spawning tests: `start_supervised!/1` is the norm
  (`test/continuum/*`, `test/agent/*`); the one real-Port test,
  `test/agent/core_test.exs`, builds its binary in `setup_all` with
  `System.cmd("cargo", …)` and injects it via
  `Application.put_env(:cosmo_host, :agent_core_binary, binary)`.
  `test/cosmo_host/supervision_test.exs` is the kill-and-restart proof
  pattern: `Process.exit(pid, :kill)`, poll for a new pid, assert service
  continues. `test/test_helper.exs` is one line:
  `ExUnit.start(exclude: [:guests_live])` — live tests are excluded by tag
  and run by name. B1's test plan (§6) is built from these four patterns.

---

## 2. THE WRITE PATH — hook point (step 2 finding)

**SCOPE §4.4's premise holds for the agent file tools, with two
qualifications (§2.2, §2.3). There is exactly one Elixir funnel for
host file-tool writes:**

### 2.1 The funnel

```
Agent tools (model-facing)          lib/cosmo_host/agent/tools/workspace.ex
  "workspace_edit"  → edit/2   ──►  CosmoHost.Agent.Workspace.edit/5
  "workspace_write" → write/2  ──►  CosmoHost.Agent.Workspace.write/5
                                          │  (lib/cosmo_host/agent/workspace.ex)
                                          ├─ edit/5: locked(abs, …) → load → splice →
                                          │    replace/5 (private) → verify_written/4
                                          ├─ write/5 → create branch:
                                          │    create/4 (private) → fs_create/3 (private)
                                          └─ write/5 → overwrite branch:
                                               overwrite/7 (private) → replace/5 (private)
                                          │
              private dispatchers in Agent.Workspace (the ONLY callers):
                  fs_create(root, parts, content)  → CosmoHost.Native.fs_create/4
                  fs_replace(root, parts, content, mode, expected)
                                                   → CosmoHost.Native.fs_replace/5
                  — or, when the root is {:guest, session_id}:
                  CosmoHost.Agent.Guests.Files.create/3 / .replace/4
                    (lib/cosmo_host/agent/guests/files.ex)
```

Evidence: `grep -rn "Native\.fs_\|Guests\.Files\." lib/` returns **no
callers outside `agent/workspace.ex` and `guests/files.ex`**;
`Native.fs_create/4` / `fs_replace/5` are defined in
`lib/cosmo_host/native.ex` (Rustler stubs over `native/cosmo_native/src/fs.rs`)
and called only from Workspace's private `fs_create/3` / `fs_replace/5`.
The only model-facing callers of `Workspace.edit/5` / `write/5` are
`CosmoHost.Agent.Tools.Workspace.edit/2` / `write/2`.

**Hook point (the B1 integration): inside `CosmoHost.Agent.Workspace`,
at the two success exits — `edit/5` after `verify_written/4` returns `:ok`,
and `write/5`'s `create/4` and `overwrite/7` after their
`verify_written/4`.** Recommended shape: one private helper in Workspace,

```elixir
defp notify_lsp(root, rel, content) do
  CosmoHost.Lsp.Sync.file_written(root, rel, content)
  :ok  # notification is fire-and-forget; a broker fault never fails a write
end
```

called with the exact post-write bytes (`new` in edit/5, `content` in
create/overwrite) and the absolute path (`Path.join(root, rel)` for a
plain root; for `{:guest, session_id}` roots there is no host path — see
§2.3). Hooking here, rather than at the NIF, is deliberate:

- it covers **both backends** (Native NIF and Guests.Files) with one hook;
- it fires only on **verified** writes (after the compare-and-swap and
  `verify_written`), never on refused/stale edits;
- the bytes handed to the broker are the bytes known to be on disk, so
  the broker can `didOpen`/`didChange` without re-reading (it still
  stats for rule 3 — §4.4.3 — using the path);
- failure isolation is trivial: `Lsp.Sync.file_written/3` is a cast/send
  to the broker supervisor's registry, wrapped so `:noconnect`/no-broker
  returns `:ok`. **The write path must never block on or crash because
  of the broker** — same discipline as Workspace's `judge/3` in
  `:record` mode (log, don't fail).

### 2.2 Qualification 1 — the shell/job tools bypass the funnel

`CosmoHost.Agent.Tools.Shell` (`shell`, `job_start`) runs commands via
`CosmoHost.Agent.Jobs` in a bwrap jail where **the workspace is
writable**. Those writes never pass through `Workspace.edit/5`/`write/5`.
This does not break §4.4 — it is exactly the "external change" class
rule 3 exists for — but the prep record must state it plainly:
**rule 1's hook covers the file tools only; shell writes are covered
solely by rule 3's stat guard on the query path.** Consequence for B1:
the stat guard is not optional polish, it is load-bearing, and the B1
test plan includes a shell-style out-of-band write (§6, T5). (DeskCore /
StateWrites `File.write!` calls write only host-internal stores under
the desk root / receipt files — not workspace files — and are out of
scope for the hook; Forge writes its own trial trees, also out of
scope. Neither is an agent edit path into a served workspace.)

### 2.3 Qualification 2 — guest workspaces have no host path

When `CosmoHost.Agent.Guests` is enabled, Workspace's root is
`{:guest, session_id}` and files live in the session's guest, not on the
host filesystem. The broker (host-side, spawning servers on Texas)
cannot stat or serve those files. **Recommended default: B1 sync applies
to plain (host) roots only; `file_written/3` with a guest root is a
no-op, and this limitation is stated in the `CosmoHost.Lsp` moduledoc.**
Revisit only if a guest-LSP requirement is ever commissioned.

### 2.4 The W3 edit/compute tools do not exist yet in this tree

SCOPE §4.4 names "the `fs_*` NIF surface and the W3 edit/compute tools"
as the write path. On current `main` there are **no W3 Elixir tools**:
branch `feat/reported-w3-nif-compute` (checkpoint `15a16c36`) touches
only `cosmo_host/native/cosmo_native/src/compute.rs` (+ Cargo files,
one line in `lib.rs`) — no Elixir surface, no file writes. When W3
lands an Elixir edit surface it must route through
`Agent.Workspace.edit/5`/`write/5` (or call `Lsp.Sync.file_written/3`
itself); the coding seat should leave a note to that effect in the
`Lsp.Sync` moduledoc. No B1 design change — the funnel in §2.1 is the
whole current write path — but the scope's "exactly one write path"
sentence should be read as "exactly one *file-tool* write path, plus
the shell bypass covered by rule 3".

---

## 3. Module / file layout for B1

All new files under `cosmo_host/` in the Cosmo repo. Naming follows the
DeskCore/StateWrites precedent (domain dir `lib/cosmo_host/lsp/`).

### 3.1 `CosmoHost.Lsp` — `lib/cosmo_host/lsp.ex` (facade, plain module)

The domain module beside DeskCore/StateWrites. Public API (all return
`{:ok, _} | {:error, reason}` in the kept-tool shape):

- `servers/0` — the adopted registry as a list of server descriptors
  (delegates to `Lsp.Registry`).
- `ensure_server(workspace_root, server_name)` — lazy start: resolves
  the descriptor, asks `Lsp.Supervisor` for the `(root, server)` child,
  returns `{:ok, pid}` or a structured `{:error, :unknown_server |
  :not_installed | …}`. **Never raises.**
- `server_for_path(path)` — file extension → server descriptor +
  workspace root (nearest ancestor with a root marker), per §4.2.
- `notify_write(path)` — the §4.4 rule-1 entry the sync hook calls
  (via `Lsp.Sync`); safe to call when no server is configured/live:
  returns `:ok` and does nothing (a write in an unserved workspace is
  not an error).
- `diagnostics(path)` — read the ETS cache:
  `{:ok, %{diagnostics: [...], version: v, stale: bool}}`. This is the
  B1-internal read the B2 `lsp_diagnostics` tool will wrap unchanged.
- `status/0` — per-(root, server) `{state: cold|warming|ready|idle|
  crashed, open_docs, diag_age}` map; the B2 `lsp_status` seed and the
  operator proof surface (server version + resolved toolchain included,
  per SCOPE §5's skew mitigation).

### 3.2 `CosmoHost.Lsp.Registry` — `lib/cosmo_host/lsp/registry.ex` (pure)

- Loads the adopted registry (§4 of this prep) from
  `Application.get_env(:cosmo_host, :lsp_registry_path) ||
  Application.app_dir(:cosmo_host, "priv/lsp/registry.json")` — the
  `Core.Port.binary/0` / `DeskCore.root/0` config-override pattern, so
  tests inject a fixture registry.
- The in-repo copy lives at **`cosmo_host/priv/lsp/registry.json`**
  (verbatim copy of the adopted file; provenance — source path +
  sha256 — recorded in this module's moduledoc, since JSON carries no
  comments).
- Parses with Jason into descriptors:
  `%{name, command, args, file_types, root_markers, warmup_ms}`
  (`warmupTimeoutMs` absent → default 0 / no gate beyond `initialize`;
  `args` absent → `[]` — rust-analyzer, elixirls, rattle-lsp and
  csharp-ls rows omit `args`).
- Pure helpers: `for_extension/1`, `root_for(path, descriptor)` —
  walk ancestors of the file's directory; a marker matches if
  `File.exists?/1`, with `*.ext` markers matched by wildcard
  (`Path.wildcard/1`) in that directory. `.git` as a marker means the
  repo root. No processes, no ETS — unit-testable in isolation.
- Validation is fail-soft per row: a malformed row is logged and
  skipped, never a boot failure (registry data must not be able to
  take the host down).

### 3.3 `CosmoHost.Lsp.Framer` — `lib/cosmo_host/lsp/framer.ex` (pure)

LSP stdio framing, **not** `packet: 4` (see §5 F1):

- `encode(payload_binary) :: binary` —
  `"Content-Length: #{byte_size}\r\n\r\n" <> payload`.
- `feed(buffer, chunk) :: {[payload_binary], rest_buffer}` — incremental
  parser: parse headers case-insensitively, require `Content-Length`,
  tolerate and ignore other headers (servers may send
  `Content-Type`), handle partial headers/bodies and multiple messages
  per chunk. Pure functions only; the Server keeps the buffer.
- Bounds: a declared `Content-Length` above a cap (recommend
  16 MiB — rust-analyzer publishDiagnostics on a big workspace is the
  largest legitimate message; Core.Port's 1 MiB frame cap is too small,
  see §5 F1) is a protocol error → Server treats the server as lost.

### 3.4 `CosmoHost.Lsp.Server` — `lib/cosmo_host/lsp/server.ex` (GenServer, one per (root, server))

The heart. Modelled on `Agent.Core.Port`'s containment, speaking
JSON-RPC instead of the echo-probe protocol:

- `child_spec({root, descriptor, opts})` — `restart: :permanent`
  under the DynamicSupervisor (a crashed server is restarted by the
  supervisor; replay is the Server's own job on re-init, §4.4 rule 5),
  id `{__MODULE__, root, descriptor.name}`.
- `start_link` via `GenServer.start_link(__MODULE__, arg, name:
  {:via, Registry, {CosmoHost.Lsp.Registry.ProcessRegistry, {root, name}}})`
  — a dedicated `Registry` (keys: :unique) owned by the Lsp tree,
  following the `CosmoHost.Agent.Registry` / `Continuum.Registry`
  pattern. Callers find servers through `Lsp` facade lookups, never by
  guessing pids.
- `init/1`: trap exits; build spawn env (§3.6); the command arrives
  already resolved to an absolute executable — the facade pre-flights
  `System.find_executable/1` against the constructed PATH before
  `start_child`, so a missing server (e.g. csharp-ls under the broker
  env) is a facade-level `{:error, :not_installed}` status, never a
  crash-looping child (see §5 F4). Open the Port:
  `Port.open({:spawn_executable, exe}, [:binary, :exit_status,
  :use_stdio, env: env, cd: root])` — stderr deliberately **not**
  merged into stdout (see §5 F2). Send `initialize` (id 1) with
  `capabilities.textDocumentSync = 1` (Full) and
  `publishDiagnostics` support, `rootUri`, `workspaceFolders`.
- State machine: `:starting` (awaiting initialize result) →
  `:warming` (until `warmup_ms` elapsed since spawn **and** initialize
  answered; queries in this window return `{:error, :warming_up}` /
  the facade reports `warming_up` — never block, never fake) →
  `:ready`. Track last-activity for the 600 s idle timer
  (`Process.send_after` / timeout in state; on idle: send `shutdown` +
  `exit`, close the port, and stop **through the supervisor** so the
  deliberate stop is not restarted — the mechanism is §5 F4's
  resolution, which §3.4's child_spec assumes).
- JSON-RPC core: monotonically increasing ids; `pending` map
  id → `from` for requests; notifications dispatched by method:
  - `textDocument/publishDiagnostics` → `Lsp.Cache.put(server, uri,
    version, diagnostics)` and mark the URI's cached version current.
  - server→client requests (e.g. `workspace/configuration`,
    `client/registerCapability`, `window/workDoneProgress/create`):
    reply with a null/empty result — an unanswered server request
    stalls rust-analyzer; this table of canned replies is part of the
    module, kept minimal and logged.
  - `$/progress` and unknown notifications: log at debug, drop.
- Document tracking (the broker's open set — §4.4): state holds
  `%{uri => %{path, version, mtime, size}}`. API (GenServer calls with
  the Core.Port timeout discipline — call timeout = request timeout +
  5 s, `catch :exit, _ -> {:error, :lost}`):
  - `open_document(server, path)` — read bytes from disk, stat,
    version := 1 (or last+1 after a replay), send `didOpen`
    (languageId from extension), record in open set.
  - `sync_document(server, path, bytes)` — the rule-1 path: if not
    open, open; else version+1, send `didChange` with
    `contentChanges: [%{text: entire_bytes}]` (Full sync — no range).
    Coalesce: if a sync for the same URI arrived < 250 ms ago,
    collapse to the latest bytes only (SCOPE §5(d) debounce) — one
    pending timer per URI in state.
  - `ensure_fresh(server, path)` — rule 3: stat vs recorded
    `{mtime, size}`; on mismatch, `didClose` + `didOpen` with current
    disk bytes and bumped version, mark cached diagnostics stale,
    *then* allow the pending query.
  - `request(server, method, params, timeout)` — generic request used
    by B2 tools later; B1 needs it only for internal lifecycle
    (`initialize`, `shutdown`) and tests. Keep it public from day one
    so B2 adds tools, not plumbing.
  - `close_document(server, path)` — `didClose`, drop from open set,
    drop cache rows for the URI.
- Port message handling: `{port, {:data, chunk}}` → Framer.feed →
  decode each payload with Jason → route by id/method.
  `{port, {:exit_status, _}}` or `{:EXIT, port, _}` → the server is
  lost: reply `{:error, :lost}` to all pending callers, mark every
  open URI's diagnostics stale in the cache, stop; the supervisor
  restarts it; **on reaching `:ready` after a restart, replay**:
  for each URI in the *persisted* open set, re-read disk bytes,
  `didOpen` with version continued from the pre-crash counter
  (versions are per-URI monotonic across restarts — the broker, not
  the Server process, is the version authority; keep the open set +
  versions in the Cache/ETS side, §3.5, so a Server crash does not
  lose them).
- Timeouts: every request has a bounded deadline (default per-call
  30 s like Core.Port, configurable per call); a timed-out request is
  removed from pending and answered `{:error, :timeout}`; a server
  that stops answering entirely is the caller's `{:error, :lost}`
  path, never a hung GenServer.call (facade catches exits exactly as
  `Core.Port.frame/2` does).

### 3.5 `CosmoHost.Lsp.Cache` — `lib/cosmo_host/lsp/cache.ex` (GenServer owning ETS)

- Owns `:ets.new(:cosmo_host_lsp_diagnostics, [:set, :public,
  :named_table, read_concurrency: true, write_concurrency: true])` in
  `init/1` (Tracing precedent). Key: `{server_name, uri}`; value:
  `%{version, diagnostics, stale: bool, updated_at}`.
- Also owns the open-set table `:cosmo_host_lsp_open_docs`
  (key `{server_name, uri}` → `%{path, version, mtime, size}`) so
  versions + open set survive a Server crash (§3.4 replay). The Server
  is the only writer of document rows; Cache is the only writer of
  diagnostic rows (via `put/4` called from the Server).
- API: `put/4`, `get/2`, `mark_stale/1` (all URIs of a server),
  `drop/2`, `open_docs/1`, `put_open_doc/…`, `clear_server/1`.
  Readers (`Lsp.diagnostics/1`) read ETS directly and rescue
  `ArgumentError` → `{:error, :no_server}` (Tracing's pattern).
- Started as the first child of the Lsp tree (§3.7) so it exists
  before any Server.

### 3.6 Spawn environment (correctness-critical, SCOPE §3/§4.2)

Bare SSH PATH resolves **none** of the 9 servers; the estate env
(`/data/dev/env.sh`) resolves 7 fully + rust-analyzer via toolchain
pin. The host process itself is started by systemd with the estate
env in production, but **the broker must not rely on inheriting it**
(a dev/test host may not have it). Construction in
`Lsp.Server.spawn_env/1`:

1. Start from an explicit allowlist taken from the current process
   env (`PATH`, `HOME`, `LANG`/`LC_*`, `RUSTUP_HOME`, `CARGO_HOME`,
   `MIX_HOME`, `HEX_HOME`, `NPM_CONFIG_PREFIX`, …) — **not**
   Core.Port's empty-env posture (that fits a self-contained kernel
   binary; language servers are ecosystem tools that need their
   homes). Unset everything else (Port `env:` replaces wholesale:
   every var not listed is removed — Core.Port's `unset` list trick
   inverted: build the full charlist map explicitly).
2. Rebuild PATH exactly as `/data/dev/env.sh` does: prepend
   `/data/dev/bin:/data/dev/npm-global/bin:/data/dev/pnpm:/data/dev/node/bin:/data/dev/bun/bin:/data/dev/deno/bin:$CARGO_HOME/bin:/data/dev/go/bin:$GOPATH/bin:/data/dev/elixir/bin:$MIX_HOME/escripts:/data/dev/erlang/29/bin:/data/dev/rattle/bin`
   to the inherited PATH (deduplicated), with `DEV=/data/dev`,
   `RUSTUP_HOME=/data/dev/rustup`, `CARGO_HOME=/data/dev/cargo`,
   `MIX_HOME=/data/dev/mix`, `HEX_HOME=/data/dev/hex`,
   `NPM_CONFIG_PREFIX=/data/dev/npm-global` set when unset.
   Keep this list **in one function with a comment naming env.sh as
   its source** — it is a copy of estate knowledge and will drift;
   the alternative (spawning through `bash -lc 'source
   /data/dev/env.sh; exec …'`) was considered and rejected as the
   default: it makes the Port own a shell, muddies exit_status and
   executable resolution, and hides the env from `lsp_status`.
   (Friction noted in §5 F3.)
3. **Per-server pin:** when the descriptor name is `"rust-analyzer"`,
   add `RUSTUP_TOOLCHAIN=nightly-2026-12-14`. Verified first-hand:
   `/data/dev/rustup/toolchains/` holds 7 toolchains and **only**
   `nightly-2026-12-14-x86_64-unknown-linux-gnu/bin/` contains a
   `rust-analyzer` binary; the default toolchain's
   `/data/dev/cargo/bin/rust-analyzer` is a rustup proxy that fails
   without the component. Make the pin a per-server `env` overlay in
   the loader (descriptor field `spawn_env`), defaulting to the pin
   for rust-analyzer — do **not** edit it into the adopted registry
   file (§4). Record the resolved toolchain + `rust-analyzer
   --version` answer in `Lsp.status/0` once the server is ready
   (SCOPE §5 mitigation), obtained via an LSP `initialize` result /
   a one-shot version probe at spawn time in tests only — in prod,
   report the pinned toolchain string from config, not a probe spawn.

### 3.7 `CosmoHost.Lsp.Supervisor` — `lib/cosmo_host/lsp/supervisor.ex` + application wiring

```elixir
children = [
  {Registry, keys: :unique, name: CosmoHost.Lsp.Registry.ProcessRegistry},
  CosmoHost.Lsp.Cache,
  {DynamicSupervisor, name: CosmoHost.Lsp.ServerSupervisor,
   strategy: :one_for_one, max_restarts: 20, max_seconds: 10}
]
Supervisor.init(children, strategy: :rest_for_one)
```

(`max_restarts` mirrors `Agent.SessionSupervisor`.) Placement in
`CosmoHost.Application.children/0`: **after `CosmoHost.Agent.Supervisor`,
before `CosmoHostWeb.Endpoint`** — the broker serves the agent engine,
and nothing at boot depends on it (lazy start means boot cost is one
Registry + one Cache + one empty DynamicSupervisor). Name the facade
module in `application.ex` as `CosmoHost.Lsp.Supervisor` only.
A config kill-switch, `Application.get_env(:cosmo_host, :lsp_enabled,
true)`, lets test config and ops disable the whole tree (precedent:
`:agent_learning` flag in `Agent.Supervisor`, `enabled: false` flags
in test.exs). **Do not** give the Lsp tree a ContinuumSupervisor-style
keeper in B1: `:rest_for_one` + DynamicSupervisor restart intensity is
enough for a lazy, non-boot-critical domain; if the tree itself dies,
servers are cold until the app restarts — acceptable for B1, noted as
a deliberate non-goal.

### 3.8 `CosmoHost.Lsp.Sync` — `lib/cosmo_host/lsp/sync.ex` (the write-path hook target)

- `file_written(root, rel, bytes) :: :ok` — called from
  `Agent.Workspace` (§2.1). Resolves the absolute path; asks
  `Lsp.Registry` whether any descriptor claims the extension; if none,
  `:ok` immediately (the common case — most writes are not to served
  workspaces, and the hook must stay ~free). If a descriptor matches:
  compute the workspace root; if a Server for `(root, server)` is
  live, `GenServer.cast` the sync (cast, not call — the write path
  never waits on LSP); if none is live, `:ok` (lazy start is
  query-driven; a write alone does not spawn a server — warming a
  server nobody queries wastes the estate's RAM, SCOPE §5).
  Whole function wrapped in a `try/catch :exit` → `:ok`.
- Also exposes `external_change_check(path)` used by the query path
  (B2) to invoke rule 3 before a request.
- **Edits to existing files in B1: exactly one** —
  `lib/cosmo_host/agent/workspace.ex` gains the `notify_lsp/3` private
  helper and its three call sites (§2.1). Plus `application.ex` gains
  one child line, and `config/test.exs` gains the LSP test config
  (§6). Nothing else in the tree changes in B1.

### 3.9 What B1 deliberately does not contain

No KeptTools registration (B2), no `lsp_*` tools, no rename/code
actions (B5/D3), no formatting (D4), no filesystem watcher (rule 3
covers correctness), no guest-workspace support (§2.3), no
incremental sync (Full only, §4.4 rule 2), PHP/C# enablement (D6 —
rows adopted, and csharp-ls in fact resolves only in a login shell at
`~/.dotnet/tools/csharp-ls`, which is **not** in the env.sh PATH
construction in §3.6, so the broker correctly reports it
not-installed).

---

## 4. Registry adoption (step 3 — done in this prep)

- **Source:** `/home/administrator/src/repos/omp-polyglot/lsp.json`
  (Texas, canonical repo copy). Verified byte-identical to the
  installed plugin copy
  `~/.omp/plugins/cache/plugins/polyglot___omp-polyglot___1.1.0/lsp.json`
  (`diff` clean, same hash) — either source gives the same file.
- **sha256:** `b00146cd045832843a5f8b5b9fbfe0d3ae552a62f844814afef922bb834e6a47`
- **Size:** 1,792 bytes. **Adopted copy:**
  `~/workspace/programmes/cosmo-lsp-build-2026-12-29/registry/lsp-registry.json`
  (fetched verbatim over the Texas SSH switch; local sha256 re-verified
  identical after transfer).
- **Contents:** 9 servers under `"servers"`: typescript-language-server,
  pyright, rust-analyzer, elixirls, elp, rattle-lsp, antt,
  intelephense, csharp-ls — fields `command`, optional `args`,
  `fileTypes`, `rootMarkers`, optional `warmupTimeoutMs`
  (elixirls 60000, elp 30000; all others absent).
- **Fields the broker will ignore (noted, not edited out):** none are
  ignored outright — `command`/`args`/`fileTypes`/`rootMarkers`/
  `warmupTimeoutMs` are all consumed. Two *absences* the loader must
  handle: `args` missing on 4 rows (→ `[]`) and `warmupTimeoutMs`
  missing on 7 rows (→ no warmup gate beyond the initialize
  handshake). Broker-side additions (the `RUSTUP_TOOLCHAIN` pin,
  per-server enable flags for D6) live in the loader's overlay, never
  in the adopted file. The coding seat copies the adopted file
  verbatim to `cosmo_host/priv/lsp/registry.json` and records this
  hash in the `Lsp.Registry` moduledoc; a test asserts the in-repo
  file's sha256 equals the adopted hash (§6, T1).

---

## 5. Design friction found, with recommended defaults

- **F1 — Framing differs fundamentally from the Port precedent.**
  `Agent.Core.Port` uses `packet: 4` (the VM frames messages; payloads
  capped at 1 MiB; an echo probe disambiguates replies). LSP needs
  `:binary` mode with **manual** `Content-Length` header parsing,
  no echo trick (JSON-RPC ids do that job), messages routinely
  > 1 MiB, and interleaved server→client requests. *Default:*
  `Lsp.Framer` as in §3.3, cap 16 MiB, buffer kept in Server state;
  reuse from Core.Port only the containment/timeout/owner discipline,
  not its wire code. Also: Core.Port spawns with an **empty env**;
  LSP servers need the estate env (§3.6) — do not copy that part.
- **F2 — stderr.** Language servers log to stderr; with `:use_stdio`
  and no `:stderr_to_stdout`, stderr goes to the host's stderr (the
  release log) — acceptable and preferable to corrupting the JSON-RPC
  stream (merging stderr into stdout **would** corrupt framing if a
  server ever writes a non-JSON line to stdout; the reverse risk —
  log noise in the host log — is benign). *Default:* keep stderr
  separate; never set `:stderr_to_stdout`. (Some servers accept
  `--log-level` style args; the registry carries none — don't invent
  any.)
- **F3 — env.sh drift.** §3.6 copies env.sh's PATH construction into
  Elixir. It will drift when `/data/dev/setup.sh` changes. *Default:*
  accept the copy for B1, name env.sh as source in a comment, and
  have `Lsp.status/0` report each server's resolved executable path —
  drift then shows up as a visible not-installed/wrong-path status
  instead of silence. Revisit (parse env.sh at boot) only if drift
  actually bites.
- **F4 — Supervisor restart vs idle shutdown vs not-installed.**
  Three stop kinds must not fight: a crash must restart (§4.4 rule
  5), an idle stop must stay stopped, and a not-installed server
  must not crash-loop. A bare `restart: :temporary` child kills the
  first; a bare `:permanent` child kills the other two.
  *Default (recommended):* children are `restart: :permanent`, and
  the two deliberate stops never present as plain exits — idle
  shutdown goes **through the supervisor**: the Server asks the
  facade (`Lsp.stop_server/2`) to
  `DynamicSupervisor.terminate_child/2` it, so the supervisor
  removes the child instead of restarting it. Not-installed is
  pre-flighted by the facade with `System.find_executable/1`
  against the constructed PATH (§3.4) **before** `start_child`, so
  a missing executable never becomes a child at all; `{:stop, …}`
  from `init` is then reserved for genuine spawn faults, and the
  DynamicSupervisor's restart intensity (20 restarts / 10 s, the
  Agent.SessionSupervisor precedent) bounds any loop that remains.
  §3.4's child_spec and §3.7 should be read with this resolution.
- **F5 — Version authority across restarts.** LSP versions are
  per-document integers the server expects to increase. If the Server
  process held them, a crash would reset versions to 1 and a
  restarted server would accept them — actually legal for a *fresh*
  server — but the cache's diagnostics are keyed to the broker's
  version numbering, so mixing authorities invites stale-flag bugs.
  *Default:* versions live in the ETS open-set (§3.5), monotonic for
  the life of the broker, replay continues the sequence.
- **F6 — ElixirLS compiles the project it serves.** Against
  `cosmo_host` itself it will try to build the project (and the
  fixture in tests must therefore be a *real, tiny, compilable* Mix
  project, §6). It also writes `_build` artefacts into the served
  workspace — for real workspaces that is the estate's normal state,
  but the B1 acceptance fixture must live in tmp, never in the repo.
  Warmup 60 s is a floor (SCOPE §3/§5): the B1 test must poll
  `status/0`/`diagnostics` with a generous deadline, not sleep a
  fixed time. Language order for B1 acceptance stays Rust-first
  (fast, deterministic) with ElixirLS as the second fixture if B0's
  numbers support it — B0's record decides; the broker code is
  server-agnostic either way.
- **F7 — rust-analyzer readiness has no single signal.** `initialize`
  returning ≠ index built; diagnostics arrive via
  `publishDiagnostics` as indexing proceeds, and rust-analyzer
  signals quiescence via `experimental/serverStatus`
  (`health: "ok", quiescent: true`) if the client advertises
  `experimental.serverStatusNotification`. *Default:* advertise
  that capability, treat `quiescent: true` as the ready signal for
  the warmup gate (falling back to warmup_ms/first-diagnostics for
  servers without it), and keep answering `warming_up` until then.
  The acceptance test waits for a *specific expected diagnostic*,
  not for a readiness flag — the diagnostic is the ground truth.
- **F8 — The `:agent_workspace` single-root assumption.** The agent
  engine serves ONE workspace (`COSMO_AGENT_WORKSPACE`); the broker
  is multi-workspace by design (§4.2 keys servers by root). No
  conflict — the sync hook passes whatever root the write used — but
  B2's tools take explicit paths anywhere on Texas. Noted so the
  coding seat doesn't "simplify" the broker to the agent root.

---

## 6. Test plan — mapped one-to-one onto SCOPE §6 B1 acceptance

New files: `test/lsp/registry_test.exs`, `test/lsp/framer_test.exs`,
`test/lsp/server_test.exs`, `test/lsp/sync_hook_test.exs`, plus
`test/support/lsp_fixture.ex` (fixture builder) — following the
tree's domain-test placement (`test/continuum/…`, `test/agent/…`).
All `async: false` (they mutate Application env and spawn real OS
processes — the Workspace/Core test posture). Test config additions
to `config/test.exs`: `config :cosmo_host, lsp_enabled: true` is
*not* set globally — instead each test module starts the Lsp tree
under `start_supervised!` with a fixture registry path
(`Application.put_env(:cosmo_host, :lsp_registry_path, …)` in setup,
restored on_exit — the DeskCore `:desk_root` pattern), so the suite
never spawns servers outside these modules. Real-server tests are
tagged `:lsp_live` and **excluded by default like `:guests_live`**
(`test_helper.exs` gains `:lsp_live` in the exclude list; they run
by name in the leverage pass) — a unit suite that needs
rust-analyzer on PATH would fail every contributor machine that
lacks the estate env.

| # | Test | Acceptance clause it proves |
|---|---|---|
| T1 | Registry: adopted file parses; all 9 descriptors present; elixirls warmup 60_000, elp 30_000, others nil→0; `args` defaults `[]`; in-repo `priv/lsp/registry.json` sha256 == `b00146cd…a47` (the adopted hash, §4). Root resolution: nested file under a tmp tree resolves to the ancestor carrying `Cargo.toml`; `*.rs`-marker and `.git` fallbacks work. | "registry (adopted polyglot config)" |
| T2 | Framer: round-trip encode/feed; two messages in one chunk; one message split across three chunks mid-header and mid-body; header with extra `Content-Type` field; declared length > cap → protocol error. Pure, no processes. | "Port framing" (Content-Length) |
| T3 | **Acceptance test 1 (live, rust-analyzer):** fixture workspace in tmp (tiny Cargo project: `Cargo.toml` + `src/lib.rs`, valid code) built by `LspFixture`; start Lsp tree with the real registry; `Lsp.ensure_server/2` → status transitions `warming → ready`; `Lsp.notify_write`/direct `Workspace.write` (see T4) opens `lib.rs`; **introduce a type error via a host file write** (`Workspace.write/5` with the file's hash, content `let x: u32 = "nope";` in a fn) → poll `Lsp.diagnostics(path)` until the expected rust-analyzer diagnostic (message matches the type mismatch) appears **with `version` equal to the version the sync assigned and `stale: false`**. Deadline-bounded poll (e.g. 120 s), assert on timeout with status dump. | "spawn rust-analyzer against a fixture workspace, introduce a type error via a host file write, observe the diagnostic arrive in the cache with the right version" |
| T4 | Sync hook unit proof (no server): with a stub server registered (a test double GenServer standing in for `Lsp.Server` via the process Registry), `Workspace.edit/5` and `Workspace.write/5` (create + overwrite) each deliver exactly one `file_written` with the post-write bytes; a refused edit (stale hash) delivers none; a write to an unclaimed extension delivers none. Uses the WorkspaceTest setup pattern (tmp `:agent_workspace`). | §4.4 rule 1 (write-path hook) + rule 2 (full content — assert the payload is the entire new content, and versions increment 1, 2, 3 across three writes) |
| T5 | Stat guard (live or stub): open a doc, then modify the file **out of band** (`File.write!` directly — the shell-bypass case, §2.2); the next query-path call (`ensure_fresh`) triggers `didClose`+`didOpen` with the new bytes and a bumped version, and cached diagnostics are marked stale before the resync. | §4.4 rule 3 |
| T6 | **Acceptance test 2 (live):** continue T3's server with two open documents; **kill the server mid-test** — `Process.exit(server_pid, :kill)` on the `Lsp.Server` GenServer (and a variant killing the OS process via `Port.info(os_pid)` + `:os.cmd` kill, proving the port-exit path) → supervisor restarts it (new pid, SupervisionTest pattern) → after ready, both URIs were replayed (`didOpen` observed via the open-set ETS: versions continued, not reset) and diagnostics for both URIs are `stale: true` until the server republishes, then current. | "kill the server mid-test and observe restart + replay" (§4.4 rule 5) |
| T7 | Warmup honesty: with a descriptor whose `warmupTimeoutMs` is set artificially high (fixture registry), a diagnostics/query call during warmup returns the structured `warming_up` result immediately (assert elapsed < call timeout), never blocks and never returns empty-as-clean. Idle: with idle timeout injected at 200 ms (config seam), an untouched server stops via the facade path (F4) and `status/0` shows `cold`; a later query lazily restarts it. | "warmup gating, idle timeout (600 s — injected short in test)" |
| T8 | Containment: a descriptor pointing at a nonexistent command → `ensure_server` returns `{:error, :not_installed}`, no child crash-loops (ServerSupervisor child count stable, host alive). A descriptor pointing at `/bin/cat` (speaks no LSP) → initialize times out bounded, callers get `{:error, :timeout \| :lost}`, the facade and Cache stay alive, and `CosmoHost.Supervisor`/Endpoint pids are unchanged (SupervisionTest assertion style). | Crash containment per Core.Port precedent; SCOPE §5(c) |

`mix test` (full suite) must stay green with `:lsp_live` excluded;
the two live tests are run by name in the PR's leverage pass and
their output pasted as receipts.

---

## 7. PR / leverage-pass checklist (for the coding seat)

1. **Pre-flight:** fresh Realm binding PASS for the Cosmo workspace
   filed before any coding (programme gate); tree-window confirmed
   with the main seat (Cosmo tree queue).
2. **Branch** in the project folder on Texas (no worktree):
   `feat/cosmo-lsp-b1-broker` (name per repo convention; W1/W2 used
   `feat/reported-w1-desk-core` / `feat/reported-w2-state-writes` —
   if the re-port naming still governs, `feat/reported-w?-…` is the
   coordinator's call, flagged here, not decided).
3. **Files:** new — `lib/cosmo_host/lsp.ex`,
   `lib/cosmo_host/lsp/{registry,framer,server,cache,supervisor,sync}.ex`,
   `priv/lsp/registry.json` (verbatim adopted copy, sha256
   `b00146cd045832843a5f8b5b9fbfe0d3ae552a62f844814afef922bb834e6a47`),
   tests per §6. Edited — `lib/cosmo_host/application.ex` (one
   child), `lib/cosmo_host/agent/workspace.ex` (hook, §2.1),
   `config/test.exs` + `test/test_helper.exs` (`:lsp_live` exclude).
4. **Gates:** `mix precommit` alias exists for a reason —
   `compile --warnings-as-errors`, `deps.unlock --unused`, `format`,
   `test`. Plus Credo/Dialyzer are dev/test deps in this repo; run
   what CI runs, no new deps (Jason already present; **no new
   dependency is needed for B1** — flag any urge to add one as a
   design change).
5. **Leverage pass (mandatory, receipts attached):** via the
   custom.cosmo connector helper — `qua_gates_run` over the branch,
   plus `qua_secret_scan` and `qua_supply_chain_check` (a new
   process-spawning surface is exactly what the secret/supply scans
   exist for), and roster reads (`lead_roster_status`,
   `lead_receipt_check`) per the standing brief rule. No receipt, no
   completion claim.
6. **Live-test receipts:** `mix test test/lsp/server_test.exs
   --include lsp_live` output for T3 + T6 pasted into the PR body,
   with the fixture's rust-analyzer toolchain stated
   (`nightly-2026-12-14`).
7. **Merge rule:** standing ruling — merge on all-green CI (review
   leg skipped estate-wide; no 5/5 claimed). Connector allowlist is
   **not** widened in B1 (no new served tools — D5 is B2's gate).
8. **Record:** `.planning/` updated as the wave lands (ROADMAP tick,
   phase summary) and the programme state file refreshed; B0's
   measured language order re-checked against §5 F6 before the PR
   opens — if B0 demoted ElixirLS, nothing in B1 changes (the broker
   is server-agnostic), only the fixture emphasis in T3 does.

---

## 8. Summary of findings that touch the SCOPE §4 design

1. **Write path is a funnel, not a surface** (§2.1): one hook inside
   `CosmoHost.Agent.Workspace` (success exits of `edit/5`, `create/4`,
   `overwrite/7`) covers both the NIF and guest backends. §4.4 rule 1
   stands — hook there, not at the NIF.
2. **Shell/job writes bypass the funnel** (§2.2): §4.4 rule 3's stat
   guard is load-bearing, not an optimisation. No design change;
   the scope text should not be read as "all host writes are hooked".
3. **W3 edit/compute tools don't exist in the tree yet** (§2.4):
   the branch is NIF-only. §4.4's premise is true of today's tree
   via the Workspace funnel alone.
4. **Guest workspaces can't be served** (§2.3): B1 hook no-ops for
   `{:guest, _}` roots. New limitation, recorded.
5. **Core.Port precedent is containment-only** (§5 F1/F2): framing,
   env posture, and message cap all differ for LSP; the prep
   specifies the LSP-correct values.
6. **Registry adopted cleanly** (§4): sha256
   `b00146cd045832843a5f8b5b9fbfe0d3ae552a62f844814afef922bb834e6a47`,
   no field needs editing; broker extras (toolchain pin, enable
   flags) are loader overlays.
