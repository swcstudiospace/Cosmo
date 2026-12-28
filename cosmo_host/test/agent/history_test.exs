# Origin: wanda
defmodule CosmoHost.Agent.HistoryTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, History, Journal}
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools.History, as: Tool

  # The result of `c1`, far longer than one page, in two-byte characters.
  @long "port = 4817 " <> String.duplicate("é", 10_000)

  setup do
    session = "agt-history-#{System.unique_integer([:positive])}"
    on_exit(fn -> Elixir.Agent.update(Journal.Memory, &Map.delete(&1, session)) end)

    records = [
      input("u1", "The launch code is KIWI-42 (naïve)."),
      assistant("Reading it.", call("c1", "read", %{"path" => "config/début.toml"})),
      result("c1", "read", @long),
      assistant("", call("c2", "history_search", %{"query" => "kiwi-42"})),
      result("c2", "history_search", "The launch code is KIWI-42"),
      %{"kind" => "summary", "text" => "gone: kiwi-42", "through" => 5, "input" => nil}
    ]

    records = Enum.with_index(records, 1) |> Enum.map(fn {r, n} -> Map.put(r, "seq", n) end)
    :ok = Journal.Memory.append(session, records)
    %{session: session}
  end

  defp input(id, content), do: %{"kind" => "input", "id" => id, "content" => content}
  defp call(id, name, args), do: %{"id" => id, "name" => name, "args" => args}

  defp assistant(text, call),
    do: %{"kind" => "assistant", "text" => text, "calls" => [call]}

  defp result(id, name, content),
    do: %{
      "kind" => "tool_result",
      "id" => id,
      "name" => name,
      "status" => "ok",
      "content" => content
    }

  defp run(args, session), do: History.run(args, Journal.Memory, session)

  defp found(session, query) do
    {:ok, %{"matches" => matches, "total" => total}} = run(%{"query" => query}, session)
    assert total == length(matches)
    matches
  end

  defp pages(args, session, offset) do
    {:ok, page} = run(Map.put(args, "offset", offset), session)
    assert byte_size(page["text"]) <= 8_000
    assert String.valid?(page["text"])

    case page["next_offset"] do
      nil -> [page["text"]]
      next when next > offset -> [page["text"] | pages(args, session, next)]
    end
  end

  test "a query finds what was summarised, but not the search's own rows", %{session: session} do
    assert [%{"row" => 0, "role" => "user", "id" => "u1", "snippet" => snippet}] =
             found(session, "kiwi-42")

    assert snippet =~ "KIWI-42"

    assert [%{"row" => 2, "role" => "tool", "id" => "c1", "name" => "read", "snippet" => long}] =
             found(session, "PORT = 4817")

    assert String.valid?(long) and byte_size(long) < 500

    assert [%{"row" => 1, "role" => "assistant"}] = found(session, "DÉBUT.toml")
  end

  test "a query is matched as written and not as a pattern", %{session: session} do
    assert [%{"row" => 0}] = found(session, "(naïve).")
    assert found(session, "KIWI.42") == []
    assert found(session, "(") != []
  end

  test "a row and an id give the whole message in pages", %{session: session} do
    by_id = pages(%{"id" => "c1"}, session, 0)
    assert by_id == pages(%{"row" => 2}, session, 0)
    assert length(by_id) > 1

    text = Enum.join(by_id)
    assert String.ends_with?(text, "\n" <> @long)
    assert text =~ ~s(read {"path":"config/début.toml"})

    assert {:ok, %{"row" => 0, "text" => "The launch code is KIWI-42 (naïve)."}} =
             run(%{"id" => "u1"}, session)
  end

  # Each answer holds the whole journal in memory, so they must not pile up.
  test "calls for one session are answered one at a time", %{session: session} do
    lock = {{History, session}, self()}
    true = :global.set_lock(lock, [node()])
    search = Task.async(fn -> run(%{"row" => 0}, session) end)

    assert Task.yield(search, 200) == nil
    # What is refused reads nothing, so it does not wait.
    assert {:error, _message} = run(%{}, session)

    true = :global.del_lock(lock, [node()])
    assert {:ok, %{"row" => 0}} = Task.await(search, 30_000)
  end

  test "arguments that cannot be answered are refused", %{session: session} do
    for args <- [
          "kiwi",
          %{},
          %{"query" => ""},
          %{"query" => String.duplicate("a", 257)},
          %{"query" => <<255>>},
          %{"query" => 42},
          %{"query" => "a", "row" => 0},
          %{"row" => -1},
          %{"row" => "0"},
          %{"row" => 99},
          %{"id" => "nothing"},
          %{"id" => ["u1"]},
          %{"row" => 0, "offset" => -1},
          %{"row" => 0, "offset" => 1_000_000}
        ] do
      assert {:error, message} = run(args, session), inspect(args)
      assert is_binary(message)
    end
  end

  test "a session finds a detail that its compaction took out of the context" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 200)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    detail = String.duplicate("x", 300) <> " vault=KIWI-42"
    call = %{id: "c1", name: "history_search", args: %{"query" => "kiwi-42"}}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "end", text: detail, calls: [], usage: nil}},
         {:ok, %{stop: "end", text: "SUMMARY", calls: [], usage: nil}},
         {:ok, %{stop: "tool_use", text: "", calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}},
         {:ok, %{stop: "end", text: "SUMMARY 2", calls: [], usage: nil}}
       ]}
    )

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: Tool.tools(),
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000
    # The second call is handled after the summary reply already in the mailbox.
    {:ok, _} = Agent.status(id)
    {:ok, _} = Agent.status(id)
    {:ok, _} = Agent.submit(id, "what was the vault code?")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

    # The turn that just ended is summarised too: wait until it has been asked for.
    {:ok, _} = Agent.status(id)
    [_, _, asked, answered | _] = Scripted.requests()
    refute Enum.any?(asked.messages, &(&1.content =~ "KIWI-42"))
    assert %{role: "tool", ok: true, content: content} = List.last(answered.messages)
    assert content =~ "vault=KIWI-42"
  end
end
