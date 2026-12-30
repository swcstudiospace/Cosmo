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

  # The memory journal; while `:failing_journal` is set no input is recorded.
  defmodule FailingJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      test = Application.get_env(:cosmo_host, :failing_journal)

      if test && Enum.any?(entries, &(&1["kind"] == "queued")) do
        send(test, {:refused, id})
        {:error, :journal_unavailable}
      else
        Journal.Memory.append(id, entries)
      end
    end

    @impl true
    defdelegate load(id), to: Journal.Memory
    @impl true
    defdelegate sessions(), to: Journal.Memory
    @impl true
    defdelegate search(query, limit), to: Journal.Memory
  end

  # The memory journal; recording an input waits to be released.
  defmodule StuckJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      if Enum.any?(entries, &(&1["kind"] == "queued")) do
        send(Application.fetch_env!(:cosmo_host, :stuck_journal), {:stuck, self()})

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

  # The schedules of a session once `ready?` holds of them.
  defp await(id, ready?, attempts \\ 500) do
    {:ok, schedules} = Scheduler.list(id)

    cond do
      ready?.(schedules) ->
        schedules

      attempts == 0 ->
        flunk("schedules did not settle: #{inspect(schedules)}")

      true ->
        Process.sleep(10)
        await(id, ready?, attempts - 1)
    end
  end

  # Every claimed occurrence has its answer.
  defp settled?(schedules),
    do: Enum.all?(schedules, fn s -> Enum.all?(s["occurrences"], & &1["result"]) end)

  defp in_state?(schedules, state), do: match?([%{"state" => ^state}], schedules)

  defp open(journal, provider) do
    {:ok, id} =
      Agent.open_session(provider: provider, tools: [], journal: journal, graph: Graph.Memory)

    :ok = Agent.subscribe(id)

    on_exit(fn ->
      Agent.cancel(id)
      {:ok, schedules} = Scheduler.list(id)
      Enum.each(schedules, &Scheduler.remove(&1["id"]))
    end)

    id
  end

  defp failing_journal do
    Application.put_env(:cosmo_host, :failing_journal, self())
    on_exit(fn -> Application.delete_env(:cosmo_host, :failing_journal) end)
  end

  defp retry_ms(delays) do
    previous = Application.get_env(:cosmo_host, :agent_schedule_retry_ms)
    Application.put_env(:cosmo_host, :agent_schedule_retry_ms, delays)
    on_exit(fn -> Application.put_env(:cosmo_host, :agent_schedule_retry_ms, previous) end)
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

    assert [%{"occurrences" => [%{"result" => "skipped: input already queued"}]}] =
             await(id, &settled?/1)

    assert Agent.whereis(id) == nil
    :ok = Scheduler.remove("sch-stopped")
  end

  test "a one-shot fires once, also across a restart", %{id: id} do
    at = DateTime.add(DateTime.utc_now(), 50, :millisecond)
    {:ok, _} = Scheduler.add(id, {:at, at}, "wake up")
    turn_end(id)

    await(id, &in_state?(&1, "done"))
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

    [%{"occurrences" => occurrences}] = await(id, &settled?/1)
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

    assert [%{"occurrences" => [_ | _] = occurrences}] = await(id, &settled?/1)
    assert Enum.all?(occurrences, &(&1["result"] == "skipped: input already queued"))
    assert length(fired(id)) == 2
    Scheduler.remove(schedule)
  end

  test "a one-shot whose submit fails is retried and delivered once" do
    retry_ms({500, 500})
    failing_journal()
    id = open(FailingJournal, Scripted)

    {:ok, %{"id" => schedule}} = Scheduler.add(id, {:at, DateTime.utc_now()}, "wake")
    assert_receive {:refused, ^id}, 3_000
    Application.delete_env(:cosmo_host, :failing_journal)

    turn_end(id)

    assert [%{"occurrences" => [%{"result" => "submitted"}]}] =
             await(id, &in_state?(&1, "done"))

    assert [%{"content" => "wake", "key" => key}] = fired(id)
    assert String.starts_with?(key, schedule <> "@")
  end

  test "a one-shot that keeps failing is failed, and resuming it delivers it" do
    failing_journal()
    id = open(FailingJournal, Scripted)

    {:ok, %{"id" => schedule}} = Scheduler.add(id, {:at, DateTime.utc_now()}, "wake")
    await(id, &in_state?(&1, "failed"))
    for _ <- 1..5, do: assert_received({:refused, ^id})

    Application.delete_env(:cosmo_host, :failing_journal)
    {:ok, _} = Scheduler.resume(schedule)
    turn_end(id)
    await(id, &in_state?(&1, "done"))
    assert [%{"content" => "wake"}] = fired(id)
  end

  test "an old one-shot that just failed outlives newer done ones" do
    failing_journal()
    id = open(FailingJournal, Scripted)
    stop_scheduler()

    put = fn schedule, fields ->
      :ok =
        Scheduler.Store.default().put(
          "schedules",
          schedule,
          Map.merge(
            %{
              "id" => schedule,
              "session_id" => id,
              "every_ms" => nil,
              "next_at" => nil,
              "prompt" => "wake",
              "tag" => nil,
              "occurrences" => []
            },
            fields
          )
        )
    end

    for n <- 1..10 do
      occurrence = %{"instant" => n, "fired_at" => n, "missed" => 0, "result" => "submitted"}

      put.("#{id}-done-#{n}", %{
        "state" => "done",
        "created_at" => 1 + n,
        "occurrences" => [occurrence]
      })
    end

    # Its last retry is due.
    old = "#{id}-old"
    put.(old, %{"state" => "active", "next_at" => 1, "failures" => 4, "created_at" => 1})
    start_scheduler()

    schedules =
      await(id, fn all ->
        Enum.any?(all, &(&1["id"] == old and &1["state"] == "failed")) and length(all) == 10
      end)

    refute Enum.any?(schedules, &(&1["id"] == "#{id}-done-1"))
  end

  test "a heartbeat that fails five times in a row is paused" do
    failing_journal()
    id = open(FailingJournal, Scripted)

    {:ok, _} = Scheduler.add(id, {:every, 10}, "beat")

    assert [%{"occurrences" => occurrences}] =
             await(id, &(in_state?(&1, "paused") and settled?(&1)))

    assert length(occurrences) == 5
    assert Enum.all?(occurrences, &String.starts_with?(&1["result"], "failed: "))
  end

  test "a session that does not answer holds back neither list nor the others", %{id: id} do
    Application.put_env(:cosmo_host, :stuck_journal, self())
    on_exit(fn -> Application.delete_env(:cosmo_host, :stuck_journal) end)
    stuck = open(StuckJournal, Silent)

    {:ok, %{"id" => schedule}} = Scheduler.add(stuck, {:at, DateTime.utc_now()}, "never")
    assert_receive {:stuck, session}, 3_000

    {:ok, _} = Scheduler.add(id, {:at, DateTime.utc_now()}, "wake")
    turn_end(id)
    assert {:ok, [%{"state" => "firing"}]} = Scheduler.list(stuck)

    # Removed while its submit is out, it stays removed.
    :ok = Scheduler.remove(schedule)
    monitor = Process.monitor(out_task(schedule))
    send(session, :release)
    assert_receive {:DOWN, ^monitor, :process, _, _}, 3_000
    assert {:ok, []} = Scheduler.list(stuck)
  end

  defp out_task(schedule) do
    Enum.find_value(:sys.get_state(Scheduler).in_flight, fn
      {_ref, {^schedule, _instant, _session, pid}} -> pid
      _ -> nil
    end)
  end

  @tag :tmp_dir
  test "without a ledger a schedule survives a restart", %{id: id, tmp_dir: tmp_dir} do
    previous = Application.get_env(:cosmo_host, :agent_store)
    Application.delete_env(:cosmo_host, :agent_store)
    Application.put_env(:cosmo_host, :agent_store_dir, tmp_dir)

    on_exit(fn ->
      Application.put_env(:cosmo_host, :agent_store, previous)
      Application.delete_env(:cosmo_host, :agent_store_dir)
      stop_scheduler()
      start_scheduler()
    end)

    stop_scheduler()
    start_scheduler()
    {:ok, %{"id" => schedule, "next_at" => next_at}} = Scheduler.add(id, {:every, 3_600_000}, "b")

    stop_scheduler()
    start_scheduler()

    assert {:ok, [%{"id" => ^schedule, "next_at" => ^next_at}]} = Scheduler.list(id)
    assert :ok = Scheduler.remove(schedule)
    assert {:ok, []} = Scheduler.Store.File.all("schedules")
  end
end
