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
    def init(tables), do: tables

    @impl true
    def call(conn, {rows, events}) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      sql = Jason.decode!(body)["sql"]

      if String.starts_with?(sql, "UPDATE") and
           Application.get_env(:cosmo_host, :test_reject_marks, false) do
        Plug.Conn.send_resp(conn, 400, "rejected")
      else
        data = answer(sql, rows, events)

        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, Jason.encode!(%{"state" => "Succeeded", "data" => data}))
      end
    end

    defp answer("SELECT count() FROM dispatches WHERE status" <> _, rows, _),
      do: slowly([[Enum.count(Agent.get(rows, & &1), &(&1.status != "FAILED"))]])

    defp answer("SELECT count() FROM dispatches" <> _, rows, _),
      do: slowly([[length(Agent.get(rows, & &1))]])

    defp answer("SELECT dispatch_id" <> _ = sql, rows, _) do
      found = Enum.find(Agent.get(rows, & &1), &String.contains?(sql, "'#{&1.key}'"))

      case found do
        nil -> slowly([])
        row -> slowly([[row.id, "corr-" <> row.key, row.status, row.stage]])
      end
    end

    defp answer("DELETE FROM dispatches WHERE dispatch_id = " <> id, rows, _) do
      Agent.update(rows, fn all -> Enum.reject(all, &("'#{&1.id}'" == id)) end)
      []
    end

    defp answer("INSERT INTO dispatches VALUES ('" <> values, rows, _) do
      [id, _corr, key, _caller, _title, _tier, _reason, _board, status, stage | _] =
        String.split(values, "','")

      Agent.update(rows, &[%{id: id, key: key, status: status, stage: stage} | &1])
      []
    end

    # Marks apply only to a QUEUED row.
    defp answer("UPDATE dispatches SET " <> sql, rows, _) do
      [_, id] = Regex.run(~r/WHERE dispatch_id = '([^']+)' AND status = 'QUEUED'/, sql)
      [_, stage] = Regex.run(~r/stage_name = '([^']+)'/, sql)
      failed? = String.starts_with?(sql, "status = 'FAILED'")

      Agent.update(rows, fn all ->
        Enum.map(all, fn
          %{id: ^id, status: "QUEUED"} = row ->
            %{row | stage: stage, status: if(failed?, do: "FAILED", else: "QUEUED")}

          row ->
            row
        end)
      end)

      []
    end

    defp answer("INSERT INTO events VALUES (" <> values, _rows, events) do
      [_, id, seq, class, author, payload, ts] =
        Regex.run(~r/\A'([^']+)',(\d+),'([^']+)','([^']+)','(.*)','([^']+)'\)\z/s, values)

      payload = payload |> String.replace("''", "'") |> String.replace("\\\\", "\\")
      Agent.update(events, &(&1 ++ [{id, [seq, class, author, payload, ts]}]))
      []
    end

    defp answer("SELECT seq, event_class" <> _ = sql, _rows, events),
      do: for({id, row} <- Agent.get(events, & &1), String.contains?(sql, "'#{id}'"), do: row)

    defp answer(_sql, _rows, _events), do: []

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
    def handle_call({:publish_bridge_event, _, message, msg_id}, _from, answer) do
      reply = if is_function(answer), do: answer.(message, msg_id), else: answer
      {:reply, reply, answer}
    end

    def handle_call(_other, _from, answer), do: {:reply, {:error, :flow_unavailable}, answer}
  end

  setup %{tmp_dir: tmp} do
    {:ok, rows} = Agent.start_link(fn -> [] end)
    {:ok, events} = Agent.start_link(fn -> [] end)
    on_exit(fn -> Application.delete_env(:cosmo_host, :dispatch_unsettled) end)
    supervisor = CosmoHost.Continuum.Supervisor
    :ok = Supervisor.terminate_child(supervisor, CosmoHost.Continuum.Flow)
    # Runs after the stand-in, started below, has been stopped.
    on_exit(fn -> Supervisor.restart_child(supervisor, CosmoHost.Continuum.Flow) end)
    start_supervised!({Flow, {:ok, 1}})

    server =
      start_supervised!(
        {Bandit, plug: {Databend, {rows, events}}, port: 0, ip: :loopback, startup_log: false}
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

  test "a ledger that raises while the row is marked FAILED frees the slot once it is back",
       %{rows: rows} do
    config = Application.fetch_env!(:cosmo_host, Ledger)

    Flow.answer(fn _message, _msg_id ->
      Application.put_env(:cosmo_host, Ledger, Keyword.put(config, :url, :broken))
      {:error, :flow_unavailable}
    end)

    assert {:error, "dispatch: " <> _} = Dispatch.originate("haiku", "the work", "broken")
    assert [%{status: "QUEUED"}] = Agent.get(rows, & &1)

    Application.put_env(:cosmo_host, Ledger, config)
    Flow.answer({:ok, 1})
    assert {:ok, _} = Dispatch.originate("haiku", "other work", "next")
    assert %{status: "FAILED"} = Enum.find(Agent.get(rows, & &1), &(&1.key == "broken"))
  end

  test "a mark still pending does not fail the row once it is originated again",
       %{rows: rows} do
    on_exit(fn -> Application.delete_env(:cosmo_host, :test_reject_marks) end)
    Application.put_env(:cosmo_host, :test_reject_marks, true)
    Flow.answer({:error, :flow_unavailable})
    assert {:error, "dispatch: " <> _} = Dispatch.originate("haiku", "the work", "stale")

    Flow.answer({:ok, 1})

    assert {:ok, %{"duplicate_suppressed" => false}} =
             Dispatch.originate("haiku", "the work", "stale")

    Application.delete_env(:cosmo_host, :test_reject_marks)
    assert {:ok, _} = Dispatch.originate("haiku", "other work", "next")
    assert %{status: "QUEUED"} = Enum.find(Agent.get(rows, & &1), &(&1.key == "stale"))
  end

  test "an unknown publish outcome keeps its slot and a retry publishes the same events",
       %{rows: rows} do
    test = self()

    answer = fn reply ->
      fn message, msg_id ->
        send(test, {:published, msg_id, message})
        if message["class"] == "dispatch.intent", do: reply, else: {:ok, 1}
      end
    end

    Flow.answer(answer.({:error, :timeout}))
    assert {:error, why} = Dispatch.originate("haiku", "the work", "lost")
    assert why =~ "outcome unknown"
    assert [%{id: id, status: "QUEUED", stage: "publish_unconfirmed"}] = Agent.get(rows, & &1)
    msg_id = id <> "/dispatch.intent"
    assert_received {:published, ^msg_id, sent}

    Flow.answer(answer.({:ok, 2}))

    assert {:ok, %{"dispatch_id" => ^id, "duplicate_suppressed" => true}} =
             Dispatch.originate("haiku", "the work", "lost")

    assert_received {:published, ^msg_id, ^sent}
    assert [%{id: ^id, status: "QUEUED", stage: "queued"}] = Agent.get(rows, & &1)
  end

  # A mark the ledger refused and a restart forgot leaves exactly this row.
  test "a row whose intent was never recorded is originated again", %{rows: rows} do
    Agent.update(rows, fn _ ->
      [%{id: "dsp-lost", key: "gone", status: "QUEUED", stage: "publish_unconfirmed"}]
    end)

    assert {:ok, %{"dispatch_id" => "dsp-lost", "duplicate_suppressed" => false}} =
             Dispatch.originate("haiku", "the work", "gone")

    assert [%{id: "dsp-lost", status: "QUEUED", stage: "queued"}] = Agent.get(rows, & &1)
  end
end
