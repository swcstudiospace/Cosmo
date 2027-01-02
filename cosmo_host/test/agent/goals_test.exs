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

  # A Grok Bot bridge that answers the work and judges it done.
  defmodule FakeGrokBot do
    def submit(prompt, _opts),
      do: {:ok, if(prompt =~ "You judge whether", do: "judge", else: "work")}

    def fetch("work", _opts), do: done("working")

    # The reply follows the output contract: the verdict is its answer text.
    def fetch("judge", _opts) do
      verdict = Jason.encode!(%{"verdict" => "done", "reason" => "met"})
      done(Jason.encode!(%{"text" => verdict, "calls" => []}))
    end

    def fetch_events(_id, _opts), do: []
    def cancel(_id, _opts), do: :ok

    defp done(text), do: {:ok, %{"status" => "completed", "result" => %{"text" => text}}}
  end

  # The same bridge with a judge that never ends.
  defmodule HangingJudge do
    @moduledoc false

    def submit(prompt, opts) do
      {:ok, id} = FakeGrokBot.submit(prompt, opts)
      if id == "judge", do: send(Application.fetch_env!(:cosmo_host, :goals_test), :judging)
      {:ok, id}
    end

    def fetch("judge", _opts), do: {:ok, %{"status" => "queued"}}
    def fetch(id, opts), do: FakeGrokBot.fetch(id, opts)
    def fetch_events(_id, _opts), do: []

    def cancel(id, _opts) do
      send(Application.fetch_env!(:cosmo_host, :goals_test), {:cancelled, id})
      :ok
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

  # The memory journal; recording a reminder waits to be released.
  defmodule StuckReminder do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      if Enum.any?(entries, &(&1["kind"] == "queued")) do
        send(Application.fetch_env!(:cosmo_host, :stuck_reminder), {:stuck, self()})

        receive do
          :release -> :ok
        end
      end

      Journal.Memory.append(id, entries)
    end

    @impl true
    defdelegate load(id), to: Journal.Memory
    @impl true
    defdelegate sessions(), to: Journal.Memory
    @impl true
    defdelegate search(query, limit), to: Journal.Memory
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

  test "list returns the standing goals by session" do
    id = start([reply("working"), verdict("done")])

    assert [%{"session_id" => ^id, "goal" => "ship it"}] =
             Enum.filter(Goals.list(), &(&1["session_id"] == id))

    :ok = Goals.clear(id)
    refute Enum.any?(Goals.list(), &(&1["session_id"] == id))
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

  test "the judge asks the judged session's model" do
    Application.put_env(:cosmo_host, :agent_grokbot_session, FakeGrokBot)
    Application.put_env(:cosmo_host, :agent_grokbot_poll_ms, 10)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :agent_grokbot_session)
      Application.delete_env(:cosmo_host, :agent_grokbot_poll_ms)
    end)

    {:ok, id} =
      Agent.open_session(
        provider: CosmoHost.Agent.Provider.GrokBot,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    {:ok, _} = Goals.set(id, "ship it")
    on_exit(fn -> Goals.clear(id) end)
    {:ok, _} = Agent.submit(id, "go")

    assert %{"turns" => 1, "reason" => "met"} = await_goal(id, "done")
  end

  test "a judge whose owner dies has its dispatch cancelled" do
    Application.put_env(:cosmo_host, :agent_grokbot_session, HangingJudge)
    Application.put_env(:cosmo_host, :agent_grokbot_poll_ms, 10)
    Application.put_env(:cosmo_host, :goals_test, self())

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :agent_grokbot_session)
      Application.delete_env(:cosmo_host, :agent_grokbot_poll_ms)
      Application.delete_env(:cosmo_host, :goals_test)
    end)

    {:ok, id} =
      Agent.open_session(
        provider: CosmoHost.Agent.Provider.GrokBot,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    {:ok, _} = Goals.set(id, "ship it")
    {:ok, _} = Agent.submit(id, "go")
    assert_receive :judging, 2_000

    :ok = Supervisor.terminate_child(CosmoHost.Agent.BetweenTurns, Goals)
    assert_receive {:cancelled, "judge"}, 2_000

    {:ok, _} = Supervisor.restart_child(CosmoHost.Agent.BetweenTurns, Goals)
    assert :ok = Goals.clear(id)
  end

  defp eventually(fun, attempts \\ 500) do
    cond do
      result = fun.() ->
        result

      attempts == 0 ->
        flunk("condition never held")

      true ->
        Process.sleep(10)
        eventually(fun, attempts - 1)
    end
  end

  # One sweep, seen through.
  defp sweep do
    send(Goals, :sweep)
    eventually(fn -> :sweep not in Map.values(:sys.get_state(Goals).tasks) end)
  end

  # An active goal with a judged turn and nothing scheduled, as a lost turn
  # event or a refused reminder leaves it, loaded by a restarted Goals.
  defp stranded(journal, before \\ fn _id -> :ok end) do
    {:ok, id} =
      Agent.open_session(provider: Scripted, tools: [], journal: journal, graph: Graph.Memory)

    before.(id)

    :ok = Supervisor.terminate_child(CosmoHost.Agent.BetweenTurns, Goals)

    :ok =
      Scheduler.Store.default().put("goals", id, %{
        "session_id" => id,
        "goal" => "ship it",
        "epoch" => "e1",
        "status" => "active",
        "turns" => 1,
        "max_turns" => 20,
        "unreadable" => 0,
        "verdict" => "continue",
        "reason" => "because",
        "judging" => false
      })

    {:ok, _} = Supervisor.restart_child(CosmoHost.Agent.BetweenTurns, Goals)
    on_exit(fn -> Goals.clear(id) end)
    id
  end

  test "a failed turn is retried, and three in a row pause the goal" do
    Application.put_env(:cosmo_host, :agent_goal_retry_ms, 1)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_goal_retry_ms) end)

    id = start(List.duplicate({:error, :boom}, 3))

    assert %{"reason" => reason, "turns" => 0} = await_goal(id, "paused")
    assert is_binary(reason)
    assert length(Scripted.requests()) == 3
    assert {:ok, []} = Scheduler.list(id)
  end

  test "a cancelled turn pauses the goal without a reminder" do
    id = start([:hang])
    eventually(fn -> Scripted.requests() != [] end)
    :ok = Agent.cancel(id)

    assert %{"reason" => "interrupted"} = await_goal(id, "paused")
    assert {:ok, []} = Scheduler.list(id)
  end

  test "an idle active goal is reminded once after a restart" do
    start_supervised!({Scripted, [reply("finished"), verdict("done")]})
    id = stranded(Journal.Memory)

    sweep()
    assert Scripted.requests() == []
    sweep()

    assert %{"turns" => 2} = await_goal(id, "done")
    sweep()
    sweep()
    assert [work, _judge] = Scripted.requests()
    assert List.last(work.messages).content =~ "Goal reminder"
  end

  test "a goal whose last turn was cancelled unseen is paused, not reminded" do
    start_supervised!({Scripted, [:hang]})

    id =
      stranded(Journal.Memory, fn id ->
        {:ok, _} = Agent.submit(id, "go")
        eventually(fn -> Scripted.requests() != [] end)
        :ok = Agent.cancel(id)
        eventually(fn -> match?({:ok, %{"state" => "idle"}}, Agent.status(id)) end)
      end)

    sweep()
    sweep()

    assert %{"reason" => "interrupted"} = await_goal(id, "paused")
    assert length(Scripted.requests()) == 1
  end

  test "get and clear answer while a reminder is stuck" do
    Application.put_env(:cosmo_host, :stuck_reminder, self())
    on_exit(fn -> Application.delete_env(:cosmo_host, :stuck_reminder) end)
    start_supervised!({Scripted, [:hang]})
    id = stranded(StuckReminder)
    on_exit(fn -> Agent.cancel(id) end)

    sweep()
    sweep()
    assert_receive {:stuck, session}, 3_000

    assert {:ok, %{"status" => "active"}} = Goals.get(id)
    assert :ok = Goals.clear(id)
    send(session, :release)
  end
end
