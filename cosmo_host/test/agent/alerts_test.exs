defmodule CosmoHost.Agent.AlertsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Alerts, Graph, Journal}
  alias CosmoHost.Agent.Provider.Scripted

  @event [:cosmo_host, :agent, :session]

  # Kills the session as it opens a turn.
  defmodule DyingGraph do
    @moduledoc false
    @behaviour CosmoHost.Agent.Graph

    def open_turn(_session_id, _n, _title, _owner), do: Process.exit(self(), :kill)

    defdelegate gate(node_id, question), to: Graph.Memory
    defdelegate answer_gate(node_id, decision), to: Graph.Memory
    defdelegate land(node_id, entries), to: Graph.Memory
    defdelegate hold(node_id, reason), to: Graph.Memory
    defdelegate resume(node_id), to: Graph.Memory
  end

  setup do
    previous = Application.fetch_env(:cosmo_host, :agent_alerts)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_alerts, old)
        :error -> Application.delete_env(:cosmo_host, :agent_alerts)
      end
    end)

    configure("http://alerts.invalid/hook")
  end

  # The threshold is far off: a test runs the check itself, so nothing depends on timing.
  defp configure(url) do
    test = self()

    post = fn url, body ->
      send(test, {:posted, url, body})
      :ok
    end

    Application.put_env(:cosmo_host, :agent_alerts, url: url, post: post, after_ms: 600_000)
  end

  defp emit(event, id, reason) do
    :telemetry.execute(@event, %{count: 1}, %{event: event, session: id, reason: reason})
  end

  defp unique_id, do: "alerts-#{System.unique_integer([:positive])}"

  # Returns once Alerts has handled what was sent to it before.
  defp waiting, do: :sys.get_state(Alerts)

  # A session waiting for the approval of its one tool call.
  defp ask(opts \\ []) do
    handler = "alerts-test-#{System.unique_integer([:positive])}"
    test = self()

    :ok =
      :telemetry.attach(
        handler,
        @event,
        fn _, _, meta, _ -> send(test, {:session_event, meta}) end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    call = %{id: "c1", name: "deploy", args: %{}}

    start_supervised!(
      {Scripted,
       [
         {:ok, %{stop: "tool_use", text: nil, calls: [call], usage: nil}},
         {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
       ]}
    )

    deploy = %{
      name: "deploy",
      class: "execute",
      decision: "ask",
      interruptible: false,
      ends_turn: false,
      required: [],
      description: "deploy",
      schema: %{"type" => "object"},
      timeout_ms: 5_000,
      run: fn _args, _ctx -> {:ok, "deployed"} end
    }

    id = open([tools: [deploy]] ++ opts)
    :ok = Agent.subscribe(id)
    {:ok, _} = Agent.submit(id, "go")
    assert_receive {:session_event, %{session: ^id, event: :approval}}, 5_000
    id
  end

  test "a given-up session is posted once, with its id and only the reason's name" do
    id = unique_id()
    emit(:gave_up, id, {:crashed, "secret argument"})

    assert_receive {:posted, "http://alerts.invalid/hook", body}, 5_000
    assert body == %{session_id: id, kind: "given_up", reason: "crashed"}
    waiting()
    refute_receive {:posted, _, _}, 100
  end

  @tag :tmp_dir
  @tag :capture_log
  test "a crash loop the reviver gives up is posted once and leaves a receipt", %{
    tmp_dir: tmp_dir
  } do
    test = self()

    CosmoHost.TestDatabend.start!(tmp_dir, fn sql ->
      if sql =~ "'agent.alert'", do: send(test, {:receipt, sql})
      []
    end)

    # Given up at the fifth failure, however quick they were.
    window = Application.fetch_env(:cosmo_host, :agent_give_up_after_ms)
    Application.put_env(:cosmo_host, :agent_give_up_after_ms, 0)

    on_exit(fn ->
      case window do
        {:ok, old} -> Application.put_env(:cosmo_host, :agent_give_up_after_ms, old)
        :error -> Application.delete_env(:cosmo_host, :agent_give_up_after_ms)
      end
    end)

    start_supervised!({Scripted, []})

    {:ok, id} =
      Agent.open_session(
        provider: Scripted,
        journal: Journal.Memory,
        graph: DyingGraph,
        tools: []
      )

    {:ok, _} = Agent.submit(id, "go")

    assert_receive {:posted, "http://alerts.invalid/hook", %{session_id: ^id, kind: "given_up"}},
                   20_000

    assert_receive {:receipt, sql}, 5_000
    assert sql =~ "session=#{id} kind=given_up"
    assert sql =~ "'sent'"
    refute_receive {:posted, _, _}, 100
  end

  test "an approval still unanswered at the threshold is posted once" do
    id = ask()
    key = {id, "waiting_approval"}
    assert Map.has_key?(waiting(), key)
    refute_received {:posted, _, _}

    send(Alerts, {:check, key})
    assert_receive {:posted, _, %{session_id: ^id, kind: "waiting_approval"}}, 5_000

    send(Alerts, {:check, key})
    waiting()
    refute_receive {:posted, _, _}, 100
  end

  test "an approval answered before the threshold is not posted" do
    id = ask()
    :ok = Agent.answer_approval(id, "c1", true, principal: "operator")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000

    send(Alerts, {:check, {id, "waiting_approval"}})
    refute Map.has_key?(waiting(), {id, "waiting_approval"})
    refute_receive {:posted, _, _}, 100
  end

  defp open(opts) do
    {:ok, id} =
      Agent.open_session(
        opts ++ [provider: Scripted, journal: Journal.Memory, graph: Graph.Memory]
      )

    on_exit(fn ->
      if pid = Agent.whereis(id),
        do: DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end)

    id
  end

  test "an approval asked by a child session is posted" do
    id = ask(kind: "child")

    send(Alerts, {:check, {id, "waiting_approval"}})
    assert_receive {:posted, _, %{session_id: ^id, kind: "waiting_approval"}}, 5_000
  end

  test "a later question is posted after the first was answered" do
    start_supervised!({Scripted, [{:ok, %{stop: "end", text: "ok", calls: [], usage: nil}}]})
    id = open(tools: [])
    :ok = Agent.subscribe(id)
    key = {id, "waiting_question"}

    {:ok, first} = Agent.ask_question(id, "which region?", [])
    send(Alerts, {:check, key})
    assert_receive {:posted, _, %{session_id: ^id, kind: "waiting_question"}}, 5_000

    {:ok, _} = Agent.answer_question(id, first, "eu", principal: "operator")
    assert_receive {:agent_event, ^id, %{"kind" => "turn_end"}}, 5_000

    {:ok, _} = Agent.ask_question(id, "which zone?", [])
    send(Alerts, {:check, key})
    assert_receive {:posted, _, %{session_id: ^id, kind: "waiting_question"}}, 5_000
  end

  test "a restart takes up what already waits" do
    start_supervised!({Scripted, []})
    id = open(tools: [])
    {:ok, _} = Agent.ask_question(id, "which region?", [])

    old = Process.whereis(Alerts)
    ref = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^ref, :process, ^old, _}, 5_000
    restarted(old, 500)

    assert Map.has_key?(waiting(), {id, "waiting_question"})
  end

  defp restarted(old, tries) when tries > 0 do
    case Process.whereis(Alerts) do
      pid when pid not in [nil, old] ->
        pid

      _ ->
        Process.sleep(10)
        restarted(old, tries - 1)
    end
  end

  test "without a webhook url nothing is sent or remembered" do
    configure(nil)
    id = unique_id()
    emit(:gave_up, id, :boom)
    emit(:held, id, :capacity)

    refute Map.has_key?(waiting(), {id, "held"})
    refute_receive {:posted, _, _}, 100
  end
end
