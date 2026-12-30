defmodule CosmoHost.Board.BridgeTest do
  # The board store, the canonical side, the watermark and the application's
  # bridge are process-global.
  use CosmoHostWeb.ConnCase, async: false

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal
  alias CosmoHost.Agent.Provider.Scripted
  alias CosmoHost.Agent.Scheduler.Store
  alias CosmoHost.Board
  alias CosmoHost.Board.{Bridge, Write}

  @moduletag :capture_log

  @operator "test-operator-token-not-a-real-secret"

  defmodule DownStore do
    @behaviour CosmoHost.Agent.Scheduler.Store

    @impl true
    def put(_collection, _key, _value), do: {:error, :down}

    @impl true
    def all(_collection), do: {:error, :down}
  end

  setup do
    path = Path.join(System.tmp_dir!(), "cosmo-bridge-#{System.unique_integer([:positive])}")
    File.write!(path, @operator <> "\n")
    File.chmod!(path, 0o600)

    put_env(CosmoHost.OperatorSurface, token_path: path)
    put_env(Board, canonical: :host)
    put_env(:agent_provider, Scripted)

    # The application's own bridge would deliver beside the one under test.
    :ok = Supervisor.terminate_child(CosmoHost.BoardBridgeTree, Bridge)
    Board.Ledger.reset_memory()
    # Task ids start again, so sessions linked by earlier tests must go too.
    for {_, pid, _, _} <- DynamicSupervisor.which_children(CosmoHost.Agent.SessionSupervisor) do
      DynamicSupervisor.terminate_child(CosmoHost.Agent.SessionSupervisor, pid)
    end

    Elixir.Agent.update(Journal.Memory, fn _ -> %{} end)
    :ok = Store.delete(Store.default(), "board_bridge", "watermark")

    on_exit(fn ->
      File.rm(path)
      {:ok, _pid} = Supervisor.restart_child(CosmoHost.BoardBridgeTree, Bridge)
    end)

    {:ok, %{id: task}} =
      Write.create_task(%{"title" => "t", "prompt" => "p", "waves" => [%{"title" => "w"}]})

    %{task: task}
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:cosmo_host, key)
    Application.put_env(:cosmo_host, key, value)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, key, value)
        :error -> Application.delete_env(:cosmo_host, key)
      end
    end)
  end

  defp stopped_session(task) do
    done = {:ok, %{stop: "end", text: "done", calls: [], usage: nil}}
    start_supervised!({Scripted, [done, done]})
    linked_session(task)
  end

  defp linked_session(task) do
    {:ok, id} = Agent.open_session(tools: [], links: [%{system: "board", key: "#{task}"}])
    :ok = GenServer.stop(Agent.whereis(id))
    id
  end

  # Returns once the bridge has handled everything sent to it before.
  defp start_bridge do
    pid = start_supervised!({Bridge, name: nil})
    :sys.get_state(pid)
    pid
  end

  defp reply(conn, task, body) do
    conn
    |> put_req_header("authorization", "Bearer " <> @operator)
    |> put_req_header("content-type", "application/json")
    |> post("/board/tasks/#{task}/replies", Jason.encode!(%{body: body}))
    |> json_response(200)
  end

  defp queued(id) do
    {:ok, records} = Journal.Memory.load(id)
    for %{"kind" => "queued"} = record <- records, do: record["content"]
  end

  test "a reply reaches the stopped session of the task once", %{conn: conn, task: task} do
    id = stopped_session(task)
    bridge = start_bridge()

    assert %{"delivered_to" => ^id} = reply(conn, task, "use the staging key")
    :sys.get_state(bridge)
    send(bridge, {:board, :mirror, :imported, nil})
    :sys.get_state(bridge)

    assert queued(id) == ["use the staging key"]
  end

  test "a reply written while the bridge was down is delivered when it starts", %{
    conn: conn,
    task: task
  } do
    id = stopped_session(task)
    start_bridge()
    :ok = stop_supervised(Bridge)

    reply(conn, task, "go ahead")
    assert queued(id) == []

    start_bridge()
    assert queued(id) == ["go ahead"]

    :ok = stop_supervised(Bridge)
    start_bridge()
    assert queued(id) == ["go ahead"]
  end

  test "an undeliverable reply does not have later ones delivered again", %{
    conn: conn,
    task: stuck
  } do
    {:ok, %{id: task}} =
      Write.create_task(%{"title" => "u", "prompt" => "p", "waves" => [%{"title" => "w"}]})

    given_up = stopped_session(stuck)
    {:ok, records} = Journal.Memory.load(given_up)
    seq = Enum.max(Enum.map(records, & &1["seq"])) + 1
    :ok = Journal.Memory.append(given_up, [%{"kind" => "gave_up", "seq" => seq, "turn" => 0}])

    first = linked_session(task)
    bridge = start_bridge()
    reply(conn, stuck, "cannot arrive")
    reply(conn, task, "deploy it")
    :sys.get_state(bridge)
    assert queued(first) == ["deploy it"]

    second = linked_session(task)
    send(bridge, :retry)
    :sys.get_state(bridge)

    assert queued(second) == []
    assert queued(given_up) == []
  end

  test "a reply written before the first pass could run is not taken for history", %{
    conn: conn,
    task: task
  } do
    id = stopped_session(task)
    store = Application.fetch_env!(:cosmo_host, :agent_store)
    put_env(:agent_store, CosmoHost.Board.BridgeTest.DownStore)
    bridge = start_bridge()
    Application.put_env(:cosmo_host, :agent_store, store)

    reply(conn, task, "first words")
    :sys.get_state(bridge)

    assert queued(id) == ["first words"]
  end

  test "a reply on an unlinked task is delivered to no one", %{conn: conn, task: task} do
    assert %{"ok" => true, "delivered_to" => nil} = reply(conn, task, "anyone?")
  end
end
