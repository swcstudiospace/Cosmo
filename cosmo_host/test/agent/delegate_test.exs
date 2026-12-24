defmodule CosmoHost.Agent.Tools.DelegateTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Tools.Delegate

  defmodule Hanging do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    # Reports the session that asked and never answers.
    @impl true
    def request(%{session_id: id}, _reply_to, _ref) do
      send(Application.fetch_env!(:cosmo_host, :delegate_test_pid), {:requested, id})
      :ok
    end
  end

  setup do
    [delegate] = Delegate.tools()
    plain = for name <- ["echo", "deploy"], do: %{delegate | name: name}

    put_env(:agent_tools, plain ++ [delegate])
    put_env(:agent_journal, Journal.Memory)
    put_env(:agent_graph, Graph.Memory)
    put_env(:delegate_test_pid, self())
    %{delegate: delegate}
  end

  test "returns the child's final answer", %{delegate: delegate} do
    scripted([reply("forty-two")])
    context = context(tools: ["echo", "delegate"])

    assert {:ok, "forty-two"} =
             delegate.run.(%{"task" => "compute", "context" => "the facts"}, context)

    assert [request] = Scripted.requests()
    assert %{role: "user", content: content} = List.last(request.messages)
    assert content =~ "compute"
    assert content =~ "the facts"

    parent = context.session_id

    assert {:ok, %{"kind" => "child", "depth" => 1, "parent" => ^parent}} =
             Agent.status(request.session_id)
  end

  test "reports why the child failed", %{delegate: delegate} do
    scripted([{:error, :boom}])

    assert {:error, message} = delegate.run.(%{"task" => "go"}, context())
    assert message =~ "provider_failed"
  end

  test "a child never holds more than its parent", %{delegate: delegate} do
    scripted([reply("a"), reply("b")])

    assert {:ok, _} = delegate.run.(%{"task" => "go"}, context(tools: ["echo", "delegate"]))

    assert {:ok, _} =
             delegate.run.(%{"task" => "go"}, context(tools: ["echo", "delegate"], depth: 1))

    assert [first, second] =
             Enum.map(Scripted.requests(), fn r -> Enum.map(r.tools, & &1.name) end)

    assert first == ["echo", "delegate"]
    assert second == ["echo"]
  end

  test "a child is never given the persistent memory tools", %{delegate: delegate} do
    scripted([reply("a")])
    memory = CosmoHost.Agent.Tools.Memory.tools()

    assert {:ok, _} =
             delegate.run.(%{"task" => "go"}, context(tools: ["echo"] ++ memory ++ ["delegate"]))

    assert [request] = Scripted.requests()
    assert Enum.map(request.tools, & &1.name) == ["echo", "delegate"]
  end

  test "a child keeps the parent's stricter tool definition", %{delegate: delegate} do
    scripted([reply("a")])
    denied = %{granted("echo") | decision: "deny"}

    assert {:ok, _} = delegate.run.(%{"task" => "go"}, context(tools: [denied, "delegate"]))

    assert [request] = Scripted.requests()
    assert %{decision: "deny"} = Enum.find(request.tools, &(&1.name == "echo"))
  end

  test "refuses at depth two", %{delegate: delegate} do
    scripted([])

    assert {:error, message} = delegate.run.(%{"task" => "go"}, context(depth: 2))
    assert message =~ "refused"
    assert Scripted.requests() == []
  end

  test "refuses a fifth running child and cancels children whose waiter dies", %{
    delegate: delegate
  } do
    put_env(:agent_provider, Hanging)
    :ok = Agent.subscribe_turns()
    context = context()

    running =
      for _ <- 1..4 do
        waiter = spawn(fn -> delegate.run.(%{"task" => "wait"}, context) end)
        assert_receive {:requested, child}, 2_000
        {waiter, child}
      end

    assert {:error, message} = delegate.run.(%{"task" => "one more"}, context)
    assert message =~ "refused"

    for {waiter, child} <- running do
      Process.exit(waiter, :kill)
      assert_receive {:agent_turn, ^child, %{"reason" => "interrupted"}}, 2_000
    end
  end

  defp scripted(script) do
    start_supervised!({Scripted, script})
    put_env(:agent_provider, Scripted)
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp context(overrides \\ []) do
    Map.merge(
      %{
        session_id: "agt-parent-#{System.unique_integer([:positive])}",
        turn: 1,
        principal: "operator",
        kind: "primary",
        depth: 0,
        tools: ["delegate"]
      },
      Map.new(overrides)
    )
    |> Map.update!(:tools, fn tools -> Enum.map(tools, &granted/1) end)
  end

  defp granted(%{} = tool), do: tool

  defp granted(name),
    do: Enum.find(Application.fetch_env!(:cosmo_host, :agent_tools), &(&1.name == name))

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, key, old)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end
end
