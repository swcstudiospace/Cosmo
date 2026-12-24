defmodule CosmoHost.BoardParityTest do
  # The in-memory store (the ledger is disabled in test config) is shared.
  use ExUnit.Case, async: false

  alias CosmoHost.Board

  @at "2026-12-01T10:00:00.250Z"
  # @at in epoch milliseconds, the form the chain hashes cover.
  @at_ms "1796119200250"

  setup do
    Board.Ledger.reset_memory()
  end

  # The console's construction (actions.ts), written out independently
  # of the code under test.
  defp sha(string), do: :sha256 |> :crypto.hash(string) |> Base.encode16(case: :lower)

  defp entry(id, task_id, kind, body, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "taskId" => task_id,
        "kind" => kind,
        "author" => "agent",
        "body" => body,
        "toolName" => nil,
        "toolStatus" => nil,
        "callSummary" => nil,
        "seat" => nil,
        "sessionId" => nil,
        "model" => nil,
        "startedAt" => nil,
        "completedAt" => nil,
        "durationMs" => nil,
        "heartbeatAt" => nil,
        "prevHash" => nil,
        "entryHash" => nil,
        "createdAt" => @at
      },
      extra
    )
  end

  defp chain(entry, prev) do
    hash =
      [
        prev,
        entry["id"],
        entry["kind"],
        entry["author"],
        @at_ms,
        entry["body"],
        entry["toolName"] || "",
        entry["toolStatus"] || ""
      ]
      |> Enum.join("\u001F")
      |> sha()

    %{entry | "prevHash" => prev, "entryHash" => hash}
  end

  defp task(id, extra \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "title" => "Task #{id}",
        "prompt" => "do it",
        "upliftedPrompt" => nil,
        "statusOverride" => nil,
        "slaLimitMinutes" => nil,
        "chainHeadHash" => nil,
        "chainHeadEntryId" => nil,
        "chainGenesisEntryId" => nil,
        "chainCheckpoint" => nil,
        "trackerSync" => nil,
        "createdAt" => @at,
        "updatedAt" => @at
      },
      extra
    )
  end

  defp wave(id, task_id, position, status) do
    %{
      "id" => id,
      "taskId" => task_id,
      "position" => position,
      "title" => "W#{position}",
      "detail" => "",
      "status" => status,
      "createdAt" => @at,
      "updatedAt" => @at,
      "statusChangedAt" => @at
    }
  end

  # Task 1: chained thread, blocked wave. Task 2: override. Task 3: empty.
  defp payload do
    pre = [entry(1, 1, "prompt", "do it 'now' \\ → ok"), entry(2, 1, "note", "n")]

    checkpoint =
      pre
      |> Enum.map_join("\u001E", fn e ->
        Enum.join([e["id"], e["kind"], e["author"], @at_ms, e["body"]], "\u001F")
      end)
      |> sha()

    genesis = chain(entry(3, 1, "chain_genesis", "chain started"), checkpoint)

    call =
      entry(4, 1, "tool_call", "ran tests", %{"toolName" => "bash", "toolStatus" => "ok"})
      |> chain(genesis["entryHash"])

    %{
      "exportedAt" => @at,
      "tasks" => [
        task(1, %{
          "chainHeadHash" => call["entryHash"],
          "chainHeadEntryId" => 4,
          "chainGenesisEntryId" => 3,
          "chainCheckpoint" => checkpoint,
          "trackerSync" => %{"verdict" => "unknown"}
        }),
        task(2, %{"statusOverride" => "done"}),
        task(3)
      ],
      "waves" => [
        wave(1, 1, 1, "done"),
        wave(2, 1, 2, "blocked"),
        wave(3, 1, 3, "pending"),
        wave(4, 2, 1, "running")
      ],
      "entries" => pre ++ [genesis, call],
      "searchFilters" => [],
      "trackerSyncs" => [],
      "evidence" => []
    }
  end

  defp snapshot do
    {:ok, tasks} = Board.list_tasks()
    Enum.map(tasks, fn t -> Board.get_task(t.id) end)
  end

  test "imported reads agree with the export: counts, waves by status, derived status" do
    assert {:ok, _} = Board.import_payload(%{"export" => payload()})
    assert {:ok, tasks} = Board.list_tasks()
    assert length(tasks) == 3

    got =
      Map.new(tasks, fn t ->
        {:ok, detail} = Board.get_task(t.id)

        {t.id,
         {Enum.frequencies_by(detail.waves, & &1.status), t.status.status, t.status.status_line}}
      end)

    assert got == %{
             1 =>
               {%{"done" => 1, "blocked" => 1, "pending" => 1}, "blocked",
                "Wave 2 of 3 BLOCKED — 1 of 3 waves ticked"},
             2 => {%{"running" => 1}, "done", "DONE — 0 of 1 wave ticked"},
             3 => {%{}, "waiting", "No waves yet"}
           }
  end

  test "an imported chain verifies; a task without one reports no-chain" do
    assert {:ok, _} = Board.import_payload(payload())

    assert {:ok, %{ok: true, entries_checked: 2, genesis_entry_id: 3}} = Board.verify_chain(1)
    assert {:ok, %{ok: false, reason: "no-chain"}} = Board.verify_chain(2)
    assert {:error, :not_found} = Board.verify_chain(99)
  end

  test "a declared-but-missing genesis is a failure, not no-chain (F-2)" do
    missing_id =
      update_in(payload(), ["tasks"], fn [t | rest] ->
        [%{t | "chainGenesisEntryId" => 999} | rest]
      end)

    assert {:ok, _} = Board.import_payload(missing_id)

    assert {:ok, %{ok: false, reason: "head-mismatch"}} = Board.verify_chain(1)

    deleted_genesis =
      update_in(payload(), ["entries"], &Enum.reject(&1, fn e -> e["id"] == 3 end))

    assert {:ok, _} = Board.import_payload(deleted_genesis)
    assert {:ok, %{ok: false, reason: "head-mismatch"}} = Board.verify_chain(1)

    hashless =
      update_in(payload(), ["entries"], fn entries ->
        Enum.map(entries, fn
          %{"id" => 3} = e -> %{e | "prevHash" => nil, "entryHash" => nil}
          e -> e
        end)
      end)

    assert {:ok, _} = Board.import_payload(hashless)
    assert {:ok, %{ok: false, reason: "head-mismatch"}} = Board.verify_chain(1)
  end

  test "an unparseable stored timestamp is an error tuple, not a crash (F-3)" do
    assert {:ok, _} = Board.import_payload(payload())
    {:ok, entries} = Board.Ledger.all(:entries)
    bad = Enum.find(entries, &(&1.id == 4))
    assert :ok = Board.Ledger.put(:entries, [%{bad | created_at: "not-a-time"}])
    assert {:error, {:invalid_timestamp, "not-a-time"}} = Board.verify_chain(1)
  end

  test "trackerSync key order is canonicalised; non-encodable objects are invalid (F-6)" do
    ordered =
      update_in(payload(), ["tasks"], fn [t | rest] ->
        [%{t | "trackerSync" => %{"b" => 1, "a" => %{"y" => 2, "x" => 1}}} | rest]
      end)

    reordered =
      update_in(payload(), ["tasks"], fn [t | rest] ->
        [%{t | "trackerSync" => %{"a" => %{"x" => 1, "y" => 2}, "b" => 1}} | rest]
      end)

    assert {:ok, _} = Board.import_payload(ordered)
    assert {:ok, %{tasks: %{updated: 0, unchanged: 3}}} = Board.import_payload(reordered)

    bad =
      update_in(payload(), ["tasks"], fn [t | rest] ->
        [%{t | "trackerSync" => %{"x" => {:not, :encodable}}} | rest]
      end)

    assert {:error, {:invalid, messages}} = Board.import_payload(bad)
    assert Enum.join(messages, "\n") =~ "trackerSync must be a JSON-encodable object"
  end

  test "oversized fields are rejected whole (F-7)" do
    bad =
      update_in(payload(), ["entries"], fn [e | rest] ->
        [%{e | "body" => String.duplicate("x", 1_000_001)} | rest]
      end)

    assert {:error, {:invalid, messages}} = Board.import_payload(bad)
    assert Enum.join(messages, "\n") =~ "body exceeds maximum length"
  end

  test "control bytes other than tab/LF/CR are rejected whole, nothing written (F-1)" do
    for byte <- [<<0x1B>>, <<0x0C>>, <<0x0B>>, <<0x08>>, <<0x7F>>, <<0x01>>] do
      bad =
        update_in(payload(), ["entries"], fn [e | rest] ->
          [%{e | "body" => "x" <> byte <> "y"} | rest]
        end)

      assert {:error, {:invalid, messages}} = Board.import_payload(bad)
      assert Enum.join(messages, "\n") =~ "body must not contain control bytes"
    end

    bad_wave =
      update_in(payload(), ["waves"], fn [w | rest] ->
        [%{w | "detail" => "x" <> <<0x1B>>} | rest]
      end)

    assert {:error, {:invalid, messages}} = Board.import_payload(bad_wave)
    assert Enum.join(messages, "\n") =~ "detail must not contain control bytes"
    assert {:ok, []} = Board.list_tasks()

    ok =
      update_in(payload(), ["entries"], fn [e | rest] ->
        [%{e | "body" => "a\tb\nc\rd"} | rest]
      end)

    assert {:ok, _} = Board.import_payload(ok)
  end

  test "tampering fails verification" do
    tamper = fn id, field, value ->
      update_in(payload(), ["entries"], fn entries ->
        Enum.map(entries, &if(&1["id"] == id, do: %{&1 | field => value}, else: &1))
      end)
    end

    for {payload, reason, at} <- [
          {tamper.(4, "body", "ran nothing"), "entry-hash-mismatch", 4},
          {tamper.(2, "body", "rewritten"), "checkpoint-mismatch", 3},
          {update_in(payload(), ["entries"], &Enum.take(&1, 3)), "head-mismatch", 3}
        ] do
      assert {:ok, _} = Board.import_payload(payload)

      assert {:ok, %{ok: false, reason: ^reason, first_mismatch_entry_id: ^at}} =
               Board.verify_chain(1)
    end
  end

  test "importing twice changes nothing" do
    assert {:ok, first} = Board.import_payload(payload())
    assert first.entries.inserted == 4
    before = snapshot()

    assert {:ok, second} = Board.import_payload(payload())

    for {table, count} <- [tasks: 3, waves: 4, entries: 4] do
      assert second[table] == %{inserted: 0, updated: 0, unchanged: count, deleted: 0}
    end

    assert snapshot() == before
  end

  test "a later export is mirrored: changed rows update, removed rows go" do
    assert {:ok, _} = Board.import_payload(payload())

    later =
      update_in(payload(), ["waves"], fn [first, second, _third, fourth] ->
        [first, %{second | "status" => "done"}, fourth]
      end)

    assert {:ok, %{waves: %{inserted: 0, updated: 1, unchanged: 2, deleted: 1}}} =
             Board.import_payload(later)

    assert {:ok, %{task: %{status: %{status: "done"}}}} = Board.get_task(1)
  end

  test "an export with no tasks never empties the mirror" do
    assert {:ok, _} = Board.import_payload(payload())
    before = snapshot()

    empty = Map.merge(payload(), %{"tasks" => [], "waves" => [], "entries" => []})
    assert {:error, :empty_export} = Board.import_payload(empty)
    assert snapshot() == before
  end

  test "malformed rows are named and nothing is written" do
    bad =
      payload()
      |> update_in(["waves"], fn [w | rest] -> [%{w | "status" => "finished"} | rest] end)
      |> update_in(["entries"], fn [e | rest] ->
        [Map.delete(e, "body"), %{hd(rest) | "taskId" => 77} | tl(rest)]
      end)

    assert {:error, {:invalid, messages}} = Board.import_payload(bad)
    text = Enum.join(messages, "\n")
    assert text =~ "waves[0] (id 1): status must be one of"
    assert text =~ "entries[0] (id 1): body is missing"
    assert text =~ "entries (id 2): taskId 77 names no task"
    assert {:ok, []} = Board.list_tasks()
  end
end
