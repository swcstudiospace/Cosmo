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
         {:ok, waves} <- Ledger.where(:waves, :task_id, id) do
      waves = Enum.sort_by(waves, &{&1.position, &1.id})

      {:ok,
       %{
         task: with_status(task, waves),
         waves: waves,
         entries: entries,
         chain: verify(task, entries)
       }}
    end
  end

  @doc "Recompute a task's audit chain from the stored rows. Never repairs."
  @spec verify_chain(integer()) :: {:ok, map()} | {:error, :not_found | term()}
  def verify_chain(task_id) do
    with {:ok, task, entries} <- fetch_thread(task_id) do
      {:ok, verify(task, entries)}
    end
  end

  defp fetch_thread(id) do
    case Ledger.where(:tasks, :id, id) do
      {:ok, [task]} ->
        with {:ok, entries} <- Ledger.where(:entries, :task_id, id), do: {:ok, task, entries}

      {:ok, []} ->
        {:error, :not_found}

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
    genesis =
      case task.chain_genesis_entry_id do
        nil -> Enum.find(entries, &(&1.kind == "chain_genesis"))
        id -> Enum.find(entries, &(&1.id == id))
      end

    case genesis do
      %{entry_hash: hash, prev_hash: prev} when is_binary(hash) and is_binary(prev) ->
        verify_from(task, entries, genesis)

      _ ->
        verdict("no-chain", 0, nil, nil, task.chain_head_hash)
    end
  end

  defp verify_from(task, entries, genesis) do
    {pre, chained} = Enum.split_with(entries, &(&1.id < genesis.id))
    stored_head = task.chain_head_hash
    fail = &verdict(&1, 0, genesis.id, &2, stored_head)

    cond do
      task.chain_genesis_entry_id != genesis.id or task.chain_checkpoint != genesis.prev_hash ->
        fail.("head-mismatch", genesis.id)

      bad = Enum.find(pre, &(&1.entry_hash != nil or &1.prev_hash != nil)) ->
        fail.("pre-chain-entry-hashed", bad.id)

      checkpoint(pre) != genesis.prev_hash ->
        fail.("checkpoint-mismatch", genesis.id)

      true ->
        walk(chained, genesis.prev_hash, 0, task, genesis.id, nil)
    end
  end

  defp walk([], head, checked, task, genesis_id, last_id) do
    if task.chain_head_hash == head and task.chain_head_entry_id == last_id do
      verdict(nil, checked, genesis_id, nil, head)
    else
      verdict("head-mismatch", checked, genesis_id, last_id, head)
    end
  end

  defp walk([entry | rest], expected_prev, checked, task, genesis_id, _last_id) do
    reason =
      cond do
        entry.prev_hash == nil or entry.entry_hash == nil -> "unchained-entry"
        entry.prev_hash != expected_prev -> "prev-hash-mismatch"
        entry_hash(entry) != entry.entry_hash -> "entry-hash-mismatch"
        true -> nil
      end

    if reason do
      verdict(reason, checked, genesis_id, entry.id, task.chain_head_hash)
    else
      walk(rest, entry.entry_hash, checked + 1, task, genesis_id, entry.id)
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
    |> Enum.map_intersperse("\x1E", fn e ->
      join([e.id, e.kind, e.author, epoch_ms(e.created_at), e.body])
    end)
    |> sha256()
  end

  defp entry_hash(e) do
    sha256(
      join([
        e.prev_hash,
        e.id,
        e.kind,
        e.author,
        epoch_ms(e.created_at),
        e.body,
        e.tool_name,
        e.tool_status
      ])
    )
  end

  defp join(fields), do: Enum.map_intersperse(fields, "\x1F", &to_string/1)

  defp sha256(iodata), do: :sha256 |> :crypto.hash(iodata) |> Base.encode16(case: :lower)

  defp epoch_ms(iso) do
    {:ok, at, _offset} = DateTime.from_iso8601(iso)
    DateTime.to_unix(at, :millisecond)
  end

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
    with {:ok, data} <- parse(payload),
         :ok <- ensure_tables(),
         :ok <- refuse_wipe(data.tasks),
         {:ok, tasks} <- mirror(:tasks, data.tasks),
         {:ok, waves} <- mirror(:waves, data.waves),
         {:ok, entries} <- mirror(:entries, data.entries) do
      {:ok, %{tasks: tasks, waves: waves, entries: entries}}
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
    errors = task_errors ++ wave_errors ++ entry_errors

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
    if String.contains?(value, <<0>>),
      do: {:error, "must not contain a NUL byte"},
      else: {:ok, value}
  end

  defp parse_value(_value, :string), do: {:error, "must be a string"}

  defp parse_value(value, :time) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, _at, _offset} -> {:ok, value}
      {:error, _} -> {:error, "must be an ISO-8601 timestamp"}
    end
  end

  defp parse_value(_value, :time), do: {:error, "must be an ISO-8601 timestamp"}

  # Stored as JSON text; the encoding escapes any NUL byte.
  defp parse_value(%{} = value, :object), do: {:ok, Jason.encode!(value)}
  defp parse_value(_value, :object), do: {:error, "must be an object"}

  defp parse_value(value, {:enum, allowed}) do
    if value in allowed,
      do: {:ok, value},
      else: {:error, "must be one of #{Enum.join(allowed, "|")}"}
  end
end
