# Board parity check (console migration T1, T2)

Run on Texas against a real export. Record the results below and in the PR.
Every step here touches live board data or the live plane, so each run needs
the owner's consent first.

## Import procedure (T1)

1. On the Muse VM, call the console's own `exportSpaceData` action as the
   owner (DP3: never read `app.db` directly). Save the response as
   `export.json` and copy it to Texas. It holds the full programme record:
   keep it out of the repo and delete it afterwards.
2. In the Space, run `verifyChain` for every task with a chain and note
   which ones return `ok`.
3. In `cosmo_host/`: `mix board.import /path/to/export.json`. The session
   role (`omega_plane`) needs `CREATE TABLE` in `kanbanos_bridge` on the
   first run. Run it a second time: every table must report
   `0 inserted, 0 updated, ... 0 deleted`.
4. Compare the export with `Board` reads (`mix run --no-start` would not
   have the HTTP client, so start `:inets` first):

   ```sh
   EXPORT=/path/to/export.json mix run --no-start -e '
   {:ok, _} = Application.ensure_all_started(:inets)
   {:ok, _} = Application.ensure_all_started(:crypto)
   data = System.fetch_env!("EXPORT") |> File.read!() |> Jason.decode!()
   data = data["export"] || data
   {:ok, tasks} = CosmoHost.Board.list_tasks()
   IO.puts("tasks: export=#{length(data["tasks"])} board=#{length(tasks)}")
   waves = Enum.group_by(data["waves"], & &1["taskId"])
   by_id = Map.new(tasks, &{&1.id, &1})

   for t <- data["tasks"] do
     ws = Map.get(waves, t["id"], [])
     want = Enum.frequencies_by(ws, & &1["status"])
     {:ok, got} = CosmoHost.Board.get_task(t["id"])
     have = Enum.frequencies_by(got.waves, & &1.status)

     # listTasks semantics (actions.ts deriveStatus), from the export alone.
     total = length(ws)
     done = Map.get(want, "done", 0)

     status =
       cond do
         t["statusOverride"] -> t["statusOverride"]
         total > 0 and done == total -> "done"
         Map.get(want, "blocked", 0) > 0 -> "blocked"
         Map.get(want, "running", 0) > 0 or done > 0 -> "running"
         true -> "waiting"
       end

     if want != have or status != by_id[t["id"]].status.status,
       do: IO.puts("MISMATCH task #{t["id"]}: #{inspect({want, status})} vs #{inspect({have, by_id[t["id"]].status.status})}")

     if t["chainGenesisEntryId"],
       do: IO.puts("chain task #{t["id"]}: #{inspect(got.chain.ok)} #{got.chain.reason}")
   end
   '
   ```

5. Pass criteria: task counts equal; no `MISMATCH` line (or each one named
   with its cause); every task whose chain verified in step 2 prints
   `true`.
6. SQL-literal round-trip (F-9): import an export whose entry bodies
   contain single quotes and backslashes (the in-memory test payload
   already carries one), read the task back, and confirm the bodies are
   byte-identical. The plane HTTP surface takes one SQL string (no bound
   parameters), so this is the real-dialect check for `Plane.esc/1`.
   Also confirm a `CREATE TABLE`-denied role makes `ensure_tables/0`
   return `{:error, _}` (F-1) rather than reporting success.
7. Open `/console/board` and one `/console/board/:id` on the Texas
   loopback (operator session) and capture both for the PR.

## Mirror endpoint (T2)

The Space stays canonical (`:space`); the host takes its export over
`POST /connector/board/mirror`. That route can delete every mirrored row,
so it answers 403 until the operator names `board_mirror` in
`COSMO_CONNECTOR_ALLOW` (in `/data/dev/env.sh`) and restarts the host.
Leave `board_write` out.

1. Save an `exportSpaceData` response as `export.json` (step 1 above).
2. On Texas, POST it to the loopback with the connector token (port is
   `PORT`, default 4000; the token stays off the command line):

   ```sh
   curl -sS -w '\n%{http_code}\n' \
     -H @<(printf 'Authorization: Bearer %s' "$(cat ~/.omega-host/connector-token)") \
     -H 'Content-Type: application/octet-stream' \
     --data-binary @export.json \
     http://127.0.0.1:4000/connector/board/mirror
   ```

3. Pass criteria: 200 with `"ok":true`; a second POST of the same file
   reports 0 inserted, updated and deleted for every table; an export
   older than the stored one answers 409 `stale_export` and changes
   nothing. An open `/console/board` updates without a reload.

## Live parity after a sync cycle (T2)

1. Enable the Muse-side sync hook's mirror leg and let one sync cycle POST.
2. Before the Space changes again, call `exportSpaceData` and save it as
   `export.json`. Run the comparison of import step 4 against it, and
   import step 2 (`verifyChain`) for the chained tasks.
3. In `cosmo_host/`, read the stamp:

   ```sh
   mix run --no-start -e '
   {:ok, _} = Application.ensure_all_started(:inets)
   {:ok, _} = Application.ensure_all_started(:crypto)
   IO.inspect(CosmoHost.Board.mirror_stamp())
   '
   ```

4. Pass criteria: the import step 5 criteria (zero mismatches), `incomplete:
   false`, and `exported_at` equal to the `exportedAt` of the export the
   hook last sent.

## Stale stamp with the bridge stopped (T2)

1. Note the "Last mirrored <time> (<age>)" line on `/console/board`.
2. Stop the bridge: disable the sync hook's mirror leg with its flag.
3. Change something in the Space, let at least one sync cycle pass, then
   reload `/console/board` and one `/console/board/:id`.
4. Pass criteria: the tasks still show (without the change), the stamp's
   time is the one noted in step 1 and only its age has grown.
5. Enable the leg again; after the next cycle the stamp advances and the
   change shows.

## Write latency (T2)

Run once after release, in `cosmo_host/`, with the same ledger role
(`omega_plane`):

```sh
mix board.latency        # 50 appends; `mix board.latency N` for another count
```

It refuses to run unless the Space is canonical (`:space`). It writes
synthetic entries (task id 0, ids from 9000000000000000001), deletes them, and prints p50, p95 and max in ms. Record the numbers below.
Report a bad number; do not tune around it.

## Rollback

Revert the PR and `DROP TABLE board_tasks, board_waves,
board_thread_entries, board_mirror` one statement at a time. Remove
`board_mirror` from `COSMO_CONNECTOR_ALLOW` and disable the sync hook's
mirror leg. The Space is untouched.

## Reader parity (T3)

`test/board_reader_parity_test.exs` imports one export covering every status,
every override, every liveness state, a legacy transition and calls naming
removed waves, then compares the host reads at a pinned `now`
(2026-12-01T12:00:00Z) with values produced once by the console source at
`33d8ebcb^`: `logic.ts`, `computeCurrentActivity` and `computeLiveness` from
`actions.ts`, `parseWaveBoundary` and `buildCallGroups` from `App.tsx`.
Host and console agreed on all 12 tasks, including status lines, counts, last
activity, running call, thread entry ids and kinds in order, and call groups
with their member ids.

| Task | Case | Status line | Liveness (age / limit, min) | Entries / replies | Calls by group (ids) |
|---|---|---|---|---|---|
| 1 | no waves, 141-character prompt | `No waves yet` (waiting) | n/a | 1 / 0 | none |
| 2 | running call, legacy and removed waves | `Wave 2 of 3 RUNNING — 1 of 3 waves ticked` | live (2 / 120) | 22 / 1 | Pre-wave 4; Wave 1: 6, 8, 7; Wave 2: 11; Wave 3: none; Wave #99: 13; Wave 7: 15, 23 |
| 3 | blocked waves | `Wave 3 of 4 BLOCKED — 1 of 4 waves ticked` | n/a | 1 / 0 | Pre-wave 24 |
| 4 | all waves done | `All 2 waves complete` | n/a | 2 / 2 | none |
| 5 | activity 30 min old | `Wave 1 of 1 RUNNING — 0 of 1 wave ticked` | quiet (30 / 120) | 1 / 0 | none |
| 6 | running call, stale heartbeat | `Wave 2 of 2 RUNNING — 1 of 2 waves ticked` | feed-dark (45 / 120) | 1 / 0 | Pre-wave 28 |
| 7 | own SLA of 60 min | `Wave 1 of 1 RUNNING — 0 of 1 wave ticked` | stalled (90 / 60) | 1 / 0 | none |
| 8 | override waiting | `WAITING — 0 of 1 wave ticked` | n/a | 1 / 0 | none |
| 9 | override running, no waves | `RUNNING — 0 of 0 waves ticked` | feed-dark (31 / 120) | 0 / 0 | none |
| 10 | override blocked | `BLOCKED — 1 of 1 wave ticked` | n/a | 0 / 0 | none |
| 11 | override done, all ticked | `All 2 waves complete` | n/a | 0 / 0 | none |
| 12 | override done, none ticked | `DONE — 0 of 1 wave ticked` | n/a | 0 / 0 | none |

Known differences from the console:

- The task list is ordered by last activity, newest first; the console
  ordered it by the task's `updatedAt`.
- The prompt preview and search excerpts count characters; the console
  counted UTF-16 units, so text with emoji can be cut at a different point.

The comparison against the live Space runs with the export of "Live parity
after a sync cycle" below.

## Results

| Date | Export `exportedAt` | Tasks (export / board) | Mismatches | Chains (Space ok / board ok) | Second import clean |
|---|---|---|---|---|---|
| | | | | | |

| Date | Live parity mismatches after sync | Stamp held with bridge stopped | Append p50 / p95 / max (ms), N |
|---|---|---|---|
| | | | |
