defmodule CosmoHost.Agent.SchedulerTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Scheduler}
  alias CosmoHost.Agent.Provider.Scripted

  defmodule Silent do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(_request, _reply_to, _ref), do: :ok
  end

  # Takes a schedule and its claim, and refuses the note of how it went.
  defmodule NoResult do
    @moduledoc false
    alias CosmoHost.Agent.Scheduler.Store.Memory

    def put(_collection, _key, %{"occurrences" => [%{"result" => _} | _]}),
      do: {:error, :refused}

    def put(collection, key, value), do: Memory.put(collection, key, value)
    def all(collection), do: Memory.all(collection)
  end

  setup do
    Application.put_env(:cosmo_host, :agent_schedule_min_ms, 10)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_schedule_min_ms) end)

    reply = {:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}
    start_supervised!({Scripted, List.duplicate(reply, 50)})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    :ok = Agent.subscribe(id)

    on_exit(fn ->
      {:ok, schedules} = Scheduler.list(id)
      Enum.each(schedules, &Scheduler.remove(&1["id"]))
    end)

    %{id: id}
  end

  defp turn_end(id),
    do: assert_receive({:agent_event, ^id, %{"kind" => "turn_end"}}, 3_000)

  defp fired(id) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == "queued"))
  end

  defp stop_scheduler,
    do: :ok = Supervisor.terminate_child(CosmoHost.Agent.BetweenTurns, Scheduler)

  defp start_scheduler,
    do: {:ok, _} = Supervisor.restart_child(CosmoHost.Agent.BetweenTurns, Scheduler)

  # An occurrence claimed and never noted, as after a crash in between.
  defp cut_off(schedule, session_id, every, next_at) do
    :ok =
      Scheduler.Store.default().put("schedules", schedule, %{
        "id" => schedule,
        "session_id" => session_id,
        "every_ms" => every,
        "next_at" => next_at,
        "prompt" => "cut off",
        "tag" => nil,
        "state" => if(every, do: "active", else: "done"),
        "occurrences" => [%{"instant" => 1, "fired_at" => 1, "missed" => 0}],
        "created_at" => 1
      })
  end

  test "a claimed, unsubmitted occurrence is delivered once after a restart", %{id: id} do
    stop_scheduler()
    cut_off("sch-cut-off", id, nil, nil)
    start_scheduler()
    turn_end(id)

    stop_scheduler()
    start_scheduler()

    assert [%{"key" => "sch-cut-off@1", "content" => "cut off"}] = fired(id)
  end

  test "a heartbeat is skipped while a stopped session has a queued input" do
    id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    :ok =
      Journal.Memory.append(id, [
        %{"kind" => "session", "seq" => 1, "turn" => 0},
        %{"kind" => "queued", "seq" => 2, "turn" => 0, "id" => "in-1", "content" => "go"}
      ])

    stop_scheduler()
    cut_off("sch-stopped", id, 3_600_000, System.os_time(:millisecond) + 3_600_000)
    start_scheduler()
    # The first answer may precede the resubmission, the second cannot.
    {:ok, _} = Scheduler.list(id)

    assert {:ok, [%{"occurrences" => [%{"result" => "skipped: input already queued"}]}]} =
             Scheduler.list(id)

    assert Agent.whereis(id) == nil
    :ok = Scheduler.remove("sch-stopped")
  end

  test "a one-shot fires once, also across a restart", %{id: id} do
    at = DateTime.add(DateTime.utc_now(), 50, :millisecond)
    {:ok, _} = Scheduler.add(id, {:at, at}, "wake up")
    turn_end(id)

    stop_scheduler()
    start_scheduler()
    Process.sleep(150)

    assert [%{"lane" => "continuation", "source" => "runtime", "content" => "wake up"}] =
             fired(id)

    assert {:ok, [%{"state" => "done", "occurrences" => [_]}]} = Scheduler.list(id)
  end

  test "missed heartbeats collapse into one catch-up and no instant repeats", %{id: id} do
    {:ok, %{"id" => schedule}} = Scheduler.add(id, {:every, 200}, "beat")
    stop_scheduler()
    Process.sleep(900)
    start_scheduler()
    turn_end(id)
    {:ok, _} = Scheduler.pause(schedule)

    {:ok, [%{"occurrences" => occurrences}]} = Scheduler.list(id)
    assert List.last(occurrences)["missed"] >= 2
    assert length(fired(id)) == length(occurrences)
    instants = Enum.map(occurrences, & &1["instant"])
    assert instants == Enum.uniq(instants)
  end

  @tag :tmp_dir
  test "a result the store refuses leaves a receipt", %{id: id, tmp_dir: tmp_dir} do
    test = self()
    %{store: store} = :sys.get_state(Scheduler)
    :sys.replace_state(Scheduler, &%{&1 | store: NoResult})
    on_exit(fn -> :sys.replace_state(Scheduler, &%{&1 | store: store}) end)

    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.store'", do: send(test, {:receipt, sql})
      []
    end)

    {:ok, %{"id" => schedule}} = Scheduler.add(id, {:at, DateTime.utc_now()}, "wake")

    assert_receive {:receipt, sql}, 2_000
    assert sql =~ schedule
    turn_end(id)
  end

  test "refuses a short interval and an unknown session", %{id: id} do
    Application.delete_env(:cosmo_host, :agent_schedule_min_ms)
    assert {:error, :invalid_interval} = Scheduler.add(id, {:every, 59_000}, "beat")

    assert {:error, :unknown_session} =
             Scheduler.add("agt-0000000000000000", {:every, 60_000}, "beat")
  end

  test "a heartbeat waits while an input is already queued" do
    {:ok, id} =
      Agent.open_session(
        provider: Silent,
        tools: [],
        journal: Journal.Memory,
        graph: Graph.Memory
      )

    on_exit(fn -> Agent.cancel(id) end)
    {:ok, _} = Agent.submit(id, "first")
    {:ok, _} = Agent.submit(id, "second")
    {:ok, %{"id" => schedule}} = Scheduler.add(id, {:every, 20}, "beat")
    Process.sleep(200)
    {:ok, _} = Scheduler.pause(schedule)

    assert {:ok, [%{"occurrences" => [_ | _] = occurrences}]} = Scheduler.list(id)
    assert Enum.all?(occurrences, &(&1["result"] == "skipped: input already queued"))
    assert length(fired(id)) == 2
    Scheduler.remove(schedule)
  end
end
