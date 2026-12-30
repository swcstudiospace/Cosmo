defmodule CosmoHost.Agent.ListCacheTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal

  @id "agt-00000000000c0c0e"

  setup do
    :ok = Journal.default().append(@id, [%{"seq" => 1, "kind" => "session", "title" => "one"}])
    on_exit(fn -> Elixir.Agent.update(Journal.Memory, &Map.delete(&1, @id)) end)
  end

  test "a stopped session's journal is not loaded again while its status is cached" do
    assert {_, %{@id => %{"title" => "one"}} = cache, nil} = Agent.list_cached(%{})

    :ok = Journal.default().append(@id, [%{"seq" => 1, "kind" => "session", "title" => "two"}])

    assert {sessions, _, nil} = Agent.list_cached(cache)
    assert %{"title" => "one"} = Enum.find(sessions, &(&1["id"] == @id))

    assert {_, %{@id => %{"title" => "two"}}, nil} = Agent.list_cached(Map.delete(cache, @id))
  end
end
