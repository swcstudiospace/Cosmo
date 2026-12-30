defmodule CosmoHost.Agent.SubmitOriginalTest do
  @moduledoc "`Agent.submit/3`'s `:original`: what was typed decides how an input is taken."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  # Prepares what holds a "#" by appending its subject.
  defmodule Marking do
    @moduledoc false
    def needed?(content), do: String.contains?(content, "#")
    def run(content, _provider, opts), do: {content <> "\n\n" <> opts[:subject], nil}
  end

  setup do
    reply = {:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}
    start_supervised!({Scripted, [reply]})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory,
        preparation: Marking
      )

    on_exit(fn ->
      if pid = Agent.whereis(id),
        do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    :ok = Agent.subscribe(id)
    %{id: id}
  end

  # The input as the turn took it, and the turn's effort.
  defp taken(id, content, original) do
    {:ok, _input} = Agent.submit(id, content, original: original)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

    {:ok, records} = Journal.Memory.load(id)
    input = Enum.find(records, &(&1["kind"] == "input"))
    start = Enum.find(records, &(&1["kind"] == "turn_start"))
    {input["content"], start["effort"]}
  end

  test "instructions that look like magic words are not prepared", %{id: id} do
    content = "See #SHA.\n" <> String.duplicate("long instructions ", 200)

    assert taken(id, content, "/cmd fix it") == {content, "low"}
  end

  test "what was typed is what gets prepared", %{id: id} do
    assert {"instructions\n\n/cmd #plan", _effort} = taken(id, "instructions", "/cmd #plan")
  end

  test "an original that is not text is refused", %{id: id} do
    for original <- ["", <<255>>, :typed] do
      assert Agent.submit(id, "content", original: original) == {:error, :invalid_original}
    end
  end

  # The input record and the turn's effort for one submitted message.
  defp submitted(id, opts) do
    {:ok, _input} = Agent.submit(id, "short", opts)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

    {:ok, records} = Journal.Memory.load(id)
    input = Enum.find(records, &(&1["kind"] == "input"))
    start = Enum.find(records, &(&1["kind"] == "turn_start"))
    {input, start["effort"]}
  end

  test "an explicit effort overrides the classification", %{id: id} do
    {input, effort} = submitted(id, effort: "high")
    assert input["effort"] == "high"
    assert effort == "high"
    assert {:ok, %{"effort" => "high"}} = Agent.status(id)
  end

  test "without an effort the classification still decides", %{id: id} do
    {input, effort} = submitted(id, [])
    assert effort == "low"
    refute Map.has_key?(input, "effort")
  end

  test "an invalid effort is refused", %{id: id} do
    for effort <- ["extreme", "", :high, 1] do
      assert Agent.submit(id, "content", effort: effort) == {:error, :invalid_effort}
    end
  end
end
