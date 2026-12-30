defmodule CosmoHost.Chat.SearchTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Chat.Search

  defmodule StubJournal do
    @behaviour CosmoHost.Agent.Journal

    @impl true
    def load(_session_id), do: {:ok, []}

    @impl true
    def append(_session_id, _entries), do: :ok

    @impl true
    def sessions, do: {:ok, []}

    @impl true
    def search(query, limit) do
      send(self(), {:journal_search, query, limit})

      case Application.get_env(:cosmo_host, :stub_search_result, {:ok, []}) do
        fun when is_function(fun, 0) -> fun.()
        result -> result
      end
    end
  end

  setup do
    previous_journal = Application.fetch_env(:cosmo_host, :agent_journal)
    previous_result = Application.fetch_env(:cosmo_host, :stub_search_result)
    Application.put_env(:cosmo_host, :agent_journal, StubJournal)
    Application.delete_env(:cosmo_host, :stub_search_result)

    on_exit(fn ->
      restore_env(:agent_journal, previous_journal)
      restore_env(:stub_search_result, previous_result)
    end)

    :ok
  end

  defp restore_env(key, {:ok, value}), do: Application.put_env(:cosmo_host, key, value)
  defp restore_env(key, :error), do: Application.delete_env(:cosmo_host, key)

  defp chat(id, title), do: %{id: id, title: title}

  test "matches titles case-insensitively and falls back to status titles" do
    chats = [chat("agt-1", "Elixir News"), chat("agt-2", "Rust"), chat("agt-3", nil)]
    statuses = %{"agt-3" => %{"title" => "Elixir Status"}}

    result = Search.search(chats, statuses, "ELIXIR")

    assert result.ids == MapSet.new(["agt-1", "agt-3"])
    assert result.snippets == %{}
    assert_received {:journal_search, "ELIXIR", 200}
  end

  test "matches journal content, prefers the first hit, and bounds the snippet" do
    chats = [chat("agt-1", "Unrelated"), chat("agt-2", nil)]

    long_line =
      String.duplicate("a", 100) <>
        " Needle in the haystack " <> String.duplicate("b", 100)

    hits = [
      %{
        "session_id" => "agt-1",
        "text" => "first line\nsome NEEDLE here\nlast line",
        "kind" => "assistant",
        "at" => "2026-01-01T00:00:00Z"
      },
      %{
        "session_id" => "agt-1",
        "text" => "another needle line",
        "kind" => "input",
        "at" => "2026-01-01T00:00:01Z"
      },
      %{
        "session_id" => "agt-2",
        "text" => long_line,
        "kind" => "summary",
        "at" => "2026-01-01T00:00:02Z"
      }
    ]

    Application.put_env(:cosmo_host, :stub_search_result, {:ok, hits})

    result = Search.search(chats, %{}, "  Needle  ")

    assert result.ids == MapSet.new(["agt-1", "agt-2"])
    assert result.snippets["agt-1"] == "some NEEDLE here"

    snippet = result.snippets["agt-2"]
    assert String.contains?(snippet, "Needle")
    assert String.starts_with?(snippet, "…")
    assert String.ends_with?(snippet, "…")
    assert String.length(snippet) <= 160
    assert_received {:journal_search, "Needle", 200}
  end

  test "a blank query returns every chat id without asking the journal" do
    chats = [chat("agt-1", "One"), chat("agt-2", nil)]

    result = Search.search(chats, %{}, "  \n\t ")

    assert result == %{ids: MapSet.new(["agt-1", "agt-2"]), snippets: %{}}
    refute_received {:journal_search, _, _}
  end

  test "journal errors or exceptions fall back to title matches" do
    chats = [chat("agt-1", "Alpha"), chat("agt-2", "Beta")]

    Application.put_env(:cosmo_host, :stub_search_result, {:error, :boom})
    assert Search.search(chats, %{}, "alpha").ids == MapSet.new(["agt-1"])

    Application.put_env(:cosmo_host, :stub_search_result, fn -> raise "boom" end)
    assert Search.search(chats, %{}, "beta").ids == MapSet.new(["agt-2"])

    Application.put_env(:cosmo_host, :stub_search_result, fn -> throw(:boom) end)
    assert Search.search(chats, %{}, "alpha").ids == MapSet.new(["agt-1"])
  end

  test "journal hits for sessions that are not chats are ignored" do
    chats = [chat("agt-1", nil)]

    hits = [
      %{"session_id" => "agt-other", "text" => "needle", "kind" => "assistant", "at" => "x"},
      %{"session_id" => "agt-1", "text" => "needle", "kind" => "assistant", "at" => "x"},
      "not a hit",
      %{"session_id" => "agt-1"},
      %{"session_id" => "agt-1", "text" => <<255>>, "kind" => "assistant", "at" => "x"}
    ]

    Application.put_env(:cosmo_host, :stub_search_result, {:ok, hits})

    result = Search.search(chats, %{}, "needle")

    assert result.ids == MapSet.new(["agt-1"])
    assert result.snippets == %{"agt-1" => "needle"}
  end

  test "status titles are optional and unknown status entries are ignored" do
    chats = [chat("agt-1", nil), chat("agt-2", "Own Title")]
    statuses = %{"agt-1" => %{"title" => "Status Title"}, "agt-missing" => %{"title" => "Ghost"}}

    assert Search.search(chats, statuses, "status").ids == MapSet.new(["agt-1"])
    assert Search.search(chats, statuses, "own").ids == MapSet.new(["agt-2"])
    assert Search.search(chats, statuses, "ghost").ids == MapSet.new()

    unknown = %{"agt-1" => %{}}
    assert Search.search(chats, unknown, "new chat").ids == MapSet.new(["agt-1"])
  end
end
