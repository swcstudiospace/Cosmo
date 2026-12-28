# Phase 226 census: what moves to Rust

Requirement BULK-01, step 226.1. Plan: `226-01-PLAN.md`.

## Result

One move is listed: `Workspace.search` in `agent/workspace.ex`, because the measurement below exceeds 2 s. It is not executed here. Every other module outside `trading/` is kept.

## Move criteria (all must hold)

1. Pure or OS-bound work with no process, ledger or provider state.
2. A concrete gain: a memory-safety or performance problem measured in Elixir, or removal of a duplicate of logic that already exists in Rust.
3. Behaviour identical: the module's existing tests pass unchanged, including error text.

## Coverage

149 files: `find cosmo_host/lib/cosmo_host -name '*.ex'` without `trading/`, each listed once below. Taken from the working tree on 2026-12-28 while phases 224, 225, 228 and 226-02 were still being written, so re-run the comparison at the join. `agent/redact.ex` and `native/cosmo_redact` are present.

## Measurement: `Workspace.search`, no match

Tree: 60 text files of 1,000,000 bytes each (80-byte lines, 750,000 lines in total), in a fresh directory under `$TMPDIR` (`/data/administrator/scratch/cosmo-v26/tmp`), with `:agent_workspace` pointed at it. Pattern `no_such_needle_[0-9]+`. Run with `MIX_ENV=test mix run --no-start`. Each run returned `{:ok, "no matches"}` (no "stopped at a limit" note, so neither the 20 s deadline nor a bound was hit), and each tree was removed.

| Run | Elapsed | 1-minute load on 48 cores |
| --- | --- | --- |
| 1 | 6.15 s | not recorded |
| 2 | 6.68 s | not recorded; about 92 before the batch |
| 3 | 4.84 s | not recorded; about 92 before the batch |
| 4 | 12.60 s | about 83 |

The host was oversubscribed, so these times are inflated. Time the same tree again on a quiet host before opening the move plan; at 2 s or less the move is dropped.

The same work done in pieces on the BEAM (60 repeats over one file's content, same loaded host, no file reads):

| Piece | Time |
| --- | --- |
| `lines/1`: split, then copy every line to append `\n` | 1.14 s |
| `:re.run` with the match limit, per line | about 0.71 s |
| `chomp/1`: two `String.trim_trailing` per line | 0.51 s |
| `text?/1`: NUL scan and UTF-8 check | 0.27 s |

So most of the measured cost in these pieces is line handling around the match, not PCRE itself. The move plan should first try removing that copy-then-trim in Elixir, and re-time.

Constraint on any move (criterion 3): `native/cosmo_executor/src/search.rs` uses the `regex` crate with other limits, while the host uses PCRE with a match limit and answers "too costly". Matching must keep accepted patterns and error text, so the existing executor search cannot be substituted as it is.

## Candidates

| Module | Lines | Disposition | Reason |
| --- | --- | --- | --- |
| `cosmo_host/lib/cosmo_host/agent/workspace.ex` | 711 | **move** (`search` only; listed, not done here) | The 2 s threshold is exceeded (measurement below). Only the `search`/glob walk is in scope; a plan of its own, after PR #334 merges (the NIF needs `native.ex`). `splice`/`lines` as used by edits stay: the edit check is already the Rust twin. |
| `cosmo_host/lib/cosmo_host/agent/shown.ex` | 74 | keep | Interval merge over journal maps; marshalling exceeds the work. |
| `cosmo_host/lib/cosmo_host/agent/journal/file.ex` | 608 | keep | Frame header and recovery scan are already NIFs (`journal_header`, `journal_scan`); what remains is files, leases and Jason. |
| `cosmo_host/lib/cosmo_host/agent/compaction.ex` | 216 | keep | Pure transforms of BEAM maps; no measured cost. |
| `cosmo_host/lib/cosmo_host/agent/history.ex` | 189 | keep | Pure lookup over journal maps; no measured cost. |
| `cosmo_host/lib/cosmo_host/safe_text.ex` | 843 | keep | Binary matching is memory-safe, and it runs on error paths, so it must not depend on a NIF being loaded. |
| `cosmo_host/lib/cosmo_host/gate_failures.ex` | 130 | keep | Regex parsing of runner output; PCRE is bounded; no gain. |
| `cosmo_host/lib/cosmo_host/learning/words/parser.ex` | 241 | keep | Small pure text rules, no hot path. |
| `cosmo_host/lib/cosmo_host/learning/content_policy.ex` | 57 | keep | Small pure text rules, no hot path. |
| `cosmo_host/lib/cosmo_host/cognitiveos/kernel.ex` | 359 | keep | Exact arithmetic uses BEAM bignums; a port adds a bignum dependency and risks the guard. |
| `cosmo_host/lib/cosmo_host/cognitiveos/canonical.ex` | 74 | keep | Canonical bytes of the exact values above; hashing is `:crypto`; same guard. |
| `cosmo_host/lib/cosmo_host/board/logic.ex` | 199 | keep | The W3 console design §2.1 ports the board to Elixir. |
| `cosmo_host/lib/cosmo_host/board/chain.ex` | 159 | keep | Same design; the hashing uses `:crypto`, so there is no gain. |
| `cosmo_host/lib/cosmo_host/agent/guests/files.ex` | 90 | keep | Already an adapter to the Rust executor. |
| `cosmo_host/lib/cosmo_host/agent/redact.ex` | 14 | keep | NIF stub of `native/cosmo_redact`; the logic is already Rust. |

## Rows of their own

| Module | Lines | Disposition | Reason |
| --- | --- | --- | --- |
| `cosmo_host/lib/cosmo_host/dispatch.ex` | 2762 | keep | Originates work orders: provider and ledger state throughout (fails criterion 1). |
| `cosmo_host/lib/cosmo_host/kept_tools.ex` | 1845 | keep | The kept-tool surface: processes, the process dictionary and host state (fails criterion 1). |

## Stateful processes and supervision: keep

Each owns a process, a supervision tree or live per-session state (fails criterion 1).

```text
cosmo_host/lib/cosmo_host/agent.ex
cosmo_host/lib/cosmo_host/agent/curator.ex
cosmo_host/lib/cosmo_host/agent/goals.ex
cosmo_host/lib/cosmo_host/agent/graph/memory.ex
cosmo_host/lib/cosmo_host/agent/guests/guests.ex
cosmo_host/lib/cosmo_host/agent/guests/keeper.ex
cosmo_host/lib/cosmo_host/agent/guests/reaper.ex
cosmo_host/lib/cosmo_host/agent/guests/runner.ex
cosmo_host/lib/cosmo_host/agent/jobs.ex
cosmo_host/lib/cosmo_host/agent/journal/memory.ex
cosmo_host/lib/cosmo_host/agent/learning.ex
cosmo_host/lib/cosmo_host/agent/memory.ex
cosmo_host/lib/cosmo_host/agent/recovery.ex
cosmo_host/lib/cosmo_host/agent/reviver.ex
cosmo_host/lib/cosmo_host/agent/scheduler.ex
cosmo_host/lib/cosmo_host/agent/session.ex
cosmo_host/lib/cosmo_host/agent/supervisor.ex
cosmo_host/lib/cosmo_host/agent/warden.ex
cosmo_host/lib/cosmo_host/application.ex
cosmo_host/lib/cosmo_host/connections.ex
cosmo_host/lib/cosmo_host/connections/client.ex
cosmo_host/lib/cosmo_host/connections/supervisor.ex
cosmo_host/lib/cosmo_host/continuum/node.ex
cosmo_host/lib/cosmo_host/continuum/reconciler.ex
cosmo_host/lib/cosmo_host/dispatch_wait.ex
cosmo_host/lib/cosmo_host/learning/episodes.ex
cosmo_host/lib/cosmo_host/metrics.ex
cosmo_host/lib/cosmo_host/readiness.ex
cosmo_host/lib/cosmo_host/tracing.ex
```

## Ledger, store and plane clients: keep

Each reads or writes ledger, store, journal or plane state, or decides what is written there (fails criterion 1).

```text
cosmo_host/lib/cosmo_host/agent/graph.ex
cosmo_host/lib/cosmo_host/agent/graph/harness.ex
cosmo_host/lib/cosmo_host/agent/journal.ex
cosmo_host/lib/cosmo_host/agent/journal/audit.ex
cosmo_host/lib/cosmo_host/agent/journal/lease.ex
cosmo_host/lib/cosmo_host/agent/journal/ledger.ex
cosmo_host/lib/cosmo_host/agent/journal/tee.ex
cosmo_host/lib/cosmo_host/board.ex
cosmo_host/lib/cosmo_host/board/flow.ex
cosmo_host/lib/cosmo_host/board/ledger.ex
cosmo_host/lib/cosmo_host/cognitiveos.ex
cosmo_host/lib/cosmo_host/cognitiveos/runtime.ex
cosmo_host/lib/cosmo_host/cognitiveos/store.ex
cosmo_host/lib/cosmo_host/cognitiveos/tables.ex
cosmo_host/lib/cosmo_host/connections/continuum.ex
cosmo_host/lib/cosmo_host/console.ex
cosmo_host/lib/cosmo_host/continuum.ex
cosmo_host/lib/cosmo_host/continuum/driver.ex
cosmo_host/lib/cosmo_host/continuum/flow.ex
cosmo_host/lib/cosmo_host/continuum/ledger.ex
cosmo_host/lib/cosmo_host/data_mesh.ex
cosmo_host/lib/cosmo_host/data_mesh/certifier.ex
cosmo_host/lib/cosmo_host/data_mesh/registry.ex
cosmo_host/lib/cosmo_host/event_currents.ex
cosmo_host/lib/cosmo_host/event_currents/checkpoint.ex
cosmo_host/lib/cosmo_host/event_currents/registry.ex
cosmo_host/lib/cosmo_host/forge.ex
cosmo_host/lib/cosmo_host/forge/registry.ex
cosmo_host/lib/cosmo_host/forge/runs.ex
cosmo_host/lib/cosmo_host/forge/store.ex
cosmo_host/lib/cosmo_host/harness.ex
cosmo_host/lib/cosmo_host/harness/relay.ex
cosmo_host/lib/cosmo_host/learning.ex
cosmo_host/lib/cosmo_host/learning/inventory.ex
cosmo_host/lib/cosmo_host/learning/land_guard.ex
cosmo_host/lib/cosmo_host/learning/lessons.ex
cosmo_host/lib/cosmo_host/learning/moments.ex
cosmo_host/lib/cosmo_host/learning/session_review.ex
cosmo_host/lib/cosmo_host/learning/store.ex
cosmo_host/lib/cosmo_host/learning/suggest.ex
cosmo_host/lib/cosmo_host/learning/words.ex
cosmo_host/lib/cosmo_host/telemetry.ex
cosmo_host/lib/cosmo_host/workpool.ex
```

## Provider, network, subprocess and file adapters: keep

The work is I/O with a provider, a network peer, a child process or the host's files; a NIF or port would move the I/O, not remove a problem (fails criteria 1 and 2).

```text
cosmo_host/lib/cosmo_host/agent/core/port.ex
cosmo_host/lib/cosmo_host/agent/guests/client.ex
cosmo_host/lib/cosmo_host/agent/guests/nomad.ex
cosmo_host/lib/cosmo_host/agent/planning.ex
cosmo_host/lib/cosmo_host/agent/policy/rules.ex
cosmo_host/lib/cosmo_host/agent/provider/muse.ex
cosmo_host/lib/cosmo_host/agent/verifier.ex
cosmo_host/lib/cosmo_host/boot_check.ex
cosmo_host/lib/cosmo_host/connections/core.ex
cosmo_host/lib/cosmo_host/connections/exec.ex
cosmo_host/lib/cosmo_host/connections/realm.ex
cosmo_host/lib/cosmo_host/connections/substrate.ex
cosmo_host/lib/cosmo_host/connections/swarm.ex
cosmo_host/lib/cosmo_host/connections/swarm_ops.ex
cosmo_host/lib/cosmo_host/connections/ultrathink.ex
cosmo_host/lib/cosmo_host/desk_core.ex
cosmo_host/lib/cosmo_host/forge/sandbox.ex
cosmo_host/lib/cosmo_host/forge/trial.ex
cosmo_host/lib/cosmo_host/forge/verifier.ex
cosmo_host/lib/cosmo_host/learning/moments/realm_pull.ex
cosmo_host/lib/cosmo_host/session_provider.ex
cosmo_host/lib/cosmo_host/skills.ex
cosmo_host/lib/cosmo_host/soul.ex
cosmo_host/lib/cosmo_host/wanda_client.ex
```

## Agent tools and hooks: keep

Tool definitions and hook callbacks over session state and the engine's Elixir behaviours; no measured cost and no Rust duplicate.

```text
cosmo_host/lib/cosmo_host/agent/guards/budget.ex
cosmo_host/lib/cosmo_host/agent/guards/plan_mode.ex
cosmo_host/lib/cosmo_host/agent/guards/plan_open.ex
cosmo_host/lib/cosmo_host/agent/guards/policy.ex
cosmo_host/lib/cosmo_host/agent/guards/stall.ex
cosmo_host/lib/cosmo_host/agent/guards/verify.ex
cosmo_host/lib/cosmo_host/agent/hook.ex
cosmo_host/lib/cosmo_host/agent/hooks.ex
cosmo_host/lib/cosmo_host/agent/tools.ex
cosmo_host/lib/cosmo_host/agent/tools/ask.ex
cosmo_host/lib/cosmo_host/agent/tools/builtin.ex
cosmo_host/lib/cosmo_host/agent/tools/delegate.ex
cosmo_host/lib/cosmo_host/agent/tools/history.ex
cosmo_host/lib/cosmo_host/agent/tools/memory.ex
cosmo_host/lib/cosmo_host/agent/tools/plan.ex
cosmo_host/lib/cosmo_host/agent/tools/session_search.ex
cosmo_host/lib/cosmo_host/agent/tools/shell.ex
cosmo_host/lib/cosmo_host/agent/tools/superpose.ex
cosmo_host/lib/cosmo_host/agent/tools/workspace.ex
```

## Rust already behind them: keep

The decision or the logic is already in a Rust crate; the module is its stub, interface or record wrapper.

```text
cosmo_host/lib/cosmo_host/agent/core.ex
cosmo_host/lib/cosmo_host/agent/core/nif.ex
cosmo_host/lib/cosmo_host/continuum/machine.ex
cosmo_host/lib/cosmo_host/native.ex
```

## Pure logic, judged against the move criteria: keep

Pure transforms of BEAM terms or short text on no hot path: no measured memory-safety or performance problem and no copy of logic that exists in Rust (fails criterion 2).

```text
cosmo_host/lib/cosmo_host/agent/effort.ex
cosmo_host/lib/cosmo_host/agent/frame.ex
cosmo_host/lib/cosmo_host/agent/policy.ex
cosmo_host/lib/cosmo_host/agent/preparation.ex
cosmo_host/lib/cosmo_host/agent/provider.ex
cosmo_host/lib/cosmo_host/agent/provider/prompt.ex
cosmo_host/lib/cosmo_host/agent/provider/scripted.ex
cosmo_host/lib/cosmo_host/agent/words.ex
cosmo_host/lib/cosmo_host/forge/spec.ex
cosmo_host/lib/cosmo_host/learning/boundaries.ex
cosmo_host/lib/cosmo_host/learning/efficacy.ex
cosmo_host/lib/cosmo_host/learning/outcome.ex
cosmo_host/lib/cosmo_host/wanda_client/delegation.ex
```

## Excluded

| Path | Disposition | Reason |
| --- | --- | --- |
| `cosmo_host/lib/cosmo_host/trading/**` | excluded, not judged | Owner guard on trading code. |
