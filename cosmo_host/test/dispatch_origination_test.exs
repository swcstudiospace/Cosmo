defmodule CosmoHost.DispatchOriginationTest do
  @moduledoc "Concurrent originations respect the dedupe key and the bounds."
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Dispatch

  @moduletag :tmp_dir

  # A fake Databend holding the inserted dispatch rows. Reads answer slowly, so
  # callers that are not serialised see the same state.
  defmodule Databend do
    @behaviour Plug

    @impl true
    def init(rows), do: rows

    @impl true
    def call(conn, rows) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      data = answer(Jason.decode!(body)["sql"], rows)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{"state" => "Succeeded", "data" => data}))
    end

    defp answer("SELECT count() FROM dispatches WHERE status" <> _, rows),
      do: slowly([[Enum.count(Agent.get(rows, & &1), &(&1.status != "FAILED"))]])

    defp answer("SELECT count() FROM dispatches" <> _, rows),
      do: slowly([[length(Agent.get(rows, & &1))]])

    defp answer("SELECT dispatch_id" <> _ = sql, rows) do
      found = Enum.find(Agent.get(rows, & &1), &String.contains?(sql, "'#{&1.key}'"))

      case found do
        nil -> slowly([])
        row -> slowly([[row.id, "corr-" <> row.key, row.status, row.stage]])
      end
    end

    defp answer("DELETE FROM dispatches WHERE dispatch_id = " <> id, rows) do
      Agent.update(rows, fn all -> Enum.reject(all, &("'#{&1.id}'" == id)) end)
      []
    end

    defp answer("INSERT INTO dispatches VALUES ('" <> values, rows) do
      [id, _corr, key, _caller, _title, _tier, _reason, _board, status, stage | _] =
        String.split(values, "','")

      Agent.update(rows, &[%{id: id, key: key, status: status, stage: stage} | &1])
      []
    end

    defp answer(_sql, _rows), do: []

    defp slowly(data) do
      Process.sleep(20)
      data
    end
  end

  # Stands in for the flow connection, which is disabled in tests.
  defmodule Flow do
    use GenServer

    def start_link(answer),
      do: GenServer.start_link(__MODULE__, answer, name: CosmoHost.Continuum.Flow)

    def answer(answer), do: GenServer.call(CosmoHost.Continuum.Flow, {:answer, answer})

    @impl true
    def init(answer), do: {:ok, answer}

    @impl true
    def handle_call({:answer, answer}, _from, _old), do: {:reply, :ok, answer}
    # A function answers for itself, to break something else at publish time.
    def handle_call({:publish_bridge_event, _, _}, _from, answer),
      do: {:reply, if(is_function(answer), do: answer.(), else: answer), answer}

    def handle_call(_other, _from, answer), do: {:reply, {:error, :flow_unavailable}, answer}
  end

  setup %{tmp_dir: tmp} do
    {:ok, rows} = Agent.start_link(fn -> [] end)
    supervisor = CosmoHost.Continuum.Supervisor
    :ok = Supervisor.terminate_child(supervisor, CosmoHost.Continuum.Flow)
    # Runs after the stand-in, started below, has been stopped.
    on_exit(fn -> Supervisor.restart_child(supervisor, CosmoHost.Continuum.Flow) end)
    start_supervised!({Flow, {:ok, 1}})

    server =
      start_supervised!(
        {Bandit, plug: {Databend, rows}, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    password = Path.join(tmp, "password")
    File.write!(password, "not-a-real-password\n")
    previous = Application.fetch_env(:cosmo_host, Ledger)

    Application.put_env(:cosmo_host, Ledger,
      enabled: true,
      url: "http://127.0.0.1:#{port}",
      password_path: password
    )

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:cosmo_host, Ledger, old)
        :error -> Application.delete_env(:cosmo_host, Ledger)
      end
    end)

    %{rows: rows}
  end

  defp concurrently(count, fun) do
    1..count
    |> Task.async_stream(fun, max_concurrency: count, timeout: 60_000)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  test "the in-flight bound holds under concurrent callers", %{rows: rows} do
    results = concurrently(8, &Dispatch.originate("haiku", "work order #{&1}", "key-#{&1}"))

    assert length(Agent.get(rows, & &1)) == Dispatch.max_in_flight()
    refused = Enum.count(results, &match?({:error, "dispatch refused: in-flight bound" <> _}, &1))
    assert refused == 8 - Dispatch.max_in_flight()
  end

  test "one idempotency key originates once under concurrent callers", %{rows: rows} do
    concurrently(5, fn _ -> Dispatch.originate("haiku", "the same work", "dup") end)

    assert [%{key: "dup"}] = Agent.get(rows, & &1)
  end

  test "a failed publish leaves no QUEUED row and a retry keeps the dispatch id",
       %{rows: rows} do
    Flow.answer({:error, :flow_unavailable})
    assert {:error, "dispatch: " <> _} = Dispatch.originate("haiku", "the work", "retry")
    assert [%{id: id, status: "FAILED"}] = Agent.get(rows, & &1)

    Flow.answer({:ok, 1})

    assert {:ok, %{"dispatch_id" => ^id, "duplicate_suppressed" => false, "status" => "QUEUED"}} =
             Dispatch.originate("haiku", "the work", "retry")

    assert [%{id: ^id, status: "QUEUED"}] = Agent.get(rows, & &1)
  end

  test "a ledger that raises while the row is marked FAILED still returns the error" do
    config = Application.fetch_env!(:cosmo_host, Ledger)

    Flow.answer(fn ->
      Application.put_env(:cosmo_host, Ledger, Keyword.put(config, :url, :broken))
      {:error, :flow_unavailable}
    end)

    assert {:error, "dispatch: " <> _} = Dispatch.originate("haiku", "the work", "broken")
  end
end
