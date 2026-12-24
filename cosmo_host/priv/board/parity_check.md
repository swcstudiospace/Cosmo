# Board parity check (console migration T1)

Run on Texas against a real export. Record the results below and in the PR.

## Procedure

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

## Rollback

Revert the PR and `DROP TABLE board_tasks, board_waves,
board_thread_entries` one statement at a time. The Space is untouched.

## Results

| Date | Export `exportedAt` | Tasks (export / board) | Mismatches | Chains (Space ok / board ok) | Second import clean |
|---|---|---|---|---|---|
| | | | | | |
