defmodule CosmoHost.Board.Ledger do
  @moduledoc """
  The board's data leg, in the `CosmoHost.Continuum.Ledger` pattern:
  hand-rolled SQL over that module's HTTP query surface. When the
  ledger is disabled (tests, dev without the plane) the same calls are
  served by a process-local in-memory store, which does not survive the
  VM.

  Rows are maps keyed by column field. Writes are per statement (no
  transaction); a repeated import converges after a partial failure.

  A row of `:idempotency` maps an `Idempotency-Key` to the row a write
  starts with (`row_id`). It is stored before that row, so `max_id/1`
  counts the ids it reserves as taken.
  """

  alias CosmoHost.Continuum.Ledger, as: Plane

  @ddl "priv/board/ddl/0001_board_core.sql"
  # Keyset page size for reads and row/id batch sizes for writes.
  @page 1_000
  @insert_batch 100
  # The idempotency kinds whose `row_id` is an id of the table.
  @reserving %{
    tasks: ["create_task"],
    waves: ["add_wave"],
    entries: ["log_update", "reply", "start_call"]
  }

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
       ]},
    mirror:
      {"board_mirror",
       [id: :int, exported_at: :string, mirrored_at: :string, pending_exported_at: :string]},
    idempotency:
      {"board_idempotency",
       [id: :int, idem_key: :string, kind: :string, task_id: :int, row_id: :int]}
  }

  @type kind :: :tasks | :waves | :entries | :mirror | :idempotency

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
      |> each_ok(fn statement -> plane().exec(statement) end)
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

  @doc """
  The stored key row of a write, or nil. `task_id` narrows it to one task
  unless nil.
  """
  @spec keyed(String.t(), String.t(), integer() | nil) :: {:ok, map() | nil} | {:error, term()}
  def keyed(kind, key, task_id) do
    wanted = [kind: kind, idem_key: key] ++ if(task_id, do: [task_id: task_id], else: [])

    if enabled?() do
      clause = Enum.map_join(wanted, fn {field, value} -> " AND #{field} = #{lit(value)}" end)

      with {:ok, rows} <- select_page(:idempotency, clause, -1, []), do: {:ok, List.first(rows)}
    else
      {:ok,
       Enum.find(memory_rows(:idempotency), fn row ->
         Enum.all?(wanted, fn {field, value} -> Map.fetch!(row, field) == value end)
       end)}
    end
  end

  @doc "The highest id stored or reserved by a key row, 0 when there is none."
  @spec max_id(:tasks | :waves | :entries | :idempotency) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def max_id(kind) when kind in [:tasks, :waves, :entries, :idempotency] do
    reserving = Map.get(@reserving, kind, [])

    if enabled?() do
      {table, _columns} = Map.fetch!(@tables, kind)

      with {:ok, stored} <- query_max("SELECT max(id) FROM #{table}"),
           {:ok, reserved} <- reserved_max(reserving) do
        {:ok, max(stored, reserved)}
      end
    else
      ids = Agent.get(memory(), &(&1 |> Map.get(kind, %{}) |> Map.keys()))
      reserved = for row <- memory_rows(:idempotency), row.kind in reserving, do: row.row_id

      {:ok, Enum.max(reserved ++ ids, fn -> 0 end)}
    end
  end

  defp reserved_max([]), do: {:ok, 0}

  defp reserved_max(kinds) do
    list = Enum.map_join(kinds, ",", &lit/1)
    query_max("SELECT max(row_id) FROM board_idempotency WHERE kind IN (#{list})")
  end

  defp query_max(sql) do
    case plane().query(sql) do
      {:ok, []} ->
        {:ok, 0}

      {:ok, [[value]]} ->
        case decode_int(value) do
          {:ok, id} -> {:ok, id || 0}
          :error -> {:error, {:invalid_integer, :id, value}}
        end

      {:ok, _rows} ->
        {:error, :invalid_row}

      {:error, _} = error ->
        error
    end
  end

  @doc """
  Per task with entries: the entry and reply counts and the latest
  `created_at`, `completed_at` and `heartbeat_at`. Loads no entry text.
  """
  @spec entry_activity() :: {:ok, %{integer() => map()}} | {:error, term()}
  def entry_activity do
    if enabled?() do
      activity_page(-1, %{})
    else
      {:ok,
       memory_rows(:entries)
       |> Enum.group_by(& &1.task_id)
       |> Map.new(fn {task_id, entries} ->
         {task_id,
          %{
            count: length(entries),
            replies: Enum.count(entries, &(&1.kind == "reply")),
            last_created_at: latest(entries, :created_at),
            last_completed_at: latest(entries, :completed_at),
            last_heartbeat_at: latest(entries, :heartbeat_at)
          }}
       end)}
    end
  end

  @doc "The tool calls still running, across all tasks, ordered by id."
  @spec running_calls() :: {:ok, [map()]} | {:error, term()}
  def running_calls do
    if enabled?() do
      select_page(:entries, " AND kind = 'tool_call' AND tool_status = 'running'", -1, [])
    else
      {:ok,
       memory_rows(:entries)
       |> Enum.filter(&(&1.kind == "tool_call" and &1.tool_status == "running"))
       |> Enum.sort_by(& &1.id)}
    end
  end

  @search_fields [:body, :call_summary, :tool_name]
  @search_columns [:id, :task_id, :kind, :tool_name, :tool_status, :call_summary, :body] ++
                    [:created_at]

  @doc """
  Entries whose body, call summary or tool name contains `query`, ignoring
  case: the newest `:limit` rows and the total number of matches.
  `:task_id`, `:kind` and `:tool_status` narrow the search unless nil.
  """
  @spec search(String.t(), keyword()) ::
          {:ok, %{rows: [map()], total: non_neg_integer()}} | {:error, term()}
  def search(query, opts) do
    query = String.downcase(query)
    filters = for key <- [:task_id, :kind, :tool_status], v = opts[key], do: {key, v}
    limit = Keyword.fetch!(opts, :limit)

    if enabled?() do
      search_plane(query, filters, limit)
    else
      matches =
        memory_rows(:entries)
        |> Enum.filter(fn row ->
          Enum.all?(filters, fn {key, v} -> Map.fetch!(row, key) == v end) and
            Enum.any?(@search_fields, &contains?(Map.fetch!(row, &1), query))
        end)
        |> Enum.sort_by(& &1.id, :desc)

      {:ok, %{rows: Enum.take(matches, limit), total: length(matches)}}
    end
  end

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

  defp memory_rows(kind), do: Agent.get(memory(), &(&1 |> Map.get(kind, %{}) |> Map.values()))

  defp select(kind, filter) do
    if enabled?() do
      clause =
        case filter do
          nil -> ""
          {field, value} -> " AND #{column(field)} = #{Integer.to_string(value)}"
        end

      select_page(kind, clause, -1, [])
    else
      rows =
        case filter do
          nil -> memory_rows(kind)
          {field, value} -> Enum.filter(memory_rows(kind), &(Map.fetch!(&1, field) == value))
        end

      {:ok, Enum.sort_by(rows, & &1.id)}
    end
  end

  # Reads until a page comes back empty: the query surface returns only
  # the server's first result page, which may be shorter than LIMIT.
  defp select_page(kind, clause, after_id, pages) do
    {table, columns} = Map.fetch!(@tables, kind)

    sql =
      "SELECT #{column_list(columns)} FROM #{table} WHERE id > #{after_id}" <>
        clause <> " ORDER BY id LIMIT #{@page}"

    case plane().query(sql) do
      {:ok, []} ->
        {:ok, pages |> Enum.reverse() |> Enum.concat()}

      {:ok, rows} ->
        case decode_rows(columns, rows) do
          {:ok, decoded} ->
            select_page(kind, clause, List.last(decoded).id, [decoded | pages])

          {:error, _} = error ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  # ISO-8601 strings, compared as text like SQL max() on the plane.
  defp latest(entries, field) do
    entries
    |> Enum.map(&Map.fetch!(&1, field))
    |> Enum.reject(&is_nil/1)
    |> Enum.max(fn -> nil end)
  end

  defp activity_page(after_task, acc) do
    {table, _columns} = Map.fetch!(@tables, :entries)

    sql =
      "SELECT task_id, count(*), sum(CASE WHEN kind = 'reply' THEN 1 ELSE 0 END), " <>
        "max(created_at), max(completed_at), max(heartbeat_at) FROM #{table} " <>
        "WHERE task_id > #{after_task} GROUP BY task_id ORDER BY task_id LIMIT #{@page}"

    case plane().query(sql) do
      {:ok, []} ->
        {:ok, acc}

      {:ok, rows} ->
        columns = [
          task_id: :int,
          count: :int,
          replies: :int,
          last_created_at: :string,
          last_completed_at: :string,
          last_heartbeat_at: :string
        ]

        with {:ok, decoded} <- decode_rows(columns, rows) do
          acc = Enum.reduce(decoded, acc, &Map.put(&2, &1.task_id, Map.delete(&1, :task_id)))
          activity_page(List.last(decoded).task_id, acc)
        end

      {:error, _} = error ->
        error
    end
  end

  defp contains?(nil, _query), do: false
  defp contains?(text, query), do: String.contains?(String.downcase(text), query)

  defp search_plane(query, filters, limit) do
    {table, all_columns} = Map.fetch!(@tables, :entries)
    columns = Enum.map(@search_columns, &{&1, Keyword.fetch!(all_columns, &1)})

    hit =
      Enum.map_join(@search_fields, " OR ", fn field ->
        "locate(lower(#{lit(query)}), lower(#{column(field)})) > 0"
      end)

    where =
      Enum.reduce(filters, "(#{hit})", fn {key, v}, where ->
        where <> " AND #{column(key)} = #{lit(v)}"
      end)

    with {:ok, total} <- count("SELECT count(*) FROM #{table} WHERE #{where}"),
         select = "SELECT #{column_list(columns)} FROM #{table} WHERE #{where}",
         {:ok, rows} <- search_page(select, columns, nil, limit, []) do
      {:ok, %{rows: rows, total: total}}
    end
  catch
    :invalid_input -> {:error, :invalid_input}
  end

  # Newest first, resuming below the last id when a result page is short.
  defp search_page(_select, _columns, _below, 0, pages),
    do: {:ok, pages |> Enum.reverse() |> Enum.concat()}

  defp search_page(select, columns, below, remaining, pages) do
    bound = if below, do: " AND id < #{below}", else: ""

    case plane().query(select <> bound <> " ORDER BY id DESC LIMIT #{remaining}") do
      {:ok, []} ->
        search_page(select, columns, below, 0, pages)

      {:ok, rows} ->
        with {:ok, decoded} <- decode_rows(columns, rows) do
          left = max(remaining - length(decoded), 0)
          search_page(select, columns, List.last(decoded).id, left, [decoded | pages])
        end

      {:error, _} = error ->
        error
    end
  end

  defp count(sql) do
    case plane().query(sql) do
      {:ok, [[value]]} ->
        case decode_int(value) do
          {:ok, n} when is_integer(n) -> {:ok, n}
          _ -> {:error, {:invalid_integer, :count, value}}
        end

      {:ok, _rows} ->
        {:error, :invalid_row}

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

  # NUL is refused; other control bytes (agent output carries ANSI escapes) are
  # valid inside an escaped literal, as in the continuum ledger.
  defp lit(value) when is_binary(value) do
    case :binary.match(value, <<0>>) do
      :nomatch -> ["'", plane().esc(value), "'"]
      _ -> throw(:invalid_input)
    end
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
