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

    defp answer("INSERT INTO dispatches (" <> _ = sql, rows) do
      key = extract_idempotency_key(sql)
      Agent.update(rows, &[key | &1])
      []
    end

    defp answer("INSERT INTO dispatches" <> _ = sql, _rows) do
      ExUnit.Assertions.flunk("""
      fake Databend: cannot extract idempotency_key from an INSERT into dispatches without an explicit column list (positional parsing would silently track the wrong column if the column order changed):
      #{sql}
      """)
    end

    # Column-aware extraction: locate idempotency_key in the INSERT's own
    # column list and take the value at that position, rather than assuming
    # a fixed position. String literals are scanned respecting SQL's ''
    # quote escaping, so a value containing a quote cannot shift the parse.
    defp extract_idempotency_key(sql) do
      case Regex.run(~r/\AINSERT INTO dispatches \((?<cols>[^)]*)\) VALUES \((?<vals>.*)\)\z/s, sql) do
        [_, cols, vals] ->
          columns = cols |> String.split(",") |> Enum.map(&String.trim/1)
          values = parse_values(vals)

          cond do
            length(columns) != length(values) ->
              ExUnit.Assertions.flunk("fake Databend: INSERT into dispatches has #{length(columns)} columns but #{length(values)} values: #{sql}")

            "idempotency_key" not in columns ->
              ExUnit.Assertions.flunk("fake Databend: INSERT into dispatches columns #{inspect(columns)} do not include idempotency_key: #{sql}")

            true ->
              Enum.at(values, Enum.find_index(columns, &(&1 == "idempotency_key")))
          end

        nil ->
          ExUnit.Assertions.flunk("fake Databend: unparseable INSERT into dispatches (expected INSERT INTO dispatches (<columns>) VALUES (<values>)): #{sql}")
      end
    end

    defp parse_values(values), do: parse_values(values, false, "", [])

    defp parse_values("", true, _current, _done),
      do: ExUnit.Assertions.flunk("fake Databend: unterminated string literal in INSERT values")

    defp parse_values("", false, current, done),
      do: Enum.reverse([current | done])

    defp parse_values("''" <> rest, true, current, done),
      do: parse_values(rest, true, current <> "'", done)

    defp parse_values("'" <> rest, in_quote, current, done),
      do: parse_values(rest, not in_quote, current, done)

    defp parse_values("," <> rest, false, current, done),
      do: parse_values(rest, false, "", [current | done])

    defp parse_values(<<char::utf8, rest::binary>>, in_quote, current, done),
      do: parse_values(rest, in_quote, current <> <<char::utf8>>, done)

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

  # Literal expectations (not a re-implementation of lock_nodes/1), plus a
  # source check that originate_with_lock/2 actually feeds Node.list()
  # through it on every attempt — the multi-node span cannot be exercised
  # with a real distributed peer in this single-node suite.
  test "the origination lock spans every connected node, not only this one" do
    assert Dispatch.lock_nodes([]) == [node()]
    assert Dispatch.lock_nodes([:peer@host]) == [node(), :peer@host]
    assert Dispatch.lock_nodes([node(), :peer@host]) == [node(), :peer@host]
    assert Dispatch.lock_nodes([:peer@host, :peer@host]) == [node(), :peer@host]

    source = File.read!(Path.expand("../lib/cosmo_host/dispatch.ex", __DIR__))
    assert source =~ "lock_nodes(Node.list())"
  end

  test "a nested origination in the same process is refused, not deadlocked" do
    Process.put({Dispatch, :originating}, true)
    on_exit(fn -> Process.delete({Dispatch, :originating}) end)

    assert {:error, "dispatch: nested origination" <> _} =
             Dispatch.originate("haiku", "nested", "nested-key")
  end

  # Hold the global lock longer than OTP's default 5s acquisition timeout:
  # originate must wait/retry and return {:ok, receipt}, never :aborted.
  test "an origination queued behind a slow lock holder still originates", %{rows: rows} do
    test_pid = self()

    holder =
      Task.async(fn ->
        :global.trans(
          Dispatch,
          fn ->
            send(test_pid, :lock_held)
            Process.sleep(6_000)
            :ok
          end,
          [node()]
        )
      end)

    assert_receive :lock_held, 1_000

    assert {:ok, receipt} = Dispatch.originate("haiku", "waits for the lock", "lock-wait-key")
    Task.await(holder)

    assert receipt["idempotency_key"] == "lock-wait-key"
    assert Agent.get(rows, & &1) == ["lock-wait-key"]
  end
end
