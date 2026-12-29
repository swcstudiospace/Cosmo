defmodule CosmoHost.Agent.GoalsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Goals, Graph, Journal, Scheduler}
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

  # Takes a new goal, and refuses its progress.
  defmodule NoProgress do
    @moduledoc false
    alias CosmoHost.Agent.Scheduler.Store.Memory

    def put(_collection, _key, %{"turns" => turns}) when turns > 0, do: {:error, :refused}
    def put(collection, key, value), do: Memory.put(collection, key, value)
    def all(collection), do: Memory.all(collection)
  end

  setup do
    previous = Application.get_env(:cosmo_host, :agent_provider)
    Application.put_env(:cosmo_host, :agent_provider, Scripted)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cosmo_host, :agent_provider, previous),
        else: Application.delete_env(:cosmo_host, :agent_provider)
    end)
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp verdict(name, extra \\ %{}),
    do: reply(Jason.encode!(Map.merge(%{"verdict" => name, "reason" => "because"}, extra)))

  defp start(script, opts \\ []) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)
    {:ok, _} = Goals.set(id, "ship it", opts)
    on_exit(fn -> Goals.clear(id) end)
    {:ok, _} = Agent.submit(id, "go")
    id
  end

  defp await_goal(id, status, attempts \\ 200) do
    case Goals.get(id) do
      {:ok, %{"status" => ^status} = goal} ->
        goal

      other when attempts == 0 ->
        flunk("goal did not become #{status}: #{inspect(other)}")

      _ ->
        Process.sleep(10)
        await_goal(id, status, attempts - 1)
    end
  end

  test "continue submits a reminder and done stops" do
    id = start([reply("working"), verdict("continue"), reply("finished"), verdict("done")])

    assert %{"turns" => 2} = await_goal(id, "done")
    assert [_, judge, second, _] = Scripted.requests()
    assert judge.tools == []
    assert List.last(second.messages).content =~ "ship it"
  end

  test "a provider that runs requests in its own task is judged like any other" do
    Application.put_env(:cosmo_host, :agent_provider, Started)
    id = start([reply("working"), verdict("done")])

    assert %{"turns" => 1} = await_goal(id, "done")
  end

  test "the turn budget stops the loop" do
    id = start([reply("working"), verdict("continue")], max_turns: 1)

    assert %{"turns" => 1} = await_goal(id, "budget_exhausted")
    assert length(Scripted.requests()) == 2
  end

  @tag :tmp_dir
  test "progress the store refuses is kept and leaves a receipt", %{tmp_dir: tmp_dir} do
    test = self()
    %{store: store} = :sys.get_state(Goals)
    :sys.replace_state(Goals, &%{&1 | store: NoProgress})
    on_exit(fn -> :sys.replace_state(Goals, &%{&1 | store: store}) end)

    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.store'", do: send(test, {:receipt, sql})
      []
    end)

    id = start([reply("working"), verdict("done")])

    assert %{"turns" => 1} = await_goal(id, "done")
    assert_receive {:receipt, sql}, 2_000
    assert sql =~ "agent/" <> id
  end

  test "three unreadable verdicts pause the goal" do
    script = Enum.flat_map(1..3, fn _ -> [reply("working"), reply("no idea")] end)
    id = start(script)

    assert %{"turns" => 3} = await_goal(id, "paused")
  end

  test "wait schedules the reminder and clearing removes it" do
    id = start([reply("working"), verdict("wait", %{"wait_seconds" => 3600})])
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 2_000

    await = fn await, attempts ->
      case Scheduler.list(id) do
        {:ok, [schedule]} ->
          schedule

        _ when attempts > 0 ->
          Process.sleep(10)
          await.(await, attempts - 1)
      end
    end

    assert %{"tag" => "goal", "kind" => "once", "state" => "active"} = await.(await, 200)
    assert :ok = Goals.clear(id)
    assert {:ok, []} = Scheduler.list(id)
  end
end
