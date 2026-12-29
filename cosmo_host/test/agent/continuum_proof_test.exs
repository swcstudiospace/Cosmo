defmodule CosmoHost.Agent.ContinuumProofTest do
  @moduledoc "Proofs for the rows of the modular-continuum check that had none."
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Curator, Graph, Jobs, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  # Refuses any append holding the kind of entry named by `:proof_journal_down`.
  defmodule FlakyJournal do
    @moduledoc false

    def append(id, entries) do
      down = Application.get_env(:cosmo_host, :proof_journal_down)

      if Enum.any?(entries, &(&1["kind"] == down)),
        do: {:error, :disk_full},
        else: Journal.Memory.append(id, entries)
    end

    defdelegate load(id), to: Journal.Memory
  end

  # Refuses to open a turn node while `:proof_graph_down` is set.
  defmodule FlakyGraph do
    @moduledoc false

    def open_turn(id, turn, title, owner) do
      if Application.get_env(:cosmo_host, :proof_graph_down),
        do: {:error, :unreachable},
        else: Graph.Memory.open_turn(id, turn, title, owner)
    end

    defdelegate gate(node, question), to: Graph.Memory
    defdelegate answer_gate(node, decision), to: Graph.Memory
    defdelegate land(node, entries), to: Graph.Memory
    defdelegate hold(node, reason), to: Graph.Memory
    defdelegate resume(node), to: Graph.Memory
  end

  # A scheduler store that reports what it is given.
  defmodule Runs do
    @moduledoc false

    def all("curator"), do: {:ok, []}

    def put(kind, key, value) do
      send(Application.fetch_env!(:cosmo_host, :proof_test_pid), {:put, kind, key, value})
      :ok
    end
  end

  setup do
    on_exit(fn ->
      for key <- [:proof_journal_down, :proof_graph_down, :proof_test_pid],
          do: Application.delete_env(:cosmo_host, key)
    end)
  end

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp block(test) do
    %{
      name: "block",
      class: "read",
      decision: "allow",
      interruptible: true,
      ends_turn: false,
      required: [],
      description: "block",
      schema: %{"type" => "object"},
      timeout_ms: 30_000,
      run: fn _args, _ctx ->
        send(test, :blocking)

        receive do
          :never -> {:ok, "never"}
        end
      end
    }
  end

  defp open(script, opts) do
    start_supervised!({Scripted, script})

    {:ok, id} =
      Agent.open_session(
        Keyword.merge(
          [provider: Scripted, tools: [], journal: Journal.Memory, graph: Graph.Memory],
          opts
        )
      )

    :ok = Agent.subscribe(id)
    id
  end

  defp of_kind(id, kind) do
    {:ok, entries} = Journal.Memory.load(id)
    Enum.filter(entries, &(&1["kind"] == kind))
  end

  test "a steering input stops an interruptible call and reaches the model" do
    call = %{id: "c1", name: "block", args: %{}}
    used = {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
    id = open([used, reply("turned")], tools: [block(self())])

    {:ok, _} = Agent.submit(id, "go")
    assert_receive :blocking, 2_000
    {:ok, steer} = Agent.submit(id, "stop that", lane: "steering")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end", "completed" => true}}, 2_000

    assert Enum.any?(of_kind(id, "queued"), &(&1["id"] == steer))
    assert Enum.any?(of_kind(id, "input"), &(&1["id"] == steer))
    assert [%{"ok" => false, "content" => content}] = of_kind(id, "outcome")
    assert content == "interrupted: new input arrived"
  end

  test "a stalled journal holds the node, and the turn lands once the write goes through" do
    Application.put_env(:cosmo_host, :proof_journal_down, "assistant")
    id = open([reply("done")], journal: FlakyJournal, backoff_ms: {5, 20})

    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "held", "reason" => reason}}, 2_000
    assert reason =~ "journal unavailable"
    assert of_kind(id, "turn_end") == []

    Application.delete_env(:cosmo_host, :proof_journal_down)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end", "completed" => true}}, 2_000

    # The node is written after the journal: let the session finish its work first.
    {:ok, _status} = Agent.status(id)
    ops = Enum.map(Graph.Memory.calls(id), &elem(&1, 0))
    assert [:open_turn, :hold, :resume, :land] = ops
  end

  test "an unreachable graph holds the turn before it starts, and it opens later" do
    Application.put_env(:cosmo_host, :proof_graph_down, true)
    id = open([reply("done")], graph: FlakyGraph, backoff_ms: {5, 20})

    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:agent_event, ^id, %{"event" => "held", "reason" => reason}}, 2_000
    assert reason =~ "graph unavailable"
    assert of_kind(id, "turn_start") == []
    assert Scripted.requests() == []

    Application.delete_env(:cosmo_host, :proof_graph_down)
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end", "completed" => true}}, 2_000
  end

  test "a curator run is recorded before it proposes anything" do
    Application.put_env(:cosmo_host, :proof_test_pid, self())

    registry = fn ->
      send(self(), :curated)
      {:ok, []}
    end

    deps = %{registry: registry}
    state = %{every: 60_000, store: Runs, deps: deps}

    assert {:noreply, ^state} = Curator.handle_info(:curate, state)

    assert {:messages, [{:put, "curator", "last-run", %{"at" => at}}, :curated]} =
             Process.info(self(), :messages)

    assert {:ok, _, _} = DateTime.from_iso8601(at)
  end

  @tag :tmp_dir
  test "a ledger that does not answer cannot hold the job runner's stop", %{tmp_dir: tmp_dir} do
    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.job'", do: Process.sleep(6_000)
      []
    end)

    session = "agt-proof-#{System.unique_integer([:positive])}"
    root = Path.join(System.tmp_dir!(), "cosmo-proof-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    {:ok, _id} = Jobs.start(session, root, "sleep 30", 60_000)

    started = System.monotonic_time(:millisecond)
    :ok = Supervisor.terminate_child(CosmoHost.Agent.Supervisor, Jobs)
    elapsed = System.monotonic_time(:millisecond) - started
    {:ok, _pid} = Supervisor.restart_child(CosmoHost.Agent.Supervisor, Jobs)

    assert elapsed < 4_000
  end

  test "a receipt with no task supervisor is dropped, not raised" do
    :ok = Supervisor.terminate_child(CosmoHost.Agent.Supervisor, CosmoHost.Agent.TaskSupervisor)

    on_exit(fn ->
      Supervisor.restart_child(CosmoHost.Agent.Supervisor, CosmoHost.Agent.TaskSupervisor)
    end)

    assert CosmoHost.Telemetry.record_later("agent.job", "killed", "x", "agent/x") == :ok
  end

  @tag :tmp_dir
  test "a running job stopped with the job runner leaves a receipt", %{tmp_dir: tmp_dir} do
    test = self()

    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.job'", do: send(test, {:receipt, sql})
      []
    end)

    root = Path.join(System.tmp_dir!(), "cosmo-proof-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)

    session = "agt-proof-#{System.unique_integer([:positive])}"
    {:ok, id} = Jobs.start(session, root, "sleep 30", 60_000)

    :ok = Supervisor.terminate_child(CosmoHost.Agent.Supervisor, Jobs)
    {:ok, _pid} = Supervisor.restart_child(CosmoHost.Agent.Supervisor, Jobs)

    assert_receive {:receipt, sql}, 5_000
    assert sql =~ "#{id} stopped with the job runner"
    assert sql =~ "agent/#{session}"
  end
end
