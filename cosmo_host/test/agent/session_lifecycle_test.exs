defmodule CosmoHost.Agent.SessionLifecycleTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Graph
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted

  @moduletag :capture_log

  # The memory journal; the session process's own load waits to be released.
  defmodule BlockingJournal do
    @moduledoc false
    @behaviour CosmoHost.Agent.Journal

    alias CosmoHost.Agent.Journal

    @impl true
    def load(id) do
      if Registry.keys(CosmoHost.Agent.Registry, self()) != [] do
        send(Application.fetch_env!(:cosmo_host, :blocking_journal), {:loading, self()})

        receive do
          :release -> :ok
        end
      end

      Journal.Memory.load(id)
    end

    @impl true
    defdelegate append(id, entries), to: Journal.Memory
    @impl true
    defdelegate sessions(), to: Journal.Memory
    @impl true
    defdelegate search(query, limit), to: Journal.Memory
  end

  defmodule FlakyGraph do
    @moduledoc false
    @behaviour CosmoHost.Agent.Graph

    def open_turn(session_id, n, title, owner) do
      if Application.get_env(:cosmo_host, :graph_down),
        do: {:error, :down},
        else: Graph.Memory.open_turn(session_id, n, title, owner)
    end

    defdelegate gate(node_id, question), to: Graph.Memory
    defdelegate answer_gate(node_id, decision), to: Graph.Memory
    defdelegate land(node_id, entries), to: Graph.Memory
    defdelegate hold(node_id, reason), to: Graph.Memory
    defdelegate resume(node_id), to: Graph.Memory
  end

  # A journal damaged in the middle: it raises where it is.
  defmodule DamagedJournal do
    @moduledoc false

    def load(_id), do: raise("journal x is corrupt at byte 42")
    def sessions, do: {:ok, ["agt-00000000000bad00"]}
  end

  # Holds inputs with a "#" until the test lets them go.
  defmodule HeldPreparation do
    def needed?(content), do: String.contains?(content, "#")

    def run(content, _provider, _opts) do
      send(Application.fetch_env!(:cosmo_host, :lifecycle_test_pid), {:preparing, self()})

      receive do
        {:go, added} -> {content <> "\n\n" <> added, nil}
      end
    end
  end

  defmodule RefusingInputs do
    alias CosmoHost.Agent.Journal

    def load(id), do: Journal.Memory.load(id)

    def append(id, entries) do
      if Enum.any?(entries, &(&1["kind"] == "queued")),
        do: {:error, :enospc},
        else: Journal.Memory.append(id, entries)
    end
  end

  defmodule RefusingAppend do
    def load(_id), do: {:ok, []}
    def append(_id, _entries), do: {:error, :disk_full}
  end

  setup do
    on_exit(fn ->
      Application.delete_env(:cosmo_host, :blocking_journal)
      Application.delete_env(:cosmo_host, :graph_down)
      Application.delete_env(:cosmo_host, :lifecycle_test_pid)
    end)
  end

  defp opts(extra \\ []) do
    test = self()

    block = %{
      name: "block",
      class: "execute",
      decision: "allow",
      interruptible: false,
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

    Keyword.merge(
      [provider: Scripted, tools: [block], journal: Journal.Memory, graph: Graph.Memory],
      extra
    )
  end

  defp script(replies), do: start_supervised!({Scripted, replies})

  defp reply(text), do: {:ok, %{stop: "end", text: text, calls: [], usage: nil}}

  defp use_block do
    call = %{id: "c1", name: "block", args: %{}}
    {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}}
  end

  defp open(extra \\ []) do
    {:ok, id} = Agent.open_session(opts(extra))
    :ok = Agent.subscribe(id)
    id
  end

  defp turn_end(id) do
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"} = entry}, 5_000
    entry
  end

  defp stop(id), do: :ok = GenServer.stop(Agent.whereis(id))

  defp queued(id) do
    {:ok, records} = Journal.Memory.load(id)
    Enum.filter(records, &(&1["kind"] == "queued"))
  end

  # A journal left by a host that stopped mid-turn.
  defp unfinished do
    id = "agt-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    input = %{"id" => "in-1", "lane" => "follow_up", "source" => "operator", "content" => "go"}

    records = [
      %{"kind" => "session", "turn" => 0, "title" => "t", "owner" => "operator", "tools" => []},
      Map.merge(input, %{"kind" => "queued", "turn" => 0}),
      %{"kind" => "turn_start", "turn" => 1, "node_id" => "agent-x/turn-1"},
      Map.merge(input, %{"kind" => "input", "turn" => 1})
    ]

    stamped =
      for {record, seq} <- Enum.with_index(records, 1),
          do: Map.merge(record, %{"seq" => seq, "at" => "2026-01-01T00:00:00Z"})

    :ok = Journal.Memory.append(id, stamped)
    :ok = Agent.subscribe(id)
    id
  end

  test "a journal whose load blocks does not delay opening another session" do
    Application.put_env(:cosmo_host, :blocking_journal, self())
    script([])
    slow = open()
    stop(slow)

    revival = Task.async(fn -> Agent.revive(slow, opts(journal: BlockingJournal)) end)
    assert_receive {:loading, loading}, 5_000

    assert {:ok, _other} = Agent.open_session(opts())

    send(loading, :release)
    assert {:ok, ^loading} = Task.await(revival)
  end

  test "a journal that refuses the first write fails the open" do
    assert {:error, :disk_full} = Agent.open_session(opts(journal: RefusingAppend))
  end

  test "an input the journal cannot take is refused as unavailable" do
    id = open(journal: RefusingInputs)
    assert {:error, :journal_unavailable} = Agent.submit(id, "go")
  end

  test "a retry admits the input held after the kernel was lost" do
    previous = Application.fetch_env(:cosmo_host, :agent_core_binary)

    restore = fn ->
      case previous do
        {:ok, binary} -> Application.put_env(:cosmo_host, :agent_core_binary, binary)
        :error -> Application.delete_env(:cosmo_host, :agent_core_binary)
      end
    end

    on_exit(restore)
    Application.put_env(:cosmo_host, :agent_core_binary, System.find_executable("false"))
    script([reply("back")])
    id = open()
    {:ok, input} = Agent.submit(id, "go")

    assert %{"reason" => "kernel_lost"} = turn_end(id)
    assert {:ok, %{"state" => "held", "queued" => 1}} = Agent.status(id)

    restore.()
    assert {:ok, %{"input_id" => nil}} = Agent.retry(id)
    assert %{"completed" => true} = turn_end(id)

    {:ok, transcript} = Agent.transcript(id)
    assert [%{"id" => ^input}] = Enum.filter(transcript, &(&1["kind"] == "input"))
  end

  test "a pause stops a plan in the making, a resume plans again" do
    Application.put_env(:cosmo_host, :lifecycle_test_pid, self())
    script([reply("planned")])
    id = open(preparation: HeldPreparation)

    {:ok, _} = Agent.submit(id, "#plan this")
    assert_receive {:preparing, worker}, 2_000
    monitor = Process.monitor(worker)

    assert :ok = Agent.halt(id)
    assert_receive {:DOWN, ^monitor, :process, ^worker, _}, 2_000
    assert {:ok, %{"state" => "halted", "queued" => 1}} = Agent.status(id)

    assert :ok = Agent.resume(id)
    assert_receive {:preparing, again}, 2_000
    send(again, {:go, "the plan"})
    assert %{"completed" => true} = turn_end(id)

    assert [%{content: content}] = hd(Scripted.requests()).messages
    assert content =~ "the plan"
  end

  test "a wait the bridge asked for is still spread by the backoff" do
    script([{:error, {:capacity, %{message: "busy", retry_after_ms: 600_000}}}])
    id = open(backoff_ms: {100_000, 100_000})
    {:ok, _} = Agent.submit(id, "go")

    assert_receive {:agent_event, ^id, %{"event" => "held"}}, 2_000
    timer = :sys.get_state(Agent.whereis(id)).turn.capacity_timer
    assert Process.read_timer(timer) > 640_000
    assert :ok = Agent.cancel(id)
  end

  test "a given-up session still refuses to start with :gave_up" do
    id = unfinished()
    :ok = Journal.Memory.append(id, [%{"kind" => "gave_up", "seq" => 9, "turn" => 1}])

    assert {:error, :gave_up} = Agent.revive(id, opts())
    assert {:error, :gave_up} = Agent.submit(id, "go")
    assert Agent.whereis(id) == nil
  end

  test "a session stalled on the graph says why until the graph answers" do
    Application.put_env(:cosmo_host, :graph_down, true)
    script([reply("done")])
    id = open(graph: FlakyGraph)
    {:ok, _} = Agent.submit(id, "go")

    assert_receive {:agent_event, ^id, %{"event" => "held"}}, 5_000

    assert {:ok, %{"state" => "held", "held_reason" => "graph unavailable:" <> _} = status} =
             Agent.status(id)

    assert is_binary(status["held_since"])

    Application.delete_env(:cosmo_host, :graph_down)
    assert %{"completed" => true} = turn_end(id)

    assert {:ok, %{"held_reason" => nil, "held_since" => nil, "stall" => nil}} =
             Agent.status(id)
  end

  test "retry takes up a failed turn without operator text, and only a failed one" do
    failed = {:error, {:dispatch_failed, "dsp-1", "failed"}}
    script([failed, failed, reply("back")])
    id = open()
    {:ok, _} = Agent.submit(id, "go")
    assert %{"reason" => "provider_failed"} = turn_end(id)

    assert {:ok, %{"input_id" => "in-" <> _}} = Agent.retry(id)
    assert %{"completed" => true} = turn_end(id)

    assert Enum.any?(
             List.last(Scripted.requests()).messages,
             &(to_string(&1.content) =~ "Retry:")
           )

    assert {:error, :nothing_to_retry} = Agent.retry(id)
  end

  test "halt holds the queued inputs across a restart, resume runs them in order" do
    script([use_block(), reply("one"), reply("two"), reply("three")])
    id = open()
    {:ok, _} = Agent.submit(id, "go")
    assert_receive :blocking, 5_000
    {:ok, _} = Agent.submit(id, "a")
    {:ok, _} = Agent.submit(id, "b")

    assert :ok = Agent.halt(id)
    assert %{"completed" => false} = turn_end(id)
    assert {:ok, %{"state" => "halted", "queued" => 2}} = Agent.status(id)

    stop(id)
    assert {:ok, %{"state" => "halted", "halted" => true}} = Agent.status(id)
    assert {:ok, _} = Agent.revive(id, opts())
    assert {:ok, %{"state" => "halted", "queued" => 2}} = Agent.status(id)
    assert length(Scripted.requests()) == 1

    assert :ok = Agent.resume(id)
    assert_receive {:agent_event, ^id, %{"kind" => "input", "content" => "a"}}, 5_000
    assert_receive {:agent_event, ^id, %{"kind" => "input", "content" => "b"}}, 5_000

    {:ok, transcript} = Agent.transcript(id)

    assert for(%{"kind" => "input"} = input <- transcript, do: input["content"]) == [
             "go",
             "a",
             "b"
           ]
  end

  test "halt with drop_queued empties the queue" do
    script([use_block()])
    id = open()
    {:ok, _} = Agent.submit(id, "go")
    assert_receive :blocking, 5_000
    {:ok, _} = Agent.submit(id, "a")

    assert :ok = Agent.halt(id, drop_queued: true)
    turn_end(id)
    assert {:ok, %{"queued" => 0}} = Agent.status(id)
    stop(id)
    assert {:ok, %{"queued" => 0, "state" => "halted"}} = Agent.status(id)
  end

  test "halting a stopped unfinished session makes no model request" do
    script([reply("never")])
    id = unfinished()

    assert :ok = Agent.halt(id)
    assert Agent.whereis(id) == nil
    assert {:ok, _} = Agent.revive(id, opts())

    assert %{"completed" => false} = turn_end(id)
    assert Scripted.requests() == []
  end

  test "a start waits for a write to the stopped session, so the write is not lost" do
    script([reply("never")])
    id = unfinished()

    revival =
      CosmoHost.Agent.Warden.locked(id, fn ->
        revival = Task.async(fn -> Agent.revive(id, opts()) end)
        assert Task.yield(revival, 200) == nil
        assert Agent.whereis(id) == nil
        :ok = CosmoHost.Agent.Warden.halt(id, false)
        revival
      end)

    assert {:ok, _} = Task.await(revival, 30_000)
    assert %{"completed" => false} = turn_end(id)
    assert {:ok, %{"halted" => true}} = Agent.status(id)
    assert Scripted.requests() == []
  end

  test "reading a stopped unfinished session resumes nothing; revive does" do
    script([reply("again")])
    id = unfinished()

    assert {:ok, %{"state" => "held", "queued" => 0}} = Agent.status(id)
    assert {:ok, [%{"kind" => "input"}]} = Agent.transcript(id)
    assert Agent.whereis(id) == nil
    assert Scripted.requests() == []

    assert {:ok, _} = Agent.revive(id, opts())
    assert %{"completed" => true} = turn_end(id)
  end

  test "an input submitted again under its key is recorded once, also after a restart" do
    script([reply("done")])
    id = open()

    assert {:ok, input} = Agent.submit(id, "go", key: "k-1")
    turn_end(id)
    assert {:ok, ^input} = Agent.submit(id, "go", key: "k-1")
    stop(id)
    {:ok, _} = Agent.revive(id, opts())
    assert {:ok, ^input} = Agent.submit(id, "go", key: "k-1")

    assert [_] = queued(id)
    assert {:error, :invalid_key} = Agent.submit(id, "go", key: "")
  end

  test "a damaged journal is listed as unreadable and says where" do
    previous = Application.get_env(:cosmo_host, :agent_journal)
    Application.put_env(:cosmo_host, :agent_journal, DamagedJournal)
    on_exit(fn -> Application.put_env(:cosmo_host, :agent_journal, previous) end)
    id = "agt-00000000000bad00"

    assert {:ok, %{"state" => "unreadable", "held_reason" => error}} = Agent.status(id)
    assert error =~ "corrupt at byte 42"
    assert [%{kind: :unreadable}] = Enum.filter(Agent.attention(), &(&1.id == id))
    assert {:error, :corrupt_journal} = Agent.transcript(id)
    assert {:error, :corrupt_journal} = Agent.revive(id)
  end

  test "links survive a restart and find the session" do
    issue = "CORE-#{System.unique_integer([:positive])}"
    id = open(links: [%{system: "plane", issue: issue}])
    assert :ok = Agent.add_link(id, %{"system" => "github", "repo" => "o/r", "pr" => 7})
    stop(id)

    assert Agent.find_by_link("plane:" <> issue) == [id]
    assert id in Agent.find_by_link(%{system: "github", key: "o/r#7"})

    assert {:ok, %{"links" => [%{"key" => ^issue}, %{"key" => "o/r#7"}]}} = Agent.status(id)
    assert Agent.whereis(id) == nil

    assert {:error, :invalid_link} = Agent.open_session(opts(links: [%{system: "jira"}]))
  end

  test "concurrent open_or_resume for one link returns one session" do
    link = %{system: "plane", key: "CORE-#{System.unique_integer([:positive])}"}

    results =
      1..4
      |> Enum.map(fn _ -> Task.async(fn -> Agent.open_or_resume(link, opts()) end) end)
      |> Task.await_many(30_000)

    assert [{:ok, _}] = Enum.uniq(results)
  end
end
