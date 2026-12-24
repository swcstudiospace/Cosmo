defmodule CosmoHost.Board do
  @moduledoc """
  The host's read-only mirror of the console board (console migration
  T1): tasks, waves and thread entries imported from an
  `exportSpaceData` payload. The console Space stays canonical; the
  only write here is the import.

  The mirror is exact: after an import, rows absent from the payload
  are gone, and re-importing the same payload writes nothing.
  """

  alias CosmoHost.Board.{Ledger, Logic}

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

  # ------------------------------------------------------------------
  # Reads

  @doc "Every task with its derived status, newest id first."
  @spec list_tasks() :: {:ok, [map()]} | {:error, term()}
  def list_tasks do
    with {:ok, tasks} <- Ledger.all(:tasks),
         {:ok, waves} <- Ledger.all(:waves) do
      by_task = Enum.group_by(waves, & &1.task_id)

      {:ok,
       tasks
       |> Enum.reverse()
       |> Enum.map(&with_status(&1, Map.get(by_task, &1.id, [])))}
    end
  end

  @doc """
  One task with its derived status, its waves (position order), its
  thread (id order) and the chain verdict.
  """
  @spec get_task(integer()) :: {:ok, map()} | {:error, :not_found | term()}
  def get_task(id) do
    with {:ok, task, entries} <- fetch_thread(id),
         {:ok, waves} <- Ledger.where(:waves, :task_id, id),
         {:ok, chain} <- verify(task, entries) do
      waves = Enum.sort_by(waves, &{&1.position, &1.id})

      {:ok,
       %{
         task: with_status(task, waves),
         waves: waves,
         entries: entries,
         chain: chain
       }}
    end
  end

  @doc "Recompute a task's audit chain from the stored rows. Never repairs."
  @spec verify_chain(integer()) :: {:ok, map()} | {:error, :not_found | term()}
  def verify_chain(task_id) do
    with {:ok, task, entries} <- fetch_thread(task_id),
         {:ok, verdict} <- verify(task, entries) do
      {:ok, verdict}
    end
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
  # Chain verification: the console's construction (actions.ts).
  # Fields are joined by US, checkpoint records by RS; createdAt is
  # epoch milliseconds; null fields encode as "".

  # `entries` are one task's rows in id order.
  defp verify(task, entries) do
    genesis_id = task.chain_genesis_entry_id

    genesis =
      case genesis_id do
        nil -> Enum.find(entries, &(&1.kind == "chain_genesis"))
        id -> Enum.find(entries, &(&1.id == id))
      end

    cond do
      # The task declares a genesis entry that is not in the stored
      # thread (truncated/tampered import): a failure, not "no-chain".
      genesis_id != nil and is_nil(genesis) ->
        {:ok, verdict("head-mismatch", 0, genesis_id, genesis_id, task.chain_head_hash)}

      is_nil(genesis) and chain_declared?(task) ->
        {:ok, verdict("head-mismatch", 0, nil, nil, task.chain_head_hash)}

      is_nil(genesis) ->
        {:ok, verdict("no-chain", 0, nil, nil, task.chain_head_hash)}

      not (is_binary(genesis.entry_hash) and is_binary(genesis.prev_hash)) ->
        {:ok, verdict("head-mismatch", 0, genesis.id, genesis.id, task.chain_head_hash)}

      true ->
        verify_from(task, entries, genesis)
    end
  end

  defp chain_declared?(task) do
    task.chain_head_hash != nil or task.chain_head_entry_id != nil or
      task.chain_checkpoint != nil
  end

  defp verify_from(task, entries, genesis) do
    {pre, chained} = Enum.split_with(entries, &(&1.id < genesis.id))
    fail = fn reason, at -> {:ok, verdict(reason, 0, genesis.id, at, task.chain_head_hash)} end

    cond do
      task.chain_genesis_entry_id != genesis.id or task.chain_checkpoint != genesis.prev_hash ->
        fail.("head-mismatch", genesis.id)

      bad = Enum.find(pre, &(&1.entry_hash != nil or &1.prev_hash != nil)) ->
        fail.("pre-chain-entry-hashed", bad.id)

      true ->
        case checkpoint(pre) do
          {:ok, hashed} when hashed != genesis.prev_hash ->
            fail.("checkpoint-mismatch", genesis.id)

          {:ok, _} ->
            walk(chained, genesis.prev_hash, 0, task, genesis.id, nil)

          {:error, _} = error ->
            error
        end
    end
  end

  defp walk([], head, checked, task, genesis_id, last_id) do
    if task.chain_head_hash == head and task.chain_head_entry_id == last_id do
      {:ok, verdict(nil, checked, genesis_id, nil, head)}
    else
      {:ok, verdict("head-mismatch", checked, genesis_id, last_id, head)}
    end
  end

  defp walk([entry | rest], expected_prev, checked, task, genesis_id, _last_id) do
    case entry_hash(entry) do
      {:error, _} = error ->
        error

      {:ok, hashed} ->
        reason =
          cond do
            entry.prev_hash == nil or entry.entry_hash == nil -> "unchained-entry"
            entry.prev_hash != expected_prev -> "prev-hash-mismatch"
            hashed != entry.entry_hash -> "entry-hash-mismatch"
            true -> nil
          end

        if reason do
          {:ok, verdict(reason, checked, genesis_id, entry.id, task.chain_head_hash)}
        else
          walk(rest, entry.entry_hash, checked + 1, task, genesis_id, entry.id)
        end
    end
  end

  defp verdict(reason, checked, genesis_id, mismatch_id, head) do
    %{
      ok: reason == nil,
      reason: reason,
      entries_checked: checked,
      genesis_entry_id: genesis_id,
      first_mismatch_entry_id: mismatch_id,
      head_hash: head
    }
  end

  defp checkpoint(pre_entries) do
    pre_entries
    |> Enum.reduce_while({:ok, []}, fn e, {:ok, acc} ->
      case epoch_ms(e.created_at) do
        {:ok, ms} ->
          {:cont, {:ok, [join([e.id, e.kind, e.author, ms, e.body]) | acc]}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, reversed |> Enum.reverse() |> Enum.intersperse("\x1E") |> sha256()}
      {:error, _} = error -> error
    end
  end

  defp entry_hash(e) do
    case epoch_ms(e.created_at) do
      {:ok, ms} ->
        {:ok,
         sha256(
           join([e.prev_hash, e.id, e.kind, e.author, ms, e.body, e.tool_name, e.tool_status])
         )}

      {:error, _} = error ->
        error
    end
  end

  defp join(fields), do: Enum.map_intersperse(fields, "\x1F", &to_string/1)

  defp sha256(iodata), do: :sha256 |> :crypto.hash(iodata) |> Base.encode16(case: :lower)

  # DateTime.to_unix/2 accounts for the parsed offset, giving the same
  # absolute epoch-ms JS Date.parse produces. Unparseable stored values
  # (rows written outside import validation) are an error, not a crash.
  defp epoch_ms(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _offset} -> {:ok, DateTime.to_unix(at, :millisecond)}
      {:error, _} -> {:error, {:invalid_timestamp, iso}}
    end
  end

  defp epoch_ms(iso), do: {:error, {:invalid_timestamp, iso}}

  # ------------------------------------------------------------------
  # Import

  @doc """
  Mirror a decoded `exportSpaceData` payload (bare, or wrapped as the
  action's `{"export": ...}` response). The whole payload is validated
  before anything is written; `{:error, {:invalid, messages}}` names
  every malformed row. Returns per-table
  `%{inserted:, updated:, unchanged:, deleted:}` counts.
  """
  @spec import_payload(term()) :: {:ok, map()} | {:error, {:invalid, [String.t()]} | term()}
  def import_payload(payload) do
    with {:ok, data} <- parse(payload) do
      # F-4: the plane surface has no transaction, so serialise whole
      # imports (mkdir is atomic across processes on one host, e.g. two
      # `mix board.import` runs) and never interleave two mirrors.
      with_import_lock(fn ->
        with :ok <- ensure_tables(),
             :ok <- refuse_wipe(data.tasks),
             {:ok, tasks} <- mirror(:tasks, data.tasks),
             {:ok, waves} <- mirror(:waves, data.waves),
             {:ok, entries} <- mirror(:entries, data.entries) do
          {:ok, %{tasks: tasks, waves: waves, entries: entries}}
        end
      end)
    end
  end

  # Ownership token + heartbeat (F-2): the holder refreshes the lock
  # while it runs, so a long import is never stale, and it only ever
  # removes a lock still carrying its own token.
  @lock_heartbeat_ms 10_000
  @lock_stale_after_s 600

  defp with_import_lock(fun) do
    lock = Path.join(System.tmp_dir!(), @import_lock)
    token = new_lock_token()

    case acquire_import_lock(lock, token, 300) do
      :ok ->
        heartbeat = spawn_lock_heartbeat(lock)

        try do
          fun.()
        after
          stop_lock_heartbeat(heartbeat)
          release_import_lock(lock, token)
        end

      {:error, _} = error ->
        error
    end
  end

  defp new_lock_token do
    "#{System.os_time(:nanosecond)}-#{:os.getpid()}-#{:erlang.unique_integer([:positive, :monotonic])}"
  end

  defp lock_owner_path(lock), do: Path.join(lock, "owner")

  defp spawn_lock_heartbeat(lock), do: spawn(fn -> lock_heartbeat_loop(lock) end)

  defp lock_heartbeat_loop(lock) do
    receive do
      :stop -> :ok
    after
      @lock_heartbeat_ms ->
        File.touch(lock_owner_path(lock))
        File.touch(lock)
        lock_heartbeat_loop(lock)
    end
  end

  defp stop_lock_heartbeat(pid) do
    ref = Process.monitor(pid)
    send(pid, :stop)

    receive do
      {:DOWN, ^ref, _, _, _} -> :ok
    after
      1_000 -> Process.exit(pid, :kill)
    end
  end

  defp release_import_lock(lock, token) do
    case File.read(lock_owner_path(lock)) do
      {:ok, ^token} -> File.rm_rf(lock)
      _ -> :ok
    end
  end

  defp acquire_import_lock(_lock, _token, 0), do: {:error, :import_in_progress}

  defp acquire_import_lock(lock, token, attempts) do
    case File.mkdir(lock) do
      :ok ->
        case File.write(lock_owner_path(lock), token) do
          :ok -> :ok
          {:error, reason} ->
            File.rm_rf(lock)
            {:error, reason}
        end

      {:error, :eexist} ->
        if stale_lock?(lock) do
          break_stale_lock(lock)
          acquire_import_lock(lock, token, attempts)
        else
          Process.sleep(100)
          acquire_import_lock(lock, token, attempts - 1)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Move the dead lock aside atomically (rename) rather than deleting
  # by path, so a lock recreated meanwhile is never removed.
  defp break_stale_lock(lock) do
    trash = "#{lock}.stale.#{new_lock_token()}"

    case File.rename(lock, trash) do
      :ok -> File.rm_rf(trash)
      {:error, _} -> :ok
    end
  end

  defp stale_lock?(lock) do
    target = if File.exists?(lock_owner_path(lock)), do: lock_owner_path(lock), else: lock

    case File.stat(target, time: :posix) do
      {:ok, %{mtime: mtime}} -> System.os_time(:second) - mtime > @lock_stale_after_s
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

    errors =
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

      {:ok, %{tasks: tasks, waves: waves, entries: entries}}
    else
      {:error, {:invalid, errors}}
    end
  end

  defp parse(_payload), do: {:error, {:invalid, ["payload must be a JSON object"]}}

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
