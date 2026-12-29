defmodule CosmoHost.BoardReadTest do
  # The LiveView read models over the in-memory ledger.
  use ExUnit.Case, async: false

  import CosmoHost.BoardFixture

  alias CosmoHost.Board

  @now ~U[2026-12-01 12:00:00.000Z]

  setup do
    Board.Ledger.reset_memory()
  end

  defp ago(minutes), do: @now |> DateTime.add(-minutes, :minute) |> DateTime.to_iso8601()

  defp import!(tasks, waves, entries),
    do: {:ok, _} = Board.import_payload(export(tasks, waves, entries))

  defp call(id, task_id, heartbeat_minutes, created_minutes) do
    entry(id, task_id, "tool_call", "working", %{
      "toolName" => "bash",
      "toolStatus" => "running",
      "createdAt" => ago(created_minutes),
      "heartbeatAt" => ago(heartbeat_minutes)
    })
  end

  defp note(id, task_id, minutes),
    do: entry(id, task_id, "note", "n", %{"createdAt" => ago(minutes)})

  test "each liveness state at a pinned now, in list and detail alike" do
    stamps = %{"createdAt" => ago(600), "updatedAt" => ago(600)}

    import!(
      for(id <- 1..6, do: task(id, stamps)),
      for(id <- 1..5, do: wave(id, id, 1, "running")),
      [
        call(1, 1, 5, 50),
        note(2, 2, 10),
        note(3, 3, 60),
        note(4, 4, 200),
        # An abandoned call: its heartbeat stopped, so it is not live.
        call(5, 5, 45, 300)
      ]
    )

    assert {:ok, tasks} = Board.list_tasks(now: @now)
    assert Enum.map(tasks, & &1.id) == [1, 2, 5, 3, 4, 6]

    states = %{1 => "live", 2 => "quiet", 3 => "feed-dark", 4 => "stalled", 5 => "feed-dark"}
    states = Map.put(states, 6, "n/a")
    assert Map.new(tasks, &{&1.id, &1.liveness.state}) == states

    for summary <- tasks do
      assert {:ok, %{task: task}} = Board.get_task(summary.id, now: @now)

      assert Map.take(task, [:status, :last_activity_at, :current_activity, :liveness]) ==
               Map.take(summary, [:status, :last_activity_at, :current_activity, :liveness])
    end

    assert %{entry_count: 1, reply_count: 0, current_activity: %{entry_id: 5}} =
             Enum.find(tasks, &(&1.id == 5))
  end

  test "summaries cut the prompt and count replies" do
    import!(
      [task(1, %{"prompt" => String.duplicate("é", 141)})],
      [],
      [entry(1, 1, "reply", "a"), entry(2, 1, "note", "b")]
    )

    assert {:ok, [%{prompt_preview: preview, entry_count: 2, reply_count: 1}]} =
             Board.list_tasks()

    assert preview == String.duplicate("é", 140) <> "…"
  end

  test "search: field order, filters, limit, total and excerpt" do
    long = String.duplicate("a", 60) <> " NeeDle\n" <> String.duplicate("b", 100)

    import!([task(1), task(2)], [], [
      entry(1, 1, "note", long, %{"callSummary" => "needle too"}),
      entry(2, 1, "tool_call", "x", %{
        "callSummary" => "the needle",
        "toolName" => "needle",
        "toolStatus" => "ok"
      }),
      entry(3, 2, "tool_call", "x", %{"toolName" => "Needle-tool", "toolStatus" => "error"}),
      entry(4, 2, "note", "hay")
    ])

    assert {:ok, %{total: 3, results: [third, second, first]}} = Board.search_entries("needle")

    assert %{entry_id: 3, task_title: "Task 2", matched_field: :tool_name} = third
    assert %{entry_id: 2, matched_field: :call_summary, excerpt: "the needle"} = second
    assert %{entry_id: 1, matched_field: :body} = first

    assert first.excerpt ==
             "…" <> String.duplicate("a", 49) <> " NeeDle " <> String.duplicate("b", 89) <> "…"

    ids = fn opts ->
      {:ok, %{results: results, total: total}} = Board.search_entries(" NEEDLE ", opts)
      {Enum.map(results, & &1.entry_id), total}
    end

    assert ids.(limit: 1) == {[3], 3}
    assert ids.(task_id: 1) == {[2, 1], 2}
    assert ids.(kind: "tool_call") == {[3, 2], 2}
    assert ids.(tool_status: "error") == {[3], 1}

    for {query, opts} <- [
          {" ", []},
          {String.duplicate("q", 301), []},
          {"q", [limit: 201]},
          {"q", [kind: "nope"]},
          {"q", [offset: 1]}
        ] do
      assert {:error, :invalid_input} = Board.search_entries(query, opts)
    end
  end
end
