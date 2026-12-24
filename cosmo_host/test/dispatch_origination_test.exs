defmodule CosmoHost.DispatchOriginationTest do
  @moduledoc "Concurrent originations respect the dedupe key and the bounds."
  use ExUnit.Case, async: false

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.Dispatch

  @moduletag :tmp_dir

  # A fake Databend holding the idempotency keys of the inserted dispatches.
  # Reads answer slowly, so callers that are not serialised see the same state.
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

    defp answer("SELECT count() FROM dispatches" <> _, rows),
      do: slowly([[length(Agent.get(rows, & &1))]])

    defp answer("SELECT dispatch_id" <> _ = sql, rows) do
      case Enum.find(Agent.get(rows, & &1), &String.contains?(sql, "'#{&1}'")) do
        nil -> slowly([])
        key -> slowly([["dsp-" <> key, "corr-" <> key, "QUEUED", "queued"]])
      end
    end

    defp answer("INSERT INTO dispatches VALUES " <> values, rows) do
      [_, key] = Regex.run(~r/\A\('[^']*','[^']*','([^']*)'/, values)
      Agent.update(rows, &[key | &1])
      []
    end

    defp answer(_sql, _rows), do: []

    defp slowly(data) do
      Process.sleep(20)
      data
    end
  end

  setup %{tmp_dir: tmp} do
    {:ok, rows} = Agent.start_link(fn -> [] end)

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

    assert Agent.get(rows, & &1) == ["dup"]
  end
end
