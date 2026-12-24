defmodule CosmoHost.Board.Ledger do
  @moduledoc """
  The board's data leg, in the `CosmoHost.Continuum.Ledger` pattern:
  hand-rolled SQL over that module's HTTP query surface. When the
  ledger is disabled (tests, dev without the plane) the same calls are
  served by a process-local in-memory store, which does not survive the
  VM.

  Rows are maps keyed by column field. Writes are per statement (no
  transaction); a repeated import converges after a partial failure.
  """

  alias CosmoHost.Continuum.Ledger, as: Plane

  @ddl "priv/board/ddl/0001_board_core.sql"
  # Keyset page size for reads and row/id batch sizes for writes.
  @page 1_000
  @insert_batch 100

  @tables %{
    tasks:
      {"board_tasks",
       [
         id: :int,
         title: :string,
         prompt: :string,
         uplifted_prompt: :string,
         status_override: :string,
         sla_limit_minutes: :int,
         chain_head_hash: :string,
         chain_head_entry_id: :int,
         chain_genesis_entry_id: :int,
         chain_checkpoint: :string,
         tracker_sync: :string,
         created_at: :string,
         updated_at: :string
       ]},
    waves:
      {"board_waves",
       [
         id: :int,
         task_id: :int,
         position: :int,
         title: :string,
         detail: :string,
         status: :string,
         created_at: :string,
         updated_at: :string,
         status_changed_at: :string
       ]},
    entries:
      {"board_thread_entries",
       [
         id: :int,
         task_id: :int,
         kind: :string,
         author: :string,
         body: :string,
         tool_name: :string,
         tool_status: :string,
         call_summary: :string,
         seat: :string,
         session_id: :string,
         model: :string,
         started_at: :string,
         completed_at: :string,
         duration_ms: :int,
         heartbeat_at: :string,
         prev_hash: :string,
         entry_hash: :string,
         created_at: :string
       ]}
  }

  @type kind :: :tasks | :waves | :entries

  @doc "Whether rows are durable (the plane) rather than in memory."
  @spec enabled?() :: boolean()
  def enabled?, do: plane().enabled?()

  # The plane binding; tests substitute a fake recording SQL
  # (config `:plane`), so the plane branches run without Databend.
  defp plane do
    :cosmo_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:plane, Plane)
  end

  @doc "Create the board tables when the ledger is enabled."
  @spec ensure_tables() :: :ok | {:error, term()}
  def ensure_tables do
    if enabled?() do
      :cosmo_host
      |> Application.app_dir(@ddl)
      |> File.read!()
      |> String.replace(~r/^\s*--.*$/m, "")
      |> String.split(";")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> each_ok(&plane().exec/1)
    else
      :ok
    end
  end

  @doc "All rows of a table, ordered by id."
  @spec all(kind()) :: {:ok, [map()]} | {:error, term()}
  def all(kind), do: select(kind, nil)

  @doc "The rows whose integer column `field` equals `value`, ordered by id."
  @spec where(kind(), :id | :task_id, integer()) :: {:ok, [map()]} | {:error, term()}
  def where(kind, field, value) when field in [:id, :task_id] and is_integer(value),
    do: select(kind, {field, value})

  def where(_kind, _field, _value), do: {:error, :invalid_input}

  @doc "Insert rows, replacing any with the same id."
  @spec put(kind(), [map()]) :: :ok | {:error, term()}
  def put(_kind, []), do: :ok

  def put(kind, rows) do
    if enabled?() do
      # One statement per batch replaces the same-id rows, so a failed import
      # never leaves rows missing.
      rows |> Enum.chunk_every(@insert_batch) |> each_ok(&upsert(kind, &1))
    else
      Agent.update(memory(), fn state ->
        Map.update(state, kind, Map.new(rows, &{&1.id, &1}), fn table ->
          Enum.reduce(rows, table, &Map.put(&2, &1.id, &1))
        end)
      end)
    end
  end

  @doc "Delete rows by id."
  @spec delete(kind(), [integer()]) :: :ok | {:error, term()}
  def delete(_kind, []), do: :ok

  def delete(kind, ids) do
    if not Enum.all?(ids, &is_integer/1) do
      {:error, :invalid_input}
    else
      delete_checked(kind, ids)
    end
  end

  defp delete_checked(kind, ids) do
    if enabled?() do
      {table, _columns} = Map.fetch!(@tables, kind)

      ids
      |> Enum.chunk_every(@page)
      |> each_ok(fn chunk ->
        list = Enum.map_join(chunk, ",", fn id when is_integer(id) -> Integer.to_string(id) end)
        plane().exec("DELETE FROM #{table} WHERE id IN (#{list})")
      end)
    else
      Agent.update(memory(), fn state ->
        Map.update(state, kind, %{}, &Map.drop(&1, ids))
      end)
    end
  end

  @doc "Empty the in-memory store. No effect on the plane."
  @spec reset_memory() :: :ok
  def reset_memory, do: Agent.update(memory(), fn _ -> %{} end)

  # ------------------------------------------------------------------

  # Unlinked: the store outlives whichever process touched it first.
  defp memory do
    case Agent.start(fn -> %{} end, name: __MODULE__) do
      {:ok, pid} -> pid
      {:error, {:already_started, pid}} -> pid
    end
  end

  defp select(kind, filter) do
    if enabled?() do
      select_page(kind, filter, -1, [])
    else
      rows = Agent.get(memory(), &Map.get(&1, kind, %{}))

      rows =
        case filter do
          nil -> Map.values(rows)
          {field, value} -> rows |> Map.values() |> Enum.filter(&(Map.fetch!(&1, field) == value))
        end

      {:ok, Enum.sort_by(rows, & &1.id)}
    end
  end

  # Reads until a page comes back empty: the query surface returns only
  # the server's first result page, which may be shorter than LIMIT.
  defp select_page(kind, filter, after_id, pages) do
    {table, columns} = Map.fetch!(@tables, kind)

    clause =
      case filter do
        nil -> ""
        {field, value} -> " AND #{column(field)} = #{Integer.to_string(value)}"
      end

    sql =
      "SELECT #{column_list(columns)} FROM #{table} WHERE id > #{after_id}" <>
        clause <> " ORDER BY id LIMIT #{@page}"

    case plane().query(sql) do
      {:ok, []} ->
        {:ok, pages |> Enum.reverse() |> Enum.concat()}

      {:ok, rows} ->
        case decode_rows(columns, rows) do
          {:ok, decoded} ->
            select_page(kind, filter, List.last(decoded).id, [decoded | pages])

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  defp upsert(kind, rows) do
    {table, columns} = Map.fetch!(@tables, kind)

    case values(columns, rows) do
      {:ok, values} ->
        plane().exec("REPLACE INTO #{table} (#{column_list(columns)}) ON (id) VALUES #{values}")

      {:error, _} = error ->
        error
    end
  end

  defp values(columns, rows) do
    tuples =
      Enum.map(rows, fn row ->
        ["(", Enum.map_intersperse(columns, ",", fn {f, _} -> lit(Map.fetch!(row, f)) end), ")"]
      end)

    {:ok, tuples |> Enum.intersperse(",") |> IO.iodata_to_binary()}
  catch
    :invalid_input -> {:error, :invalid_input}
  end

  defp lit(nil), do: "NULL"
  defp lit(value) when is_integer(value), do: Integer.to_string(value)

  # The plane's HTTP surface takes a single SQL string (no bound
  # parameters), so literals are the only path: Plane.esc/1 doubles
  # backslashes and backslash-escapes single quotes (the Databend
  # dialect's escape convention, pinned by the kernel driver's tests
  # in certifier_test.exs). Control bytes other than tab/LF/CR and NUL
  # are refused rather than interpolated raw.
  defp lit(value) when is_binary(value) do
    if :binary.match(value, <<0>>) == :nomatch and not control_bytes?(value) do
      ["'", plane().esc(value), "'"]
    else
      throw(:invalid_input)
    end
  end

  defp control_bytes?(value) do
    value
    |> :binary.bin_to_list()
    |> Enum.any?(fn b -> (b < 32 and b not in [9, 10, 13]) or b == 127 end)
  end

  defp lit(_value), do: throw(:invalid_input)

  defp column_list(columns), do: Enum.map_join(columns, ", ", fn {f, _} -> column(f) end)

  # `position` is a SQL function name; the column is `wave_position`.
  defp column(:position), do: "wave_position"
  defp column(field), do: Atom.to_string(field)

  defp decode_rows(columns, rows) do
    Enum.reduce_while(rows, {:ok, []}, fn values, {:ok, acc} ->
      case decode(columns, values) do
        {:ok, row} -> {:cont, {:ok, [row | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      {:error, _} = error -> error
    end
  end

  defp decode(columns, values) when is_list(values) do
    if length(values) != length(columns) do
      {:error, :invalid_row}
    else
      columns
      |> Enum.zip(values)
      |> Enum.reduce_while({:ok, %{}}, fn
        {{field, :int}, value}, {:ok, acc} ->
          case decode_int(value) do
            {:ok, int} -> {:cont, {:ok, Map.put(acc, field, int)}}
            :error -> {:halt, {:error, {:invalid_integer, field, value}}}
          end

        {{field, _type}, value}, {:ok, acc} ->
          {:cont, {:ok, Map.put(acc, field, value)}}
      end)
    end
  end

  defp decode(_columns, _values), do: {:error, :invalid_row}

  defp decode_int(nil), do: {:ok, nil}
  defp decode_int(value) when is_integer(value), do: {:ok, value}

  defp decode_int(value) when is_float(value) and value == trunc(value),
    do: {:ok, trunc(value)}

  defp decode_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> {:ok, int}
      _ -> :error
    end
  end

  defp decode_int(_value), do: :error

  defp each_ok(items, fun) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case fun.(item) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
        other -> {:halt, {:error, {:unexpected_result, other}}}
      end
    end)
  end
end
