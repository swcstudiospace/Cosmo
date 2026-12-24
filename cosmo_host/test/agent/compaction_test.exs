defmodule CosmoHost.Agent.CompactionTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Compaction, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  # As the Muse provider does: the request runs in a task of its own.
  defmodule Started do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(request, reply_to, ref) do
      :ok = CosmoHost.Agent.Provider.Scripted.request(request, reply_to, ref)
      {:started, spawn(fn -> :ok end)}
    end
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp turn_end(id),
    do: assert_receive({:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000)

  test "a long transcript is summarised and later requests carry the summary" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 200)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    long = String.duplicate("x", 300)
    start_supervised!({Scripted, [reply(long), reply("SUMMARY"), reply("ok")]})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)
    # The second call is handled after the summary reply already in the mailbox.
    {:ok, _} = Agent.status(id)
    {:ok, %{"usage" => usage}} = Agent.status(id)
    # The summary is the session's spend, not the turn's.
    assert usage["session"]["output"] > usage["turn"]["output"]

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))

    {:ok, _} = Agent.submit(id, "more")
    turn_end(id)

    assert [_, _, next] = Scripted.requests()
    contents = Enum.map(next.messages, & &1.content)
    assert [summary, "go", "more"] = contents
    assert summary =~ "SUMMARY"
  end

  test "a provider that runs requests in its own task is summarised" do
    Application.put_env(:cosmo_host, :agent_compact_bytes, 200)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_compact_bytes) end)

    start_supervised!({Scripted, [reply(String.duplicate("x", 300)), reply("SUMMARY")]})

    {:ok, id} =
      Agent.open_session(
        provider: Started,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    turn_end(id)
    {:ok, _} = Agent.status(id)
    {:ok, _} = Agent.status(id)

    {:ok, records} = Journal.Memory.load(id)
    assert [%{"text" => "SUMMARY"}] = Enum.filter(records, &(&1["kind"] == "summary"))
  end

  test "a summary request keeps its whole source, and the summary is never dropped" do
    render = fn messages, extra ->
      %{session_id: "s", turn: 1, messages: messages, tools: [], nudge: false}
      |> Map.merge(extra)
      |> CosmoHost.Agent.Provider.Prompt.render()
    end

    source = String.duplicate("a", 30_000) <> " END-OF-SOURCE"
    assert render.([%{role: "user", content: source}], %{purpose: :summary}) =~ "END-OF-SOURCE"

    [summary] =
      Compaction.messages([
        %{"kind" => "summary", "seq" => 1, "text" => "KEEP-ME", "through" => 0, "input" => nil}
      ])

    big = %{role: "assistant", content: String.duplicate("b", 20_000), calls: []}
    later = [big, big, big, big, %{role: "user", content: "now"}]
    assert render.([summary | later], %{}) =~ "KEEP-ME"
  end

  test "a turn that still fits stays verbatim after the cut" do
    records = [
      %{"kind" => "input", "seq" => 1, "turn" => 1, "content" => String.duplicate("a", 500)},
      %{"kind" => "assistant", "seq" => 2, "turn" => 1, "text" => "done", "calls" => []},
      %{"kind" => "input", "seq" => 3, "turn" => 2, "content" => "latest"},
      %{"kind" => "assistant", "seq" => 4, "turn" => 2, "text" => "reply", "calls" => []}
    ]

    assert %{through: 2, input: nil} = plan = Compaction.plan(records, 400)

    summary = plan |> Compaction.record("S") |> Map.put("seq", 5)

    assert [%{content: head}, %{content: "latest"}, %{content: "reply"}] =
             Compaction.messages(records ++ [summary])

    assert head =~ "S"
  end
end
