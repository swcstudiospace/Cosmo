defmodule CosmoHost.Board do
  @moduledoc """
  The host's copy of the console board: tasks, waves and thread entries.

  One side is canonical (`canonical/0`). With `:space`, the default, the
  console Space owns the rows: they arrive by importing an
  `exportSpaceData` payload and host writes are refused. With `:host`
  the host writes them and imports are refused.

  The mirror is exact: after an import, rows absent from the payload
  are gone, and re-importing the same payload changes no board row.
  An export older than the stored stamp is refused (`mirror_stamp/0`).
  """

  alias CosmoHost.Board.{Chain, Ledger, Logic}

  @statuses ~w(waiting running blocked done)
  @wave_statuses ~w(pending running done blocked)
  @kinds ~w(prompt uplift tool_call update reply note status chain_genesis lane_action edit)
  @authors ~w(user agent system)
  @tool_statuses ~w(ok error running)

  # Import bounds (F-7): a huge/hostile export is rejected whole instead
  # of being loaded and mirrored unbounded.
  @max_rows 100_000
  @max_field_bytes 1_000_000
  @import_lock "cosmo-board-import.lock"
  @max_clock_skew_seconds 300

  # {payload key, row field, type, :required | :nullable | :optional}
  # `:nullable` keys must be present; `:optional` ones may be absent.
  @task_spec [
    {"id", :id, :id, :required},
    {"title", :title, :string, :required},
    {"prompt", :prompt, :string, :required},
    {"upliftedPrompt", :uplifted_prompt, :string, :nullable},
    {"statusOverride", :status_override, {:enum, @statuses}, :nullable},
    {"slaLimitMinutes", :sla_limit_minutes, :int, :nullable},
    {"chainHeadHash", :chain_head_hash, :string, :nullable},
    {"chainHeadEntryId", :chain_head_entry_id, :int, :nullable},
    {"chainGenesisEntryId", :chain_genesis_entry_id, :int, :nullable},
    {"chainCheckpoint", :chain_checkpoint, :string, :nullable},
    {"trackerSync", :tracker_sync, :object, :nullable},
    {"createdAt", :created_at, :time, :required},
    {"updatedAt", :updated_at, :time, :required}
  ]

  @wave_spec [
    {"id", :id, :id, :required},
    {"taskId", :task_id, :id, :required},
    {"position", :position, :int, :required},
    {"title", :title, :string, :required},
    {"detail", :detail, :string, :required},
    {"status", :status, {:enum, @wave_statuses}, :required},
    {"createdAt", :created_at, :time, :required},
    {"updatedAt", :updated_at, :time, :required},
    # Absent or "" in payloads older than the column: updatedAt stands in.
    {"statusChangedAt", :status_changed_at, :string, :optional}
  ]

  @entry_spec [
    {"id", :id, :id, :required},
    {"taskId", :task_id, :id, :required},
    {"kind", :kind, {:enum, @kinds}, :required},
    {"author", :author, {:enum, @authors}, :required},
    {"body", :body, :string, :required},
    {"toolName", :tool_name, :string, :nullable},
    {"toolStatus", :tool_status, {:enum, @tool_statuses}, :nullable},
    {"callSummary", :call_summary, :string, :nullable},
    {"seat", :seat, :string, :optional},
    {"sessionId", :session_id, :string, :optional},
    {"model", :model, :string, :optional},
    {"startedAt", :started_at, :time, :nullable},
    {"completedAt", :completed_at, :time, :nullable},
    {"durationMs", :duration_ms, :int, :nullable},
    {"heartbeatAt", :heartbeat_at, :time, :nullable},
    {"prevHash", :prev_hash, :string, :nullable},
    {"entryHash", :entry_hash, :string, :nullable},
    {"createdAt", :created_at, :time, :required}
  ]

  @doc "Create the board tables (a no-op when the ledger is disabled)."
  defdelegate ensure_tables(), to: Ledger

  @doc """
  The side that owns the rows: `:space` (default) or `:host`. Any other
  configured value is returned as is; imports and writes refuse it.
  """
  @spec canonical() :: :space | :host | term()
  def canonical do
    :cosmo_host |> Application.get_env(__MODULE__, []) |> Keyword.get(:canonical, :space)
  end

  @doc """
  When the mirrored export was taken and imported, or nil before the
  first import. `incomplete` is true while an import has started and not
  finished.
  """
  @spec mirror_stamp() ::
          {:ok,
           %{exported_at: String.t() | nil, mirrored_at: String.t() | nil, incomplete: boolean()}
           | nil}
          | {:error, term()}
  def mirror_stamp do
    case Ledger.all(:mirror) do
      {:ok, []} ->
        {:ok, nil}

      {:ok, [row | _]} ->
        {:ok,
         %{
           exported_at: row.exported_at,
           mirrored_at: row.mirrored_at,
           incomplete: row.pending_exported_at != nil
         }}

      {:error, _} = error ->
        error
    end
  end

  # ------------------------------------------------------------------
  # Reads
  #
  # `now:` pins the instant liveness is measured at.

  @doc """
  Every task as a list summary, newest activity first. Entry bodies are
  not loaded; only the running tool calls are.
  """
  @spec list_tasks(keyword()) :: {:ok, [map()]} | {:error, term()}
  def list_tasks(opts \\ []) do
    now = now(opts)

    with {:ok, tasks} <- Ledger.all(:tasks),
         {:ok, waves} <- Ledger.all(:waves),
         {:ok, activity} <- Ledger.entry_activity(),
         {:ok, running} <- Ledger.running_calls() do
      waves = Enum.group_by(waves, & &1.task_id)
      running = Enum.group_by(running, & &1.task_id)

      {:ok,
       tasks
       |> Enum.map(fn task ->
         summary(
           task,
           Map.get(waves, task.id, []),
           Map.get(activity, task.id),
           Logic.current_activity(Map.get(running, task.id, [])),
           now
         )
       end)
       |> Enum.sort_by(&{unix_ms(&1.last_activity_at), &1.id}, :desc)}
    end
  end

  defp summary(task, waves, activity, current, now) do
    activity = activity || Map.put(Logic.empty_entry_aggregate(task.id), :count, 0)
    last = Logic.last_activity_from_aggregate(task.updated_at, activity)
    status = with_status(task, waves).status

    %{
      id: task.id,
      title: task.title,
      prompt_preview: preview(task.prompt),
      status: status,
      entry_count: activity.count,
      reply_count: Map.get(activity, :replies, 0),
      last_activity_at: last,
      current_activity: current,
      liveness: Logic.liveness(task, status.status, last, current, now)
    }
  end

  @doc """
  One task with its derived status, activity and liveness, its waves
  (position order), its thread (id order), the chain verdict and the call
  tree (`Logic.call_groups/2`).
  """
  @spec get_task(integer(), keyword()) :: {:ok, map()} | {:error, :not_found | term()}
  def get_task(id, opts \\ []) do
    with {:ok, task, entries} <- fetch_thread(id),
         {:ok, waves} <- Ledger.where(:waves, :task_id, id),
         {:ok, chain} <- Chain.verify(task, entries) do
      waves = Enum.sort_by(waves, &{&1.position, &1.id})
      task = with_status(task, waves)
      current = Logic.current_activity(entries)

      last =
        Enum.reduce(entries, task.updated_at, fn entry, latest ->
          Logic.last_activity_from_aggregate(latest, %{
            last_created_at: entry.created_at,
            last_completed_at: entry.completed_at,
            last_heartbeat_at: entry.heartbeat_at
          })
        end)

      {:ok,
       %{
         task:
           Map.merge(task, %{
             last_activity_at: last,
             current_activity: current,
             liveness: Logic.liveness(task, task.status.status, last, current, now(opts))
           }),
         waves: waves,
         entries: entries,
         chain: chain,
         call_groups: Logic.call_groups(entries, waves)
       }}
    end
  end

  @doc """
  Case-insensitive substring search over entry body, call summary and tool
  name, newest first. `query` is 1..300 characters once trimmed; `:limit`
  is 1..200 (default 50); `:task_id`, `:kind` and `:tool_status` narrow the
  search. `total` counts every match, `results` holds at most `:limit`.
  Anything else is `{:error, :invalid_input}`.
  """
  @spec search_entries(String.t(), keyword()) ::
          {:ok, %{results: [map()], total: non_neg_integer()}}
          | {:error, :invalid_input | term()}
  def search_entries(query, opts \\ []) do
    with {:ok, opts} <- search_opts(opts),
         {:ok, query} <- search_query(query),
         :ok <- search_filters(Map.new(opts)),
         {:ok, %{rows: rows, total: total}} <- Ledger.search(query, opts),
         {:ok, titles} <- titles(rows) do
      lower = String.downcase(query)

      {:ok, %{results: Enum.map(rows, &result(&1, titles, lower)), total: total}}
    end
  end

  defp search_opts(opts) do
    case Keyword.validate(opts, task_id: nil, kind: nil, tool_status: nil, limit: 50) do
      {:ok, _} = ok -> ok
      {:error, _unknown} -> {:error, :invalid_input}
    end
  end

  defp search_query(query) when is_binary(query) do
    with true <- String.valid?(query),
         query = String.trim(query),
         true <- query != "" and String.length(query) <= 300,
         false <- String.contains?(query, <<0>>) do
      {:ok, query}
    else
      _ -> {:error, :invalid_input}
    end
  end

  defp search_query(_query), do: {:error, :invalid_input}

  defp search_filters(%{task_id: task_id, kind: kind, tool_status: status, limit: limit}) do
    if (is_nil(task_id) or (is_integer(task_id) and task_id > 0)) and
         (is_nil(kind) or kind in @kinds) and
         (is_nil(status) or status in @tool_statuses) and
         is_integer(limit) and limit in 1..200,
       do: :ok,
       else: {:error, :invalid_input}
  end

  defp titles([]), do: {:ok, %{}}

  defp titles(_rows) do
    with {:ok, tasks} <- Ledger.all(:tasks), do: {:ok, Map.new(tasks, &{&1.id, &1.title})}
  end

  defp result(row, titles, query) do
    {field, excerpt} =
      Enum.find_value([:body, :call_summary, :tool_name], {:body, ""}, fn field ->
        if excerpt = excerpt(Map.fetch!(row, field), query), do: {field, excerpt}
      end)

    %{
      task_id: row.task_id,
      task_title: Map.get(titles, row.task_id, "Task"),
      entry_id: row.id,
      kind: row.kind,
      tool_name: row.tool_name,
      tool_status: row.tool_status,
      created_at: row.created_at,
      excerpt: excerpt,
      matched_field: field
    }
  end

  # The console's makeExcerpt: 50 characters before the match, 90 after.
  defp excerpt(nil, _query), do: nil

  defp excerpt(text, query) do
    lower = String.downcase(text)

    case :binary.match(lower, query) do
      :nomatch ->
        nil

      {at, _} ->
        index = String.length(binary_part(lower, 0, at))
        length = String.length(text)
        from = max(0, index - 50)
        to = min(length, index + String.length(query) + 90)

        excerpt =
          text
          |> String.slice(from, to - from)
          |> String.replace(~r/\s+/u, " ")
          |> String.trim()

        if(from > 0, do: "…", else: "") <> excerpt <> if(to < length, do: "…", else: "")
    end
  end

  defp preview(prompt) do
    case String.split_at(prompt, 140) do
      {_, ""} -> prompt
      {head, _} -> head <> "…"
    end
  end

  defp now(opts), do: Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

  defp unix_ms(iso) do
    {:ok, at, _offset} = DateTime.from_iso8601(iso)
    DateTime.to_unix(at, :millisecond)
  end

  @doc "Recompute a task's audit chain from the stored rows. Never repairs."
  @spec verify_chain(integer()) :: {:ok, map()} | {:error, :not_found | term()}
  def verify_chain(task_id) do
    with {:ok, task, entries} <- fetch_thread(task_id), do: Chain.verify(task, entries)
  end

  defp fetch_thread(id) do
    case Ledger.where(:tasks, :id, id) do
      {:ok, [task]} ->
        with {:ok, entries} <- Ledger.where(:entries, :task_id, id), do: {:ok, task, entries}

      {:ok, []} ->
        {:error, :not_found}

      {:ok, _rows} ->
        {:error, :duplicate_rows}

      {:error, _} = error ->
        error
    end
  end

  defp with_status(task, waves) do
    derived =
      Logic.derive_status_from_wave_aggregate(task.status_override, Logic.wave_aggregate(waves))

    Map.put(task, :status, derived)
  end

  # ------------------------------------------------------------------
  # Import

  @doc """
  Mirror a decoded `exportSpaceData` payload (bare, or wrapped as the
  action's `{"export": ...}` response). The whole payload is validated
  before anything is written; `{:error, {:invalid, messages}}` names
  every malformed row, including an `exportedAt` more than five minutes
  ahead of this host's clock. An export older than the stored stamp, or with
  no `exportedAt` once one is stored, is `{:error, :stale_export}`. Returns
  per-table `%{inserted:, updated:, unchanged:, deleted:}` counts.
  """
  @spec import_payload(term()) :: {:ok, map()} | {:error, {:invalid, [String.t()]} | term()}
  def import_payload(payload) do
    case canonical() do
      :space -> import_mirror(payload)
      :host -> {:error, :host_is_canonical}
      other -> {:error, {:invalid_canonical, other}}
    end
  end

  defp import_mirror(payload) do
    with {:ok, data} <- parse(payload) do
      # F-4: the plane surface has no transaction, so serialise whole
      # imports (mkdir is atomic across processes on one host, e.g. two
      # `mix board.import` runs) and never interleave two mirrors.
      with_import_lock(fn ->
        with :ok <- ensure_tables(),
             {:ok, stamp} <- stored_stamp(),
             :ok <- refuse_stale(data.exported_at, stamp),
             :ok <- refuse_wipe(data.tasks),
             # Set until the last write lands, so a partial mirror stays marked.
             :ok <- Ledger.put(:mirror, [%{stamp | pending_exported_at: data.exported_at}]),
             {:ok, tasks} <- mirror(:tasks, data.tasks),
             {:ok, waves} <- mirror(:waves, data.waves),
             {:ok, entries} <- mirror(:entries, data.entries),
             :ok <- Ledger.put(:mirror, [finished_stamp(data.exported_at)]) do
          {:ok, %{tasks: tasks, waves: waves, entries: entries}}
        end
      end)
    end
  end

  defp stored_stamp do
    case Ledger.all(:mirror) do
      {:ok, [row | _]} ->
        {:ok, row}

      {:ok, []} ->
        {:ok, %{id: 1, exported_at: nil, mirrored_at: nil, pending_exported_at: nil}}

      {:error, _} = error ->
        error
    end
  end

  defp finished_stamp(exported_at) do
    now = DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()
    %{id: 1, exported_at: exported_at, mirrored_at: now, pending_exported_at: nil}
  end

  # Equal is accepted, so a repeated or retried POST converges.
  defp refuse_stale(incoming, stamp) do
    stored = Enum.reject([stamp.exported_at, stamp.pending_exported_at], &is_nil/1)

    cond do
      stored == [] -> :ok
      incoming == nil or Enum.any?(stored, &older?(incoming, &1)) -> {:error, :stale_export}
      true -> :ok
    end
  end

  # Both were validated as ISO-8601 before they were stored.
  defp older?(a, b) do
    {:ok, a, _} = DateTime.from_iso8601(a)
    {:ok, b, _} = DateTime.from_iso8601(b)
    DateTime.before?(a, b)
  end

  defp with_import_lock(fun) do
    lock = Path.join(System.tmp_dir!(), @import_lock)

    case acquire_import_lock(lock, 300) do
      :ok ->
        try do
          fun.()
        after
          File.rm_rf(lock)
        end

      {:error, _} = error ->
        error
    end
  end

  defp acquire_import_lock(_lock, 0), do: {:error, :import_in_progress}

  defp acquire_import_lock(lock, attempts) do
    case File.mkdir(lock) do
      :ok ->
        :ok

      {:error, :eexist} ->
        if stale_lock?(lock) do
          File.rm_rf(lock)
          acquire_import_lock(lock, attempts)
        else
          Process.sleep(100)
          acquire_import_lock(lock, attempts - 1)
        end
    end
  end

  defp stale_lock?(lock) do
    case File.stat(lock, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime > 600
      _ -> false
    end
  end

  # An export with no tasks is far likelier a broken export than an emptied
  # board, and mirroring it would delete everything.
  defp refuse_wipe([]) do
    case Ledger.all(:tasks) do
      {:ok, []} -> :ok
      {:ok, _} -> {:error, :empty_export}
      {:error, _} = error -> error
    end
  end

  defp refuse_wipe(_tasks), do: :ok

  defp mirror(kind, incoming) do
    with {:ok, existing} <- Ledger.all(kind) do
      old = Map.new(existing, &{&1.id, &1})
      new_ids = MapSet.new(incoming, & &1.id)

      stale =
        for %{id: id} <- existing, not MapSet.member?(new_ids, id), uniq: true, do: id

      # Ids two overlapping imports left twice are rewritten, which drops the copies.
      twice =
        for {id, n} <- Enum.frequencies_by(existing, & &1.id), n > 1, into: MapSet.new(), do: id

      changed =
        Enum.reject(incoming, fn row ->
          Map.get(old, row.id) == row and not MapSet.member?(twice, row.id)
        end)

      inserted = Enum.count(changed, &(not Map.has_key?(old, &1.id)))

      with :ok <- Ledger.put(kind, changed),
           :ok <- Ledger.delete(kind, stale) do
        {:ok,
         %{
           inserted: inserted,
           updated: length(changed) - inserted,
           unchanged: length(incoming) - length(changed),
           deleted: length(stale)
         }}
      end
    end
  end

  defp parse(%{"export" => %{} = export}), do: parse(export)

  defp parse(%{} = payload) do
    {tasks, task_errors} = parse_rows(payload, "tasks", @task_spec)
    {waves, wave_errors} = parse_rows(payload, "waves", @wave_spec)
    {entries, entry_errors} = parse_rows(payload, "entries", @entry_spec)

    {exported_at, stamp_errors} =
      case parse_field(Map.fetch(payload, "exportedAt"), :time, :optional) do
        {:ok, at} ->
          # A future stamp would refuse every later, genuine export.
          if future?(at), do: {nil, ["exportedAt is in the future"]}, else: {at, []}

        {:error, why} ->
          {nil, ["exportedAt " <> why]}
      end

    errors =
      stamp_errors ++
        task_errors ++
        wave_errors ++
        entry_errors ++
        row_limit_errors([{"tasks", tasks}, {"waves", waves}, {"entries", entries}])

    # Reference checks only make sense once every task row parsed.
    errors =
      if task_errors == [] do
        task_ids = MapSet.new(tasks, & &1.id)
        errors ++ orphans("waves", waves, task_ids) ++ orphans("entries", entries, task_ids)
      else
        errors
      end

    if errors == [] do
      waves =
        Enum.map(waves, fn
          %{status_changed_at: at} = wave when at in [nil, ""] ->
            %{wave | status_changed_at: wave.updated_at}

          wave ->
            wave
        end)

      {:ok, %{exported_at: exported_at, tasks: tasks, waves: waves, entries: entries}}
    else
      {:error, {:invalid, errors}}
    end
  end

  defp parse(_payload), do: {:error, {:invalid, ["payload must be a JSON object"]}}

  defp future?(nil), do: false

  defp future?(iso) do
    {:ok, at, _offset} = DateTime.from_iso8601(iso)
    DateTime.diff(at, DateTime.utc_now()) > @max_clock_skew_seconds
  end

  defp orphans(name, rows, task_ids) do
    for row <- rows, not MapSet.member?(task_ids, row.task_id) do
      "#{name} (id #{row.id}): taskId #{row.task_id} names no task in the payload"
    end
  end

  defp parse_rows(payload, name, spec) do
    case Map.get(payload, name) do
      list when is_list(list) ->
        {rows, errors, _seen} =
          list
          |> Enum.with_index()
          |> Enum.reduce({[], [], MapSet.new()}, fn {raw, index}, {rows, errors, seen} ->
            case parse_row(raw, spec) do
              {:ok, row} ->
                if MapSet.member?(seen, row.id) do
                  {rows, [label(name, index, raw) <> ": duplicate id" | errors], seen}
                else
                  {[row | rows], errors, MapSet.put(seen, row.id)}
                end

              {:error, why} ->
                {rows, [label(name, index, raw) <> ": " <> why | errors], seen}
            end
          end)

        {Enum.reverse(rows), Enum.reverse(errors)}

      _ ->
        {[], ["#{name} must be a list"]}
    end
  end

  defp label(name, index, %{"id" => id}) when is_integer(id), do: "#{name}[#{index}] (id #{id})"
  defp label(name, index, _raw), do: "#{name}[#{index}]"

  defp parse_row(%{} = raw, spec) do
    {row, problems} =
      Enum.reduce(spec, {%{}, []}, fn {key, field, type, presence}, {row, problems} ->
        case parse_field(Map.fetch(raw, key), type, presence) do
          {:ok, value} -> {Map.put(row, field, value), problems}
          {:error, why} -> {row, ["#{key} #{why}" | problems]}
        end
      end)

    case problems do
      [] -> {:ok, row}
      _ -> {:error, problems |> Enum.reverse() |> Enum.join(", ")}
    end
  end

  defp parse_row(_raw, _spec), do: {:error, "row must be an object"}

  defp parse_field(:error, _type, :optional), do: {:ok, nil}
  defp parse_field(:error, _type, _presence), do: {:error, "is missing"}
  defp parse_field({:ok, nil}, _type, presence) when presence != :required, do: {:ok, nil}
  defp parse_field({:ok, value}, type, _presence), do: parse_value(value, type)

  defp parse_value(value, :id) when is_integer(value) and value > 0, do: {:ok, value}
  defp parse_value(_value, :id), do: {:error, "must be a positive integer"}
  defp parse_value(value, :int) when is_integer(value), do: {:ok, value}
  defp parse_value(_value, :int), do: {:error, "must be an integer"}

  defp parse_value(value, :string) when is_binary(value) do
    cond do
      String.contains?(value, <<0>>) -> {:error, "must not contain a NUL byte"}
      byte_size(value) > @max_field_bytes -> {:error, "exceeds maximum length"}
      true -> {:ok, value}
    end
  end

  defp parse_value(_value, :string), do: {:error, "must be a string"}

  defp parse_value(value, :time) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, _at, _offset} -> {:ok, value}
      {:error, _} -> {:error, "must be an ISO-8601 timestamp"}
    end
  end

  defp parse_value(_value, :time), do: {:error, "must be an ISO-8601 timestamp"}

  # Stored as canonical JSON text (keys sorted at every level) so equal
  # objects compare equal regardless of input key order; non-encodable
  # values are invalid, never a raise.
  defp parse_value(%{} = value, :object) do
    case canonical_json(value) do
      {:ok, encoded} when byte_size(encoded) <= @max_field_bytes -> {:ok, encoded}
      {:ok, _encoded} -> {:error, "exceeds maximum length"}
      :error -> {:error, "must be a JSON-encodable object"}
    end
  end

  defp parse_value(_value, :object), do: {:error, "must be an object"}

  defp parse_value(value, {:enum, allowed}) do
    if value in allowed,
      do: {:ok, value},
      else: {:error, "must be one of #{Enum.join(allowed, "|")}"}
  end

  defp row_limit_errors(named_rows) do
    for {name, rows} <- named_rows, length(rows) > @max_rows do
      "#{name} exceeds maximum of #{@max_rows} rows"
    end
  end

  defp canonical_json(value) do
    case canonical(value) do
      {:ok, canonical_value} ->
        case Jason.encode(canonical_value) do
          {:ok, encoded} -> {:ok, encoded}
          {:error, _} -> :error
        end

      :error ->
        :error
    end
  rescue
    _ -> :error
  end

  defp canonical(%{} = map) do
    pairs =
      Enum.map(map, fn {key, value} -> {to_string(key), value} end)

    if length(pairs) != length(Enum.uniq_by(pairs, &elem(&1, 0))) do
      :error
    else
      pairs
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.reduce_while({:ok, []}, fn {key, value}, {:ok, acc} ->
        case canonical(value) do
          {:ok, canonical_value} -> {:cont, {:ok, [{key, canonical_value} | acc]}}
          :error -> {:halt, :error}
        end
      end)
      |> case do
        {:ok, reversed} -> {:ok, Jason.OrderedObject.new(Enum.reverse(reversed))}
        :error -> :error
      end
    end
  rescue
    _ -> :error
  end

  defp canonical(list) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn value, {:ok, acc} ->
      case canonical(value) do
        {:ok, canonical_value} -> {:cont, {:ok, [canonical_value | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      :error -> :error
    end
  end

  defp canonical(value) when is_binary(value) or is_integer(value) or is_float(value),
    do: {:ok, value}

  defp canonical(value) when is_boolean(value) or is_nil(value), do: {:ok, value}
  defp canonical(value) when is_atom(value), do: {:ok, Atom.to_string(value)}
  defp canonical(_value), do: :error
end
