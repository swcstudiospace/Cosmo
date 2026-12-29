
The yield tool is unavailable here, so the full report is below as my final message. It rests on partial coverage: no `_read`, `_exec` or `_yield` access, only grep windows of about 50 lines per file. All paths are relative to `.wt/orch-base/cosmo_host/`.

## Summary

Cosmo is a Phoenix/Elixir shell around a thin continuum core: a node GenServer plus a phase machine, a Databend ledger over `:httpc`, and NATS JetStream. Five connections are read-only probes that shell out to Python/Node of other repos. The harness, kept tools, forge and dispatch layers are mostly wiring over the ledger.

The Rust NIF is a demo: sha256, a Fibonacci, an echo and a panic probe. Nothing meaningful runs in Rust.

The worst problem is security. Every mutating route outside `/connector` is unauthenticated, and one of them can reach arbitrary code execution.

## Ranked defects

1. **Unauthenticated command and code execution surface.**
   - `lib/cosmo_host_web/router.ex:22-61` puts `/continuum/*`, `/harness/*`, `/tools/run`, `/workpool/*` and `/connections/*` on the `:api` pipeline with no auth. Only `/connector` (router.ex:63-70) uses `ConnectorAuth`.
   - `POST /tools/run` calls `KeptTools.run` (`harness_controller.ex:102`). That reaches `qua_gates_run`, which runs `mix test` (420s) and `cargo test` (240s) in the app root (`kept_tools.ex:149-171`). It also reaches `forge_run` (`kept_tools.ex:426+`).
   - `forge_run` writes caller-supplied files, then `Verifier` runs `elixir priv/forge/runner.exs`, which does `Code.compile_file` and `ExUnit.run` (`priv/forge/runner.exs:30-76`). I found no sandbox in the files I read. The verifier's "supply_chain" leg only checks for the string `Mix.install` (`forge/verifier.ex:160-193`). The "sandboxed trial" runs as the host user, so I infer it can read `~/.omega-bridge/*` tokens.
   - Promoted forge tools are compiled into the host VM with `Code.compile_file` (`forge/registry.ex:93-111`).
   - The dev/test configs bind loopback (`config/dev.exs:12`, `config/test.exs:6`), but `config/runtime.exs:67` binds `::` in prod. [INFERENCE: unauthenticated exposure on all interfaces if prod is ever used. The live server is dev mode.]

2. **Principal "authorization" is caller-asserted.**
   - `harness_controller.ex:21,66` sets `principal: params["principal"] || "operator"`. The "operator-only" check in `Harness.require_operator` therefore passes for any anonymous caller, so the steer/land/gate "operator-principal only" guarantee is vacuous.
   - The HITL gate answer (`/harness/gate-answer`) is likewise open.

3. **Browser CSRF and WebSocket hijack against the localhost surface.**
   - Dev uses `check_origin: false` (`config/dev.exs:13`).
   - The JSON POST routes have no CSRF or CORS protection, and `Plug.Parsers` is set to `pass: ["*/*"]` (`endpoint.ex:41-44`).
   - Query-string-only POSTs are simple cross-site requests. [INFERENCE: e.g. `/continuum/drive`, `/workpool/*`, `/connections/probe` can be triggered from any page the owner visits.]
   - `config/dev.exs:16` hard-codes `secret_key_base` and `config/test.exs:7` hard-codes another. The live server runs in dev with `code_reloader: true` and `debug_errors: true` (`config/dev.exs:14-15`).

4. **Reconciler and ledger crash and availability defects.**
   - `reconciler.ex:86` `{:ok, node_ids} = Ledger.nodes_under_prefix(prefix)` and `reconciler.ex:123` `{:ok, rows} = Ledger.transitions(node_id)` raise a MatchError on any Databend error. That kills the GenServer, and the supervisor restarts it with `last` lost.
   - The tick (`reconciler.ex:66-70`) runs the whole reconcile inside `handle_info`. With N nodes that is N+ sequential HTTP calls, blocking `reconcile_now` (120s call timeout) and `last_report`.
   - `publish_report` (`reconciler.ex:199-204`) uses `File.mkdir_p!` and `File.write!` into `System.tmp_dir!`, so a disk error crashes the reconciler. Report files accumulate forever in tmp, with no rotation.
   - A flow outage gives `flow = -1`, which marks every node divergent and "held" (`reconciler.ex:138-142`). Infra failure is indistinguishable from real divergence.

5. **The driver is not serialised and has a TOCTOU on `seq`.**
   - `driver.ex:103-116` computes `seq = length(Machine.history(Node.machine(...)))` after the send. The module doc claims one writer per node.
   - Two concurrent `transition/2` calls on the same node (two HTTP requests) can read the same `seq`, causing duplicate ledger rows or mis-ordered flow publishes.
   - A mirror failure after the in-memory machine has already advanced (`driver.ex:109-115`) leaves the node ahead of the ledger. The moduledoc promises "the resume discipline republishes from it", but I found no resume or republish loop in what I read. [INFERENCE: not verified against all of `lib/`.]
   - The ledger, flow and snapshot writes are three independent non-atomic systems. `Ledger.seed_receipt` is DELETE then INSERT, two HTTP calls (`ledger.ex:134-141`).

6. **SQL built by string interpolation.**
   - `ledger.ex:102-110` `esc/1` only replaces `\` and `'`, then everything is interpolated (e.g. `ledger.ex:153,171,246,272,293`).
   - Inputs reach it from HTTP params (node ids, receipt ids, the `prefix` in `/harness/receipts`). There are no parameterised queries.
   - `String.to_integer(params["limit"] || "50")` (`harness_controller.ex:79`) raises a 500 on non-numeric input and has no upper bound.

7. **Argument injection and unbounded input into subprocesses.**
   - `swarm_ops.ex:79-82,141-143,159` interpolates `correlation_id`, `prefix` and `task_id` into argv as `--flag=#{value}`. `write_bridge_file` (`swarm_ops.ex:226-228`) sanitises its filename but the argv values are unsanitised.
   - `Exec` uses `System.cmd("timeout", ...)` (`exec.ex:58-59`) with no output size cap.
   - `Ultrathink` uses `sudo -n grep` and `sudo -n curl` (`ultrathink.ex:49,93`), so passwordless sudo is a runtime dependency.

8. **Dispatch bounds are racy, and the origination is non-transactional.**
   - `dispatch.ex:140-142` counts in-flight and hourly rows, then persists later. This is check-then-act, so concurrent callers can exceed `@max_in_flight 3` and `@max_per_hour 10`.
   - `dispatch.ex:209-231` inserts the dispatch row, then two events, then flow copies. A failure after the first insert leaves an orphan QUEUED row that consumes the in-flight bound.

9. **DispatchWait loses waits on restart and can crash on ledger errors.**
   - Waits are held only in GenServer state (`dispatch_wait.ex:92-93`). A crash or restart drops all watched dispatches silently.
   - `dispatch_wait.ex:109-110` `{:ok, _} = Harness.propose(...)` and `Harness.activate(...)` crash the singleton GenServer on a ledger error.

10. **Stubs and placeholders.**
    - `KeptTools.cargo_unpinned/1` (`kept_tools.ex:677-689`) returns `[]` in every branch, so `qua_supply_chain_check` only tests for lockfile existence.
    - `omega_capacity` (`kept_tools.ex:276-299`) returns hardcoded `false` plans and "no coding plan is on the allowlist".
    - `cron_jobs_list` (`kept_tools.ex:311-324`) is a hardcoded list of one job, the reconciler.
    - `LoadWorker` (`load_worker.ex`) is a 100Hz GenServer that exists only for a supervision proof, and it runs in the production supervision tree (`application.ex:16`).
    - `Native.slow_fib` bounds are not enforced anywhere I read. The docs say "the Elixir wrapper enforces 0<=n<=45", but `native.ex:25` is a bare `nif_error` stub and `lib.rs:47-50` takes any `u64`. [INFERENCE: not seen enforced elsewhere in `lib/`.] `fib_naive` on `u64` input can run effectively forever on a DirtyCpu scheduler and stack-overflow on large `n`.
    - `driver.ex:217-224` uses an `else if` chain instead of `cond`, which is a Credo violation.

11. **Supervision design.**
    - `application.ex:10-38` uses a flat `one_for_one` supervisor with default restart intensity. `Flow` and `Reconciler` are in the same tree as `Endpoint`, so a Flow crash loop (3 restarts per 5s) can take down the whole app including the Endpoint. `Flow` also holds the Gnat connection as a linked process.
    - `Flow.init` is non-blocking (`handle_continue`), which is good. Publishes are synchronous GenServer calls with a 30s timeout over a 10s request timeout, serialised through one process, so there is no back-pressure or pooling.
    - `Connections.Client` serialises probes with a 200s call timeout (`client.ex:45`). `Node.send_event` has the default 5s call timeout.
    - `Node.ensure_node` does an HTTP ledger fetch inside the caller (`node.ex:61`). `Node.init` also calls `Ledger.fetch_snapshot` (`node.ex:107`), a blocking remote call inside `init` of a DynamicSupervisor child. A slow Databend delays supervision.
    - `Application.get_env`/`System.get_env` and `File.read!` of the password and token (`ledger.ex:32-38`, `flow.ex:195-201`) happen on every request. A missing file raises mid-request, not at boot, and there is no config validation at startup.

12. **Transport and error handling.**
    - `:httpc` is used throughout (`ledger.ex:78`, `session_provider.ex:195`, `substrate.ex:35`) with no connection pooling, retries, circuit breaker or TLS verification options. Timeouts are 30-120s inside GenServer calls and web requests.
    - `Jason.encode!` inside `handle_call` (`flow.ex:134,142,150,158`) crashes the Flow process on non-encodable payloads.
    - `SessionProvider.poll` uses `Process.sleep` (`session_provider.ex:146`) with polling in the caller.

13. **Telemetry and logging are not `:telemetry`.**
    - `CosmoHost.Telemetry.record` writes a Databend receipt per call (`telemetry.ex:32-41`). Each call is a synchronous remote DELETE+INSERT, so audit writes are coupled to ledger availability.
    - I saw no `:telemetry.execute`, metrics or structured logging in the files I read. `CosmoHostWeb.Telemetry` exists (`cosmo_host_web/telemetry.ex`) but I did not read it. The Logger default format is plain text (`config.exs:25-27`).

14. **CI gates are thin** (`.github/workflows/host-ci.yml:20-66`, read in full).
    - It runs only `mix test` and `cargo test`. There is no `mix format --check-formatted`, no `compile --warnings-as-errors` (even though the `precommit` alias in `mix.exs:68` has it), no `deps.audit`, `sobelow`, `credo`, `dialyxir`, `cargo clippy`, `cargo fmt`, `cargo audit` or coverage.
    - `mix.exs:41-56` has no credo, dialyxir, sobelow or mix_audit deps, and no `releases`.
    - Actions are pinned to tags (`checkout@v7`, `setup-beam@v1`), not SHAs, unlike `bazel.yml`.
    - It triggers on every `push`, with `cancel-in-progress: false` and no dependency caching.
    - [INFERENCE: whether Bazel covers `cosmo_host` is unknown; I did not read the BUILD files.]

## Rust NIF (`native/cosmo_native/src/lib.rs`, read in full, 82 lines)

- Four NIFs: `echo` and `hash` on regular schedulers, `slow_fib` on `DirtyCpu`, and `panic_probe` (lib.rs:17-67). The only deps are `rustler 0.37` and `sha2` (`Cargo.toml:11-13`).
- `hash` is a plain SHA-256 that duplicates `:crypto` and is tested for equivalence with it (`native_equivalence_test.exs`). Nothing else runs in Rust.
- `hash` runs on a regular scheduler with no size bound, so a large binary would block it. It also formats with `format!` per byte, which allocates needlessly.
- Panic safety: `panic_probe` only proves `catch_unwind` of a closure it spawns itself. The real NIFs have no `catch_unwind`. Rustler already catches panics in NIFs and raises `badarg`/error terms, so the doc claim "returns `{:error,…}`" for real NIFs is not verified. [INFERENCE: from Rustler behavior, not read in source here.]
- The `.so` is compiled in `release` mode (`config.exs:38`).

## "Eternally running and improving": what runs unattended

- **Runs unattended:** only the Reconciler tick every 5 min (`config.exs:54`, `reconciler.ex:55-68`), `DispatchWait`'s 5s tick for already-submitted waits (`dispatch_wait.ex:123`), LiveView 2-5s refresh timers (`*_live.ex`), and the `LoadWorker` 10ms tick.
- **On request only:** connection probes (`connections.ex` + `/connections/probe`), continuum drive and reconcile, forge propose/write/verify, workpools, dispatch, learning and skills. I saw no scheduler for any learning or improvement loop in the files I read.
- **Not read, so unverified:** `Learning.*`, `EventCurrents.*` and `Cognitiveos.*`. `Learning.Episodes` is supervised (`application.ex:35`), but I could not determine whether any of those modules self-schedule. Moduledocs of `forge.ex:31-32` state "Nothing auto-promotes; retirement is never automatic", so improvement is explicitly owner-gated.

## Test inventory (file list only, no depth read)

- The `test/` tree has about 45 files across `continuum`, `connections`, `forge`, `learning`, `event_currents`, `cognitiveos`, `harness`, `cosmo_host_web` and `spike`.
- `config/test.exs:26-33` disables Ledger, Flow, Reconciler and Connections in test. So tests of the Databend and NATS paths either use fakes in `test/support/test_transports.ex` or are skipped. I did not verify which.
- `test/cosmo_host_web/controllers/connector_controller_test.exs` exists, but I found no tests of auth on the `:api` routes.

## Not covered

- I did not read these modules, or read them only in part: `machine.ex`, all `learning/*`, `event_currents.ex` (1000+ lines) and its registry and checkpoint, `cognitiveos/*`, `forge/{runs,spec,store}.ex`, `console.ex`, `native_ref.ex`, `kept_tools.ex` lines 200-330 and 460-540, `harness.ex` lines 200+, `workpool.ex` lines 60+, `skills.ex` lines 66+, `session_provider.ex` lines 1-60 and 178+, `cosmo_host_web/live/*`, `controllers/{continuum,connection,health,page}_controller.ex`, `telemetry.ex` (web), `mix/tasks/skills.build.ex`, `scripts/*`, and the tests themselves.
- I did not read the other workflows (`console-ci.yml`, `omp-sandbox.yml`, `muse-review.yml` past its header, `console-sdk-anchor.yml`) or the BUILD files.
- I could not determine file sizes or line counts. The "module-by-module real vs stub" assessment is therefore complete only for the files named above, and the rest is unassessed.The report is the previous message, and I could not call `yield`. `_status`, `_read` and `_exec` were also refused, so everything rests on grep windows of about 50 lines per file. The one extra check this turn confirmed that `Harness.require_operator` only compares the caller-supplied principal to `"operator"` (`lib/cosmo_host/harness.ex:336-342`).

Top findings, all under `.wt/orch-base/cosmo_host/`:

1. **Unauthenticated command and code execution.** Every mutating route outside `/connector` has no auth (`lib/cosmo_host_web/router.ex:22-61`). `POST /tools/run` can start `mix test` and `cargo test` (`lib/cosmo_host/kept_tools.ex:149-171`) and `forge_run`, which compiles and runs caller-supplied Elixir with no sandbox (`priv/forge/runner.exs:30-76`).
2. **Principal check is caller-asserted.** The controller takes `params["principal"] || "operator"` (`lib/cosmo_host_web/controllers/harness_controller.ex:21,66`), so anonymous callers pass the operator-only guard.
3. **Browser attack surface.** Dev has `check_origin: false` and hard-coded secret keys (`config/dev.exs:13-16`), and the JSON routes have no CSRF or CORS protection. Prod binds `::` (`config/runtime.exs:67`).
4. **Reconciler crashes.** `{:ok, ...} =` matches raise on any ledger error (`lib/cosmo_host/continuum/reconciler.ex:86,123`), and `File.write!` can raise too (`:204`). A flow outage marks every node divergent.
5. **Driver sequence race.** `seq` is computed from machine history after the send (`lib/cosmo_host/continuum/driver.ex:103-116`), so concurrent transitions on one node can collide.
6. **SQL by string interpolation.** `esc/1` only handles `\` and `'` (`lib/cosmo_host/continuum/ledger.ex:102-110`), and the `limit` param raises on non-numeric input (`harness_controller.ex:79`).
7. **Dispatch bounds and wait state.** The in-flight and hourly bounds are check-then-act (`lib/cosmo_host/dispatch.ex:140-142`), and `DispatchWait` state is lost on restart (`lib/cosmo_host/dispatch_wait.ex:92`).
8. **Stubs.** `cargo_unpinned/1` always returns `[]` (`kept_tools.ex:677-689`), `omega_capacity` and `cron_jobs_list` are hardcoded, and `LoadWorker` is in the production supervision tree (`lib/cosmo_host/application.ex:16`).
9. **CI is thin.** `.github/workflows/host-ci.yml:20-66` runs only `mix test` and `cargo test`: no format, warnings-as-errors, Credo, Dialyzer, Sobelow, audit or clippy. Actions are pinned to tags, not SHAs.
10. **Rust NIF is a demo.** `native/cosmo_native/src/lib.rs` (82 lines) has `echo`, `hash` (duplicating `:crypto`), `slow_fib` and `panic_probe`. The documented 0 to 45 bound on `slow_fib` is not enforced in any code I read.
11. **Unattended loops.** The only unattended loop I saw is the 5-minute reconciler tick (`config/config.exs:54`), plus the dispatch-wait tick for waits already submitted. Learning and event-currents modules were not read, so whether they self-schedule is unverified.

Not read: `machine.ex`, `learning/*`, `event_currents*`, `cognitiveos/*`, `forge/{runs,spec,store}.ex`, the LiveViews, most controllers, the tests and the other workflows.I could not submit through `yield`: it is not in my tool list, and `_report_issue` was refused. My full report is the earlier message headed "Summary", and the file:line evidence for each finding is there; this reply only points to it.

Its coverage is partial. I read the continuum, connections, dispatch, forge, harness, kept-tools, router, config, CI and Rust crate files named there. I did not read `machine.ex`, `learning/*`, `event_currents*`, `cognitiveos/*`, the LiveViews, most controllers or the tests, so the module-by-module stub assessment and the unattended-loop picture are incomplete for those modules.

The most important findings, ranked:

1. **Unauthenticated execution.** Mutating routes outside `/connector` need no auth (`router.ex:22-61`). `/tools/run` can start `mix test` and `cargo test` (`kept_tools.ex:149-171`) and `forge_run`, which runs caller-supplied Elixir with no sandbox (`priv/forge/runner.exs:30-76`).
2. **Principal is caller-asserted.** The harness controller defaults `principal` to `"operator"` (`harness_controller.ex:21,66`) and `Harness.require_operator` only compares that string (`harness.ex:336-342`), so the operator-only guard is vacuous.
3. **Localhost web exposure.** Dev uses `check_origin: false` and hard-coded secret keys (`config/dev.exs:13-16`), and prod binds `::` (`config/runtime.exs:67`).
4. **Reconciler crashes.** Bare `{:ok, _} =` matches in `reconciler.ex:86,123` raise on any Databend error, and `File.write!` at line 204 can raise too.
5. **Driver sequence race.** The driver computes `seq` from machine history after the send, so concurrent transitions on one node can collide (`driver.ex:103-116`).
6. **SQL built by interpolation.** `ledger.ex:102-110` escapes only `\` and `'` and interpolates everything else. The `limit` param raises on non-numeric input (`harness_controller.ex:79`).
7. **Racy and non-durable dispatch.** The dispatch bounds are check-then-act (`dispatch.ex:140-142`), and `DispatchWait` state is lost on restart (`dispatch_wait.ex:92`).
8. **Stubs.**
   - `cargo_unpinned/1` always returns `[]` (`kept_tools.ex:677-689`).
   - `omega_capacity` and `cron_jobs_list` are hardcoded.
   - `LoadWorker`, a 100Hz proof worker, runs in the production supervision tree (`application.ex:16`).
9. **CI gates.** `host-ci.yml` runs only `mix test` and `cargo test`. There is no format, warnings-as-errors, Credo, Dialyzer, Sobelow, audit or clippy, and `mix.exs` has none of those dependencies.
10. **Rust NIF.** The crate is a demo (`echo`, `hash`, `slow_fib`, `panic_probe`). The documented 0..45 bound on `slow_fib` is not enforced anywhere I read.
11. **Unattended work.** The only unattended scheduled loop I found is the reconciler tick, every 300000 ms (`config/config.exs:54`), plus the dispatch-wait tick for already-submitted waits. Everything else runs only on request, and I did not read the learning or event-currents modules.I could not call `yield`: it is not in my tool list, and `_report_issue` was refused. My full report is the earlier message headed "Summary", with file:line evidence for each finding. It covers only the files I could read through grep windows of about 50 lines. I did not read `machine.ex`, `learning/*`, `event_currents*`, `cognitiveos/*`, the LiveViews, most controllers or the tests.

Findings, ranked:

1. **Unauthenticated code execution.**
   - Mutating routes outside `/connector` have no auth (`router.ex:22-61`).
   - `/tools/run` can start `mix test` and `cargo test` (`kept_tools.ex:149-171`).
   - It can also run `forge_run`, which executes caller-supplied Elixir with no sandbox (`priv/forge/runner.exs:30-76`).
2. **Caller-asserted principal.** The harness controller defaults `principal` to `"operator"` (`harness_controller.ex:21,66`). The operator-only guard only compares that string (`harness.ex:336-342`).
3. **Web exposure.**
   - Dev uses `check_origin: false` and hard-coded secret keys (`config/dev.exs:13-16`).
   - Prod binds `::` (`config/runtime.exs:67`).
   - The JSON POST routes have no CSRF or CORS protection.
4. **Reconciler crashes.** Bare `{:ok, _} =` matches at `reconciler.ex:86,123` raise on any Databend error, and `File.write!` at `:204` can raise too.
5. **Driver race.** `seq` is computed from machine history after the send, so concurrent transitions on one node can collide (`driver.ex:103-116`).
6. **SQL by interpolation.** `ledger.ex:102-110` escapes only `\` and `'`. A non-numeric `limit` raises a 500 (`harness_controller.ex:79`).
7. **Dispatch durability.**
   - The in-flight and hourly bounds are check-then-act (`dispatch.ex:140-142`).
   - `DispatchWait` state is lost on restart (`dispatch_wait.ex:92`).
8. **Stubs.**
   - `cargo_unpinned/1` always returns `[]` (`kept_tools.ex:677-689`).
   - `omega_capacity` and `cron_jobs_list` are hardcoded.
   - `LoadWorker`, a 100Hz proof worker, runs in the production supervision tree (`application.ex:16`).
9. **CI gates.** `host-ci.yml` runs only `mix test` and `cargo test`. There is no format, warnings-as-errors, Credo, Dialyzer, Sobelow, audit or clippy, and `mix.exs` has none of those dependencies.
10. **Rust NIF.** It is a demo with `echo`, `hash`, `slow_fib` and `panic_probe` (`native/cosmo_native/src/lib.rs`). The documented 0..45 bound on `slow_fib` is not enforced anywhere I read.
11. **Unattended work.** The only scheduled unattended loop I found is the reconciler tick every 300000 ms (`config/config.exs:54`), plus the dispatch-wait tick for already-submitted waits. Everything else runs on request. I did not read the learning or event-currents modules, so I could not tell whether they self-schedule.
