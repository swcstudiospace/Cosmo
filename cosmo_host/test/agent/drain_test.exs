defmodule CosmoHost.Agent.DrainTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Drain, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  setup do
    on_exit(fn ->
      Drain.reset()
      Application.delete_env(:cosmo_host, :agent_drain_ms)
    end)
  end

  defp tools do
    test = self()

    [
      %{
        name: "slow",
        class: "execute",
        decision: "allow",
        interruptible: false,
        ends_turn: false,
        required: [],
        description: "slow",
        schema: %{"type" => "object"},
        timeout_ms: 60_000,
        run: fn _args, _ctx ->
          send(test, {:running, self()})

          receive do
            :finish -> {:ok, "finished"}
          end
        end
      }
    ]
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp opts,
    do: [provider: Scripted, tools: tools(), journal: Journal.Memory, graph: Graph.Memory]

  defp start_call(script) do
    call = %{id: "c1", name: "slow", args: %{}}
    used = {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
    start_supervised!({Scripted, [used | script]})
    {:ok, id} = Agent.open_session(opts())
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:running, task}, 2_000
    {id, task}
  end

  # The host comes back: the old process is gone and the journal is taken up.
  defp restart(id) do
    :ok =
      DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, Agent.whereis(id))

    Drain.reset()
    {:ok, _pid} = Agent.revive(id, opts())
  end

  defp of_kind(id, kind) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == kind))
  end

  defp eventually(check, tries \\ 200) do
    cond do
      check.() ->
        :ok

      tries == 0 ->
        flunk("condition never held")

      true ->
        receive do
        after
          10 -> eventually(check, tries - 1)
        end
    end
  end

  test "a running tool's result is journaled before the drain returns" do
    {id, task} = start_call([reply("after"), reply("next")])
    drain = Task.async(&Drain.run/0)
    eventually(fn -> Drain.phase() == :draining end)

    {:ok, more} = Agent.submit(id, "more")
    send(task, :finish)
    assert :ok = Task.await(drain, 60_000)

    assert [%{"content" => "finished", "status" => "ok"}] = of_kind(id, "tool_result")
    # Nothing new started: no second model request, and the input waits.
    assert length(Scripted.requests()) == 1
    refute Enum.any?(of_kind(id, "input"), &(&1["id"] == more))

    restart(id)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end", "completed" => true}}, 2_000
    assert Enum.any?(of_kind(id, "input"), &(&1["id"] == more))
  end

  test "a call still running at the bound is not told as failed" do
    Application.put_env(:cosmo_host, :agent_drain_ms, 50)
    {id, _tool} = start_call([reply("after")])

    assert :ok = Drain.run()
    assert Drain.phase() == :stopped

    # What the shutdown does to the task the session waits for.
    %{turn: %{tasks: tasks}} = :sys.get_state(Agent.whereis(id))
    [%{pid: task}] = Map.values(tasks)
    monitor = Process.monitor(task)
    Process.exit(task, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^task, _}, 2_000
    # The session has seen its task die by the time it answers.
    assert {:ok, _} = Agent.status(id)
    assert of_kind(id, "tool_result") == []

    restart(id)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000
    assert [%{"status" => "unknown"}] = of_kind(id, "tool_result")
  end

  test "an approval answered while draining stays pending" do
    ask = tools() |> hd() |> Map.put(:decision, "ask")
    call = %{id: "c1", name: "slow", args: %{}}

    start_supervised!(
      {Scripted, [{:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}]}
    )

    {:ok, id} = Agent.open_session(Keyword.put(opts(), :tools, [ask]))
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "approval_requested"}}, 2_000

    assert :ok = Drain.run()

    assert {:error, :unavailable} =
             Agent.answer_approval(id, "c1", true, principal: "operator")

    assert {:ok, %{"pending_approvals" => [%{"id" => "c1"}]}} = Agent.status(id)
    assert of_kind(id, "approval_answer") == []
  end
end
