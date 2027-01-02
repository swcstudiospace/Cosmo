defmodule CosmoHost.Anchor.Worker do
  @moduledoc """
  Periodic Solana devnet anchor driver for closed ledger windows.

  Every poll tick the worker aligns `now` to the most recently closed
  epoch-aligned window and, when that window holds receipts, records its
  Merkle root on devnet through `CosmoHost.Anchor.submit_window/4`.
  Confirmed windows are kept in `kanbanos_bridge.continuum_anchors` so a
  later tick for the same window skips RPC. When anchoring is disabled the
  process starts and idles.
  """

  use GenServer

  require Logger

  alias CosmoHost.Anchor
  alias CosmoHost.Continuum.Ledger

  @default_poll_ms 60_000
  @first_tick_ms 5_000

  @receipt_columns ~w(receipt_id ts correlation_id caller tool outcome detail)

  @create_table_sql "CREATE TABLE IF NOT EXISTS kanbanos_bridge.continuum_anchors (window_start VARCHAR, window_end VARCHAR, from_seq BIGINT, to_seq BIGINT, leaf_count BIGINT, root VARCHAR, signature VARCHAR, status VARCHAR, created_at VARCHAR)"

  @doc "Starts the worker; when anchoring is disabled it schedules nothing and idles."
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  # ------------------------------------------------------------------
  # Pure / testable helpers

  @doc "Aligns `now` (unix seconds) to the most recently closed window bounds."
  @spec window_bounds(integer(), pos_integer()) :: {integer(), integer()}
  def window_bounds(now, window_seconds)
      when is_integer(now) and is_integer(window_seconds) and window_seconds > 0 do
    window_end = div(now, window_seconds) * window_seconds
    {window_end - window_seconds, window_end}
  end

  @doc "Converts receipt rows in select order to string-keyed maps."
  @spec rows_to_maps([term()]) :: [map()]
  def rows_to_maps(rows) when is_list(rows) do
    Enum.map(rows, fn
      row when is_map(row) ->
        row

      row when is_list(row) ->
        Enum.zip(@receipt_columns, row) |> Map.new()
    end)
  end

  @doc """
  Runs one anchor pass for `now` (unix seconds). Accepts injectable
  collaborators through options: `:ledger` (module or map with `query`/
  `exec` functions), `:submit` (defaults to `CosmoHost.Anchor.submit_window/4`),
  `:window_seconds` and `:ensure_table`.
  """
  @spec anchor_window(integer(), keyword()) :: {:ok, map()} | {:error, term()}
  def anchor_window(now, opts \\ []) do
    try do
      do_anchor_window(now, opts)
    rescue
      error -> {:error, {:exception, Exception.message(error)}}
    catch
      kind, reason -> {:error, {kind, reason}}
    end
  end

  @doc "Ensures the anchors table exists; never raises."
  @spec ensure_table(keyword()) :: :ok | {:error, term()}
  def ensure_table(opts \\ []) do
    ledger = Keyword.get(opts, :ledger, Ledger)

    try do
      case exec_sql(ledger, @create_table_sql) do
        :ok -> :ok
        {:error, reason} -> {:error, reason}
      end
    rescue
      error -> {:error, {:exception, Exception.message(error)}}
    catch
      kind, reason -> {:error, {kind, reason}}
    end
  end

  defp do_anchor_window(now, opts) do
    window_seconds = Keyword.get(opts, :window_seconds, Anchor.window_seconds())
    {start_ts, end_ts} = window_bounds(now, window_seconds)
    ledger = Keyword.get(opts, :ledger, Ledger)
    submit = Keyword.get(opts, :submit, &Anchor.submit_window/4)

    if start_ts < 0 do
      {:ok,
       %{skipped: true, reason: :negative_window, window_start: start_ts, window_end: end_ts}}
    else
      start_iso = iso8601(start_ts)
      end_iso = iso8601(end_ts)

      with :ok <- maybe_ensure_table(ledger, opts),
           {:ok, raw_rows} <- query_sql(ledger, receipts_sql(start_iso, end_iso)) do
        rows = rows_to_maps(raw_rows)

        if rows == [] do
          {:ok,
           %{skipped: true, reason: :empty_window, window_start: start_iso, window_end: end_iso}}
        else
          anchor_rows(start_ts, end_ts, start_iso, end_iso, rows, ledger, submit)
        end
      end
    end
  end

  defp maybe_ensure_table(ledger, opts) do
    if Keyword.get(opts, :ensure_table, true) do
      ensure_table(ledger: ledger)
    else
      :ok
    end
  end

  defp anchor_rows(start_ts, end_ts, start_iso, end_iso, rows, ledger, submit) do
    with {:ok, from_seq} <- count_before(ledger, start_iso),
         {:ok, existing} <- lookup_anchor(ledger, start_iso, end_iso) do
      to_seq = from_seq + length(rows)
      ledger_fun = fn _from, _to -> {:ok, rows} end

      submit_opts =
        [
          keypair_path: Anchor.keypair_path(),
          rpc_url: Anchor.rpc_url(),
          opened_at: start_ts,
          closed_at: end_ts
        ]
        |> maybe_existing(existing)

      case submit.(ledger_fun, from_seq, to_seq, submit_opts) do
        {:ok, result} ->
          with :ok <-
                 maybe_record(
                   ledger,
                   start_iso,
                   end_iso,
                   from_seq,
                   to_seq,
                   rows,
                   existing,
                   result
                 ) do
            {:ok, result}
          end

        {:error, reason} ->
          {:error, reason}

        other ->
          {:error, {:unexpected_submit_result, other}}
      end
    end
  end

  defp receipts_sql(start_iso, end_iso) do
    "SELECT receipt_id, ts, correlation_id, caller, tool, outcome, detail " <>
      "FROM kanbanos_bridge.continuum_receipts " <>
      "WHERE ts >= '#{Ledger.esc(start_iso)}' AND ts < '#{Ledger.esc(end_iso)}' " <>
      "ORDER BY ts, receipt_id LIMIT 50000"
  end

  defp count_before(ledger, start_iso) do
    sql =
      "SELECT count() FROM kanbanos_bridge.continuum_receipts " <>
        "WHERE ts < '#{Ledger.esc(start_iso)}'"

    case query_sql(ledger, sql) do
      {:ok, []} ->
        {:ok, 0}

      {:ok, [[value] | _rest]} ->
        parse_integer(value)

      {:ok, [value | _rest]} when is_integer(value) or is_binary(value) ->
        parse_integer(value)

      {:ok, other} ->
        {:error, {:invalid_count, other}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp parse_integer(value) when is_integer(value), do: {:ok, value}

  defp parse_integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {number, _rest} -> {:ok, number}
      :error -> {:error, {:invalid_count, value}}
    end
  end

  defp parse_integer(value), do: {:error, {:invalid_count, value}}

  defp lookup_anchor(ledger, start_iso, end_iso) do
    sql =
      "SELECT root, signature, status FROM kanbanos_bridge.continuum_anchors " <>
        "WHERE window_start = '#{Ledger.esc(start_iso)}' " <>
        "AND window_end = '#{Ledger.esc(end_iso)}' " <>
        "ORDER BY created_at DESC LIMIT 1"

    case query_sql(ledger, sql) do
      {:ok, []} ->
        {:ok, nil}

      {:ok, [[root, signature, status] | _rest]} ->
        {:ok, %{"root" => root, "signature" => signature, "status" => status}}

      {:ok, [row | _rest]} when is_map(row) ->
        {:ok,
         %{
           "root" => Map.get(row, "root") || Map.get(row, :root),
           "signature" => Map.get(row, "signature") || Map.get(row, :signature),
           "status" => Map.get(row, "status") || Map.get(row, :status)
         }}

      {:ok, other} ->
        {:error, {:invalid_anchor_row, other}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp maybe_existing(opts, nil), do: opts
  defp maybe_existing(opts, existing), do: Keyword.put(opts, :existing_anchor, existing)

  defp maybe_record(ledger, start_iso, end_iso, from_seq, to_seq, rows, existing, result) do
    skipped = Map.get(result, :skipped) || Map.get(result, "skipped")

    if skipped == true and not is_nil(existing) do
      :ok
    else
      record_anchor(ledger, start_iso, end_iso, from_seq, to_seq, rows, existing, result)
    end
  end

  defp record_anchor(ledger, start_iso, end_iso, from_seq, to_seq, rows, existing, result) do
    manifest = Map.get(result, :manifest) || Map.get(result, "manifest") || %{}

    root =
      Map.get(manifest, "root") || Map.get(manifest, :root) || Map.get(result, :root) ||
        Map.get(result, "root")

    leaf_count =
      Map.get(manifest, "leaf_count") || Map.get(manifest, :leaf_count) || length(rows)

    signature =
      Map.get(result, :signature) || Map.get(result, "signature") ||
        (existing && (existing["signature"] || existing[:signature]))

    skipped = Map.get(result, :skipped) || Map.get(result, "skipped")

    status =
      cond do
        is_binary(signature) and signature != "" -> "confirmed"
        skipped == true -> "confirmed"
        true -> "submitted"
      end

    created_at = iso8601(System.os_time(:second))

    values =
      [
        start_iso,
        end_iso,
        from_seq,
        to_seq,
        leaf_count,
        root,
        signature,
        status,
        created_at
      ]
      |> Enum.map(&sql_literal/1)
      |> Enum.join(", ")

    sql =
      "INSERT INTO kanbanos_bridge.continuum_anchors " <>
        "(window_start, window_end, from_seq, to_seq, leaf_count, root, signature, status, created_at) " <>
        "VALUES (#{values})"

    # GPC Wave 1 evidence-path protection (plan 3.1): an anchoring
    # checkpoint write is checkpoint class at the write gate — it
    # queues behind evidence, ahead of telemetry, and is shed only
    # after telemetry. Awaiting completion keeps this worker's
    # contract (the row is written when anchor_window/2 returns);
    # a shed surfaces as an error, never as a silent skip — the
    # checkpoint row is not written in that case and anchor_window/2
    # reports the failure (review F-4).
    case CosmoHost.DataPlane.WriteGate.await_or_run(:checkpoint, fn -> exec_sql(ledger, sql) end) do
      {:shed, class} -> {:error, {:write_gate_shed, class}}
      result -> result
    end
  end

  defp sql_literal(nil), do: "NULL"
  defp sql_literal(value) when is_integer(value), do: Integer.to_string(value)
  defp sql_literal(value) when is_binary(value), do: "'" <> Ledger.esc(value) <> "'"
  defp sql_literal(value), do: sql_literal(to_string(value))

  defp iso8601(seconds) do
    seconds
    |> DateTime.from_unix!()
    |> Calendar.strftime("%Y-%m-%dT%H:%M:%S.000Z")
  end

  # ------------------------------------------------------------------
  # Ledger adapters (module or injectable map/function)

  defp query_sql(ledger, sql) when is_atom(ledger) do
    ledger.query(sql) |> normalize_query()
  end

  defp query_sql(ledger, sql) when is_function(ledger, 1) do
    ledger.(sql) |> normalize_query()
  end

  defp query_sql(%{query: query}, sql) when is_function(query, 1) do
    query.(sql) |> normalize_query()
  end

  defp query_sql(%{"query" => query}, sql) when is_function(query, 1) do
    query.(sql) |> normalize_query()
  end

  defp query_sql(_ledger, _sql), do: {:error, :invalid_ledger}

  defp normalize_query({:ok, rows}) when is_list(rows), do: {:ok, rows}
  defp normalize_query({:error, _reason} = error), do: error
  defp normalize_query(other), do: {:error, {:unexpected_query_result, other}}

  defp exec_sql(ledger, sql) do
    result =
      cond do
        is_atom(ledger) ->
          ledger.exec(sql)

        is_function(ledger, 1) ->
          ledger.(sql)

        is_map(ledger) and is_map_key(ledger, :exec) ->
          call_ledger_fn(ledger, :exec, sql)

        is_map(ledger) and is_map_key(ledger, "exec") ->
          call_ledger_fn(ledger, "exec", sql)

        true ->
          {:error, :invalid_ledger}
      end

    case result do
      :ok -> :ok
      {:ok, _rows} -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, {:unexpected_exec_result, other}}
    end
  end

  defp call_ledger_fn(ledger, key, sql) do
    case Map.get(ledger, key) do
      fun when is_function(fun, 1) -> fun.(sql)
      _other -> {:error, :invalid_ledger}
    end
  end

  # ------------------------------------------------------------------
  # GenServer

  @impl true
  def init(_arg) do
    if Anchor.enabled?() do
      state = %{enabled: true, poll_ms: poll_ms(), table_ready: false}
      Process.send_after(self(), :tick, @first_tick_ms)
      {:ok, state}
    else
      {:ok, %{enabled: false}}
    end
  end

  @impl true
  def handle_info(:tick, %{enabled: false} = state), do: {:noreply, state}

  def handle_info(:tick, state) do
    state =
      try do
        do_tick(state)
      rescue
        error ->
          Logger.warning("anchor worker: tick raised: #{Exception.message(error)}")
          state
      catch
        kind, reason ->
          Logger.warning("anchor worker: tick failed: #{inspect({kind, reason})}")
          state
      end

    Process.send_after(self(), :tick, state.poll_ms)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp do_tick(state) do
    table_ready =
      if state.table_ready do
        true
      else
        case ensure_table() do
          :ok ->
            true

          {:error, reason} ->
            Logger.warning("anchor worker: could not ensure anchors table: #{inspect(reason)}")
            false
        end
      end

    now = System.os_time(:second)
    anchor_window(now, ensure_table: false) |> log_result()
    %{state | table_ready: table_ready}
  end

  defp log_result({:ok, result}) do
    if Map.get(result, :skipped) || Map.get(result, "skipped") do
      reason = Map.get(result, :reason) || Map.get(result, "reason")
      Logger.info("anchor worker: window skipped: #{inspect(reason)}")
    else
      root = Map.get(result, :root) || Map.get(result, "root")
      signature = Map.get(result, :signature) || Map.get(result, "signature")
      Logger.info("anchor worker: anchored root=#{inspect(root)} signature=#{inspect(signature)}")
    end
  end

  defp log_result({:error, reason}) do
    Logger.warning("anchor worker: anchor failed: #{inspect(reason)}")
  end

  defp poll_ms do
    case Application.get_env(:cosmo_host, :agent_anchor_poll_ms, @default_poll_ms) do
      interval when is_integer(interval) and interval > 0 -> interval
      _other -> @default_poll_ms
    end
  end
end
