defmodule CosmoHost.Agent.RecoveryTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Graph, Journal, Recovery, Warden}

  @moduletag :capture_log

  # Calls `count` once, then ends the turn: the same answer after any restart.
  defmodule Model do
    @moduledoc false
    @behaviour CosmoHost.Agent.Provider

    @impl true
    def request(request, reply_to, ref) do
      call = %{id: "c1", name: "count", args: %{}}

      response =
        if Enum.any?(request.messages, &(&1.role == "tool")),
          do: %{stop: "end", text: "done", calls: [], usage: nil},
          else: %{stop: "tool_use", text: nil, calls: [call], usage: nil}

      send(reply_to, {:agent_model, ref, {:ok, response}})
      :ok
    end
  end

  # The disk journal; kills the writing process once, right after append `kill_at`.
  defmodule KillingJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      with :ok <- Journal.File.append(id, entries) do
        {counter, kill_at} = Application.fetch_env!(:cosmo_host, :killing_journal)

        if :atomics.add_get(counter, 1, 1) == kill_at do
          Application.put_env(:cosmo_host, :killed_after, Enum.map(entries, & &1["kind"]))
          Process.exit(self(), :kill)
        end

        :ok
      end
    end

    @impl true
    defdelegate load(id), to: Journal.File
    @impl true
    defdelegate sessions(), to: Journal.File
    @impl true
    defdelegate search(query, limit), to: Journal.File
  end

  # Kills the session as it opens a turn, while `:dying_graph` is set.
  defmodule DyingGraph do
    @moduledoc false
    @behaviour CosmoHost.Agent.Graph

    def open_turn(session_id, n, title, owner) do
      case Application.get_env(:cosmo_host, :dying_graph) do
        nil ->
          Graph.Memory.open_turn(session_id, n, title, owner)

        test ->
          send(test, :died)
          Process.exit(self(), :kill)
      end
    end

    defdelegate gate(node_id, question), to: Graph.Memory
    defdelegate answer_gate(node_id, decision), to: Graph.Memory
    defdelegate land(node_id, entries), to: Graph.Memory
    defdelegate hold(node_id, reason), to: Graph.Memory
    defdelegate resume(node_id), to: Graph.Memory
  end

  # The disk journal, with no `gave_up` record written while `:refused` is set.
  defmodule RefusingJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def append(id, entries) do
      test = Application.get_env(:cosmo_host, :refused)

      if test && Enum.any?(entries, &(&1["kind"] == "gave_up")) do
        send(test, :refused)
        {:error, :unavailable}
      else
        Journal.File.append(id, entries)
      end
    end

    @impl true
    defdelegate load(id), to: Journal.File
    @impl true
    defdelegate sessions(), to: Journal.File
    @impl true
    defdelegate search(query, limit), to: Journal.File
  end

  # One session never answers; the other does at the third asking.
  defmodule PatchyJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def load("agt-never"), do: {:error, :eacces}

    def load("agt-late" = id) do
      asked = Application.fetch_env!(:cosmo_host, :patchy_journal)

      if :atomics.add_get(asked, 1, 1) <= 2,
        do: {:error, :unavailable},
        else: Journal.File.load(id)
    end

    @impl true
    def sessions, do: {:ok, ["agt-late", "agt-never"]}
    @impl true
    defdelegate append(id, entries), to: Journal.File
    @impl true
    defdelegate search(query, limit), to: Journal.File
  end

  setup do
    # Unique to this run: `:tmp_dir` is the same path for every run of the suite on
    # this checkout, so two of them at once would delete each other's journals.
    name = "cosmo-recovery-#{System.pid()}-#{System.unique_integer([:positive])}"
    tmp = Path.join(System.tmp_dir!(), name)
    File.mkdir_p!(tmp)
    previous = Application.get_env(:cosmo_host, :agent_journal_dir)
    default = Application.get_env(:cosmo_host, :agent_journal)
    Application.put_env(:cosmo_host, :agent_journal_dir, Path.join(tmp, "journal"))
    # What a plain call revives from, as in production it is the disk journal.
    Application.put_env(:cosmo_host, :agent_journal, Journal.File)

    on_exit(fn ->
      for {_, pid, _, _} <-
            DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor),
          do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)

      Application.put_env(:cosmo_host, :agent_journal_dir, previous)
      Application.put_env(:cosmo_host, :agent_journal, default)
      Application.delete_env(:cosmo_host, :killing_journal)
      Application.delete_env(:cosmo_host, :killed_after)
      Application.delete_env(:cosmo_host, :dying_graph)
      Application.delete_env(:cosmo_host, :refused)
      File.rm_rf!(tmp)
    end)
  end

  defp counting_tool(executions, run \\ fn -> {:ok, "counted"} end) do
    %{
      name: "count",
      class: "execute",
      decision: "allow",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "count",
      schema: %{"type" => "object"},
      timeout_ms: 30_000,
      run: fn _args, _ctx ->
        :atomics.add(executions, 1, 1)
        run.()
      end
    }
  end

  defp seed(id, records, at) do
    stamped =
      for {record, seq} <- Enum.with_index(records, 1),
          do: Map.merge(%{"turn" => 0, "seq" => seq, "at" => DateTime.to_iso8601(at)}, record)

    :ok = Journal.File.append(id, stamped)
    :ok = Journal.File.close(id)
  end

  defp session(extra \\ %{}),
    do: Map.merge(%{"kind" => "session", "title" => "t", "tools" => []}, extra)

  defp queued,
    do: %{
      "kind" => "queued",
      "id" => "in-1",
      "lane" => "follow_up",
      "source" => "operator",
      "content" => "go"
    }

  defp eventually(check, tries \\ 500) do
    cond do
      found = check.() -> found
      tries == 0 -> flunk("condition never held")
      true -> Process.sleep(10) && eventually(check, tries - 1)
    end
  end

  defp records(id) do
    {:ok, records} = Journal.File.load(id)
    records
  end

  defp of_kind(id, kind), do: Enum.filter(records(id), &(&1["kind"] == kind))

  test "boot takes up only the sessions with recent pending work" do
    now = DateTime.utc_now()
    old = DateTime.add(now, -25 * 3600, :second)
    turn_start = %{"kind" => "turn_start", "turn" => 1, "node_id" => "n"}
    turn_end = %{"kind" => "turn_end", "turn" => 1, "completed" => true, "reason" => "r"}
    admitted = Map.put(queued(), "kind", "input")

    seed("agt-pending", [session(), queued()], now)
    seed("agt-done", [session(), queued(), turn_start, admitted, turn_end], now)
    seed("agt-old", [session(), queued()], old)
    seed("agt-child", [session(%{"kind_of" => "child"}), queued()], now)
    seed("agt-given-up", [session(), queued(), %{"kind" => "gave_up"}], now)

    :ok =
      Recovery.run(
        journal: Journal.File,
        provider: Model,
        graph: Graph.Memory,
        tools: [counting_tool(:atomics.new(1, []))]
      )

    eventually(fn -> of_kind("agt-pending", "turn_end") != [] end)

    for id <- ["agt-old", "agt-child", "agt-given-up"] do
      assert Agent.whereis(id) == nil
      assert of_kind(id, "turn_start") == []
    end

    assert Agent.whereis("agt-done") == nil
  end

  test "a crash loop is given up durably, and revive brings the session back" do
    executions = :atomics.new(1, [])
    opts = [provider: Model, journal: Journal.File, graph: DyingGraph]
    Application.put_env(:cosmo_host, :dying_graph, self())

    {:ok, id} = Agent.open_session([tools: [counting_tool(executions)]] ++ opts)
    {:ok, _input} = Agent.submit(id, "go")

    eventually(fn -> of_kind(id, "gave_up") != [] end)
    for _ <- 1..5, do: assert_received(:died)
    refute_receive :died, 100

    # Down stays down: neither a call nor a boot starts it.
    assert {:error, :gave_up} = Agent.submit(id, "again")
    assert :ok = Recovery.run(opts)
    assert Agent.whereis(id) == nil

    Application.delete_env(:cosmo_host, :dying_graph)
    assert {:ok, _pid} = Warden.revive(id, [tools: [counting_tool(executions)]] ++ opts)

    eventually(fn -> Enum.any?(of_kind(id, "turn_end"), & &1["completed"]) end)
    refute Warden.gave_up?(records(id))
    assert :atomics.get(executions, 1) == 1
  end

  test "a give-up that could not be written is dropped by a revival" do
    opts = [provider: Model, journal: RefusingJournal, graph: DyingGraph]
    Application.put_env(:cosmo_host, :dying_graph, self())
    Application.put_env(:cosmo_host, :refused, self())

    {:ok, id} = Agent.open_session([tools: [counting_tool(:atomics.new(1, []))]] ++ opts)
    {:ok, _input} = Agent.submit(id, "go")

    # Tried again until it holds.
    for _ <- 1..3, do: assert_receive(:refused, 2_000)

    :ok = CosmoHost.Agent.Reviver.forget(id)
    Application.delete_env(:cosmo_host, :refused)
    Process.sleep(100)
    assert of_kind(id, "gave_up") == []
  end

  test "revivals at the same time write one record" do
    seed("agt-twice", [session(), %{"kind" => "gave_up"}], DateTime.utc_now())
    opts = [provider: Model, journal: Journal.File, graph: Graph.Memory, tools: []]

    results =
      1..8
      |> Enum.map(fn _ -> Task.async(fn -> Warden.revive("agt-twice", opts) end) end)
      |> Task.await_many()

    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert [_] = of_kind("agt-twice", "revived")
  end

  test "a journal that stays unreadable keeps no other source's session from starting" do
    seed("agt-locked-out", [session(), queued()], DateTime.utc_now())
    log = Path.join([Application.get_env(:cosmo_host, :agent_journal_dir), "agt-locked-out"])
    File.chmod!(Path.join(log, "journal.log"), 0o000)
    remote = "agt-remote"

    rows =
      for {record, seq} <- Enum.with_index([session(), queued()], 1) do
        entry =
          Map.merge(record, %{
            "seq" => seq,
            "turn" => 0,
            "at" => DateTime.to_iso8601(DateTime.utc_now())
          })

        id = "rcpt-agent-#{remote}-000000000#{seq}"
        detail = Jason.encode!(entry)
        [id, "ts", "agent/" <> remote, "omega-host", "agent.journal", "OK", detail]
      end

    previous = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, previous)
      _ = CosmoHost.Agent.Journal.Audit.flush()
    end)

    tmp = Application.get_env(:cosmo_host, :agent_journal_dir)

    CosmoHost.TestDatabend.start!(tmp, fn sql ->
      cond do
        sql =~ "SELECT DISTINCT" and sql =~ "correlation_id > ''" -> [["agent/" <> remote]]
        sql =~ "SELECT DISTINCT" -> []
        sql =~ "agent/" <> remote and sql =~ "receipt_id > ''" -> rows
        true -> []
      end
    end)

    opts = [journal: Journal.Tee, provider: Model, graph: Graph.Memory, tools: []]
    recovery = spawn(fn -> Recovery.run(opts) end)
    on_exit(fn -> Process.exit(recovery, :kill) end)

    eventually(fn -> Agent.whereis(remote) end)
  end

  test "a session that never answers does not delay one that answers late" do
    seed("agt-late", [session(), queued()], DateTime.utc_now())
    Application.put_env(:cosmo_host, :patchy_journal, :atomics.new(1, []))
    on_exit(fn -> Application.delete_env(:cosmo_host, :patchy_journal) end)

    opts = [journal: PatchyJournal, provider: Model, graph: Graph.Memory, tools: []]
    recovery = spawn(fn -> Recovery.run(opts) end)
    on_exit(fn -> Process.exit(recovery, :kill) end)

    eventually(fn -> of_kind("agt-late", "turn_end") != [] end)
    assert Process.alive?(recovery)
  end

  test "a ledger that cannot list its sessions keeps no disk session from being retried" do
    seed("agt-retried", [session(), queued()], DateTime.utc_now())
    root = Application.get_env(:cosmo_host, :agent_journal_dir)
    log = Path.join([root, "agt-retried", "journal.log"])
    File.chmod!(log, 0o000)

    previous = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, previous)
      _ = CosmoHost.Agent.Journal.Audit.flush()
    end)

    test = self()

    CosmoHost.TestDatabend.start!(root, fn sql ->
      if sql =~ "SELECT DISTINCT" do
        send(test, :listed)
        {:error, "no listing"}
      else
        []
      end
    end)

    opts = [journal: Journal.Tee, provider: Model, graph: Graph.Memory, tools: []]
    recovery = spawn(fn -> Recovery.run(opts) end)
    on_exit(fn -> Process.exit(recovery, :kill) end)

    assert_receive :listed, 2_000
    File.chmod!(log, 0o600)
    eventually(fn -> Agent.whereis("agt-retried") end)
  end

  test "a revival does not need the reviver to be up" do
    seed("agt-no-reviver", [session(), %{"kind" => "gave_up"}], DateTime.utc_now())
    supervisor = CosmoHost.Agent.Supervisor
    :ok = Supervisor.terminate_child(supervisor, CosmoHost.Agent.Reviver)
    on_exit(fn -> Supervisor.restart_child(supervisor, CosmoHost.Agent.Reviver) end)

    opts = [provider: Model, journal: Journal.File, graph: Graph.Memory, tools: []]
    assert {:ok, _pid} = Warden.revive("agt-no-reviver", opts)
    refute Warden.gave_up?(records("agt-no-reviver"))
  end

  test "a kill after any append loses no input and repeats no call" do
    # Kill after append 2, 3, ... until a whole turn needs fewer appends.
    statuses = kill_at(2, [])
    # Among them, the one that leaves the outcome unknown.
    assert "unknown" in statuses and "ok" in statuses
  end

  defp kill_at(n, seen) do
    counter = :atomics.new(1, [])
    executions = :atomics.new(1, [])
    Application.put_env(:cosmo_host, :killing_journal, {counter, n})

    {:ok, id} =
      Agent.open_session(
        provider: Model,
        tools: [counting_tool(executions)],
        journal: KillingJournal,
        graph: Graph.Memory
      )

    # The reply is lost when the kill comes at this append; the input is not.
    case Agent.submit(id, "go") do
      {:ok, _input} -> :ok
      {:error, :unavailable} -> :ok
    end

    eventually(fn -> Enum.any?(of_kind(id, "turn_end"), & &1["completed"]) end)

    assert [%{"content" => "go"}] = of_kind(id, "input"), "kill at append #{n}"
    assert [%{"status" => status}] = of_kind(id, "tool_result"), "kill at append #{n}"
    ran = :atomics.get(executions, 1)
    assert ran <= 1, "kill at append #{n} ran the call #{ran} times"
    # A call that may have started is "unknown"; one that certainly did not is
    # "not_executed". Neither is run again.
    started? = of_kind(id, "started") != []

    expected =
      cond do
        ran == 1 -> ["ok", "unknown"]
        started? -> ["unknown"]
        true -> ["not_executed"]
      end

    assert status in expected, "kill at append #{n}: #{status} after #{ran} runs"

    # Killed with the call marked as started and no outcome: unknown, and not run by the successor.
    if Application.get_env(:cosmo_host, :killed_after) == ["started"],
      do: assert({ran, status} == {0, "unknown"}, "kill at append #{n}")

    Application.delete_env(:cosmo_host, :killed_after)

    if :atomics.get(counter, 1) < n,
      do: [status | seen],
      else: kill_at(n + 1, [status | seen])
  end

  test "a kill while the call runs does not run it again" do
    executions = :atomics.new(1, [])
    test = self()

    tool =
      counting_tool(executions, fn ->
        send(test, :running)

        receive do
          :never -> {:ok, "never"}
        end
      end)

    {:ok, id} =
      Agent.open_session(
        provider: Model,
        tools: [tool],
        journal: Journal.File,
        graph: Graph.Memory
      )

    {:ok, _input} = Agent.submit(id, "go")
    assert_receive :running, 2_000
    Process.exit(Agent.whereis(id), :kill)

    eventually(fn -> Enum.any?(of_kind(id, "turn_end"), & &1["completed"]) end)
    assert [%{"status" => "unknown"}] = of_kind(id, "tool_result")
    assert :atomics.get(executions, 1) == 1
  end

  test "a ledger that never answers its listing holds no retry of a disk session" do
    seed("agt-hung-list", [session(), queued()], DateTime.utc_now())
    root = Application.get_env(:cosmo_host, :agent_journal_dir)
    log = Path.join([root, "agt-hung-list", "journal.log"])
    File.chmod!(log, 0o000)

    ledger = Application.get_env(:cosmo_host, CosmoHost.Continuum.Ledger)
    read_ms = Application.get_env(:cosmo_host, :agent_ledger_read_ms)
    Application.put_env(:cosmo_host, :agent_ledger_read_ms, 50)

    on_exit(fn ->
      Application.put_env(:cosmo_host, CosmoHost.Continuum.Ledger, ledger)

      if read_ms,
        do: Application.put_env(:cosmo_host, :agent_ledger_read_ms, read_ms),
        else: Application.delete_env(:cosmo_host, :agent_ledger_read_ms)

      _ = CosmoHost.Agent.Journal.Audit.flush()
    end)

    test = self()

    CosmoHost.TestDatabend.start!(root, fn sql ->
      if sql =~ "SELECT DISTINCT" do
        send(test, :listing)
        Process.sleep(7_000)
      end

      []
    end)

    opts = [journal: Journal.Tee, provider: Model, graph: Graph.Memory, tools: []]
    recovery = spawn(fn -> Recovery.run(opts) end)
    on_exit(fn -> Process.exit(recovery, :kill) end)

    assert_receive :listing, 2_000
    File.chmod!(log, 0o600)
    eventually(fn -> Agent.whereis("agt-hung-list") end)
  end

  test "a reviver too busy to forget stops the revival" do
    seed("agt-busy", [session(), %{"kind" => "gave_up"}], DateTime.utc_now())
    Application.put_env(:cosmo_host, :agent_forget_ms, 50)
    reviver = Process.whereis(CosmoHost.Agent.Reviver)
    :ok = :sys.suspend(reviver)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :agent_forget_ms)
      :sys.resume(reviver)
    end)

    opts = [provider: Model, journal: Journal.File, graph: Graph.Memory, tools: []]
    assert {:error, :reviver_busy} = Warden.revive("agt-busy", opts)
    assert Warden.gave_up?(records("agt-busy"))
    assert Agent.whereis("agt-busy") == nil
  end

  test "a stray future timestamp does not make old pending work recent" do
    now = DateTime.utc_now()
    old = DateTime.add(now, -25 * 3600, :second)
    future = DateTime.add(now, 2 * 86_400, :second)

    stamped = [
      Map.merge(session(), %{"turn" => 0, "seq" => 1, "at" => DateTime.to_iso8601(old)}),
      Map.merge(queued(), %{"turn" => 0, "seq" => 2, "at" => DateTime.to_iso8601(old)}),
      %{"kind" => "note", "turn" => 0, "seq" => 3, "at" => DateTime.to_iso8601(future)}
    ]

    :ok = Journal.File.append("agt-future", stamped)
    :ok = Journal.File.close("agt-future")

    :ok =
      Recovery.run(
        journal: Journal.File,
        provider: Model,
        graph: Graph.Memory,
        tools: [counting_tool(:atomics.new(1, []))]
      )

    assert Agent.whereis("agt-future") == nil
    assert of_kind("agt-future", "turn_start") == []
  end

  test "a child recorded after the first session record is left stopped" do
    seed(
      "agt-child-later",
      [session(), session(%{"kind_of" => "child"}), queued()],
      DateTime.utc_now()
    )

    :ok =
      Recovery.run(
        journal: Journal.File,
        provider: Model,
        graph: Graph.Memory,
        tools: [counting_tool(:atomics.new(1, []))]
      )

    assert Agent.whereis("agt-child-later") == nil
    assert of_kind("agt-child-later", "turn_start") == []
  end

  test "recovery stops asking after its bounded rounds" do
    seed("agt-late", [session(), queued()], DateTime.utc_now())
    Application.put_env(:cosmo_host, :patchy_journal, :atomics.new(1, []))
    Application.put_env(:cosmo_host, :agent_recovery_rounds, 3)

    on_exit(fn ->
      Application.delete_env(:cosmo_host, :patchy_journal)
      Application.delete_env(:cosmo_host, :agent_recovery_rounds)
    end)

    opts = [journal: PatchyJournal, provider: Model, graph: Graph.Memory, tools: []]
    assert :ok = Task.async(fn -> Recovery.run(opts) end) |> Task.await(5_000)
  end

  test "records of a warden decision written at once get one seq each" do
    seed("agt-records", [session()], DateTime.utc_now())

    results =
      1..8
      |> Enum.map(fn _ ->
        Task.async(fn -> Warden.record(Journal.File, "agt-records", "gave_up") end)
      end)
      |> Task.await_many(5_000)

    assert Enum.uniq(results) == [:ok]
    gave_up = of_kind("agt-records", "gave_up")
    assert length(gave_up) == 8
    assert gave_up |> Enum.map(& &1["seq"]) |> Enum.uniq() |> length() == 8
  end
end
