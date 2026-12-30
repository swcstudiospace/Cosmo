defmodule CosmoHost.Board.Write do
  @moduledoc """
  The host's writes to the board, in the console's rules (actions.ts):
  string-keyed attributes in, its zod limits, and `{:ok, map}` out.
  While the Space is canonical every function answers
  `{:error, :space_is_canonical}` and writes nothing.

  Writes are serialised on this node. The ledger has no transaction: a
  task row is written before its thread, and an entry row before the
  chain head that names it, which the next append adopts if the head
  write was lost. A chain is never started here.

  A write that creates a row takes an optional idempotency key. The key
  is stored with the row's id before the row, so a repeat writes what is
  still missing and answers the same id; it never overwrites a stored
  row, and the first payload wins. Keys are scoped to the operation and,
  except for `create_task`, the task.
  """

  alias CosmoHost.Board
  alias CosmoHost.Board.{Chain, Flow, Ledger, Logic}

  @wave_statuses ~w(pending running done blocked)
  @max_duration_ms 86_400_000

  @wave_spec [
    title: {"title", {:string, 1, 200}, :required},
    detail: {"detail", {:string, 0, 1000}, {:default, ""}}
  ]

  @new_task_spec [
    title: {"title", {:string, 1, 160}, :required},
    prompt: {"prompt", {:string, 1, 8000}, :required},
    uplifted_prompt: {"upliftedPrompt", {:string, 0, 12_000}, {:default, ""}},
    sla_limit_minutes: {"slaLimitMinutes", {:int, 1, 10_080}, {:default, nil}},
    waves:
      {"waves",
       {:list, 1, 30,
        @wave_spec ++ [status: {"status", {:enum, @wave_statuses}, {:default, "running"}}]},
       :required}
  ]

  @call_spec [
    tool_name: {"toolName", {:string, 1, 120}, :required},
    summary: {"summary", {:string, 1, 2000}, :required},
    body: {"body", {:string, 0, 12_000}, {:default, ""}},
    seat: {"seat", {:string, 1, 120}, {:default, nil}},
    session_id: {"sessionId", {:string, 1, 120}, {:default, nil}},
    model: {"model", {:string, 1, 120}, {:default, nil}},
    tool_status: {"toolStatus", {:enum, ~w(ok error running)}, {:default, "running"}},
    duration_ms: {"durationMs", {:int, 0, @max_duration_ms}, {:default, nil}}
  ]

  @completion_spec [
    body: {"body", {:string, 1, 12_000}, :required},
    tool_status: {"toolStatus", {:enum, ~w(ok error)}, {:default, "ok"}},
    duration_ms: {"durationMs", {:int, 0, @max_duration_ms}, {:default, nil}}
  ]

  @key_spec [key: {"Idempotency-Key", {:string, 1, 200}, {:default, nil}}]

  @type error ::
          {:error, {:invalid, [String.t()]} | :not_found | :already_completed | term()}
  @type created :: {:ok, %{id: pos_integer()}} | error()

  @doc "A new task with its prompt (and uplift) entries and its waves."
  @spec create_task(map(), String.t() | nil) :: created()
  def create_task(attrs, key \\ nil) do
    with :ok <- host_canonical(),
         {:ok, args} <- cast(attrs, @new_task_spec),
         {:ok, key} <- cast_key(key) do
      locked(fn ->
        once(
          {"create_task", :tasks, nil},
          key,
          &fill_task(&1, args, now()),
          &insert_task(args, &1, now())
        )
      end)
    end
  end

  @doc "One more running wave at the end of a task's list."
  @spec add_wave(integer(), map(), String.t() | nil) :: created()
  def add_wave(task_id, attrs, key \\ nil) do
    with :ok <- host_canonical(),
         {:ok, args} <- cast(attrs, @wave_spec),
         {:ok, key} <- cast_key(key) do
      locked(fn ->
        once(
          {"add_wave", :waves, task_id},
          key,
          &{:ok, %{id: &1.id}, nil},
          &insert_wave(task_id, args, &1, now())
        )
      end)
    end
  end

  @doc "Move a wave; a change is recorded as a status entry in the thread."
  @spec set_wave_status(integer(), String.t()) :: {:ok, %{}} | error()
  def set_wave_status(wave_id, status) do
    with :ok <- host_canonical(),
         {:ok, %{status: status}} <-
           cast(%{"status" => status},
             status: {"status", {:enum, @wave_statuses}, :required}
           ) do
      locked(fn ->
        with :ok <- Ledger.ensure_tables(),
             {:ok, wave} <- fetch(:waves, wave_id),
             {:ok, task} <- fetch(:tasks, wave.task_id) do
          move_wave(task, wave, status, now())
        end
      end)
    end
  end

  @doc "An agent's update in the thread."
  @spec log_update(integer(), String.t(), String.t() | nil) :: created()
  def log_update(task_id, body, key \\ nil),
    do: post(task_id, body, {"log_update", "update", "agent", 12_000}, key)

  @doc "The owner's reply in the thread."
  @spec post_reply(integer(), String.t(), String.t() | nil) :: created()
  def post_reply(task_id, body, key \\ nil),
    do: post(task_id, body, {"reply", "reply", "user", 8000}, key)

  @doc ~S"""
  A tool call: running until `complete_call/3`, or recorded already
  finished when `toolStatus` is `"ok"` or `"error"`.
  """
  @spec start_call(integer(), map(), String.t() | nil) :: created()
  def start_call(task_id, attrs, key \\ nil) do
    with :ok <- host_canonical(),
         {:ok, args} <- cast(attrs, @call_spec),
         {:ok, key} <- cast_key(key) do
      locked(fn ->
        now = now()
        running? = args.tool_status == "running"

        fields = %{
          kind: "tool_call",
          author: "agent",
          body: if(args.body == "", do: args.summary, else: args.body),
          tool_name: args.tool_name,
          tool_status: args.tool_status,
          call_summary: args.summary,
          seat: args.seat,
          session_id: args.session_id,
          model: args.model,
          started_at: now,
          completed_at: if(not running?, do: now),
          duration_ms: if(not running?, do: args.duration_ms),
          heartbeat_at: now
        }

        verb = if running?, do: :started, else: :completed
        keyed_append("start_call", task_id, key, fields, {:call, verb, task_id}, now)
      end)
    end
  end

  @doc """
  Finish a running tool call. Its body and status are hash inputs, so a
  chained task is resealed from the call, or, when the call ran before
  the chain began, from a new genesis checkpoint. A chain that does not
  verify first is not resealed: it keeps failing.
  """
  @spec complete_call(integer(), integer(), map()) :: created()
  def complete_call(task_id, call_id, attrs) do
    with :ok <- host_canonical(),
         {:ok, args} <- cast(attrs, @completion_spec) do
      locked(fn ->
        now = now()

        with {:ok, task} <- fetch(:tasks, task_id),
             {:ok, call} <- running_call(task_id, call_id),
             done = %{
               call
               | body: args.body,
                 tool_status: args.tool_status,
                 completed_at: now,
                 duration_ms: args.duration_ms || elapsed_ms(call, now),
                 heartbeat_at: now
             },
             {:ok, task, rows} <- reseal(task, done),
             :ok <- Ledger.put(:entries, rows),
             :ok <- touch(task, now) do
          {:ok, %{id: call_id}, {:call, :completed, task_id}}
        end
      end)
    end
  end

  @doc "Mark a running tool call as still alive."
  @spec heartbeat_call(integer(), integer()) :: {:ok, %{}} | error()
  def heartbeat_call(task_id, call_id) do
    with :ok <- host_canonical() do
      locked(fn ->
        now = now()

        with {:ok, task} <- fetch(:tasks, task_id),
             {:ok, call} <- running_call(task_id, call_id),
             :ok <- Ledger.put(:entries, [%{call | heartbeat_at: now}]),
             :ok <- touch(task, now) do
          {:ok, %{}, nil}
        end
      end)
    end
  end

  # ------------------------------------------------------------------

  defp host_canonical do
    case Board.canonical() do
      :host -> :ok
      :space -> {:error, :space_is_canonical}
      other -> {:error, {:invalid_canonical, other}}
    end
  end

  # `fun` answers `{:ok, reply, event | nil}` or an error. The event is
  # published outside the lock: a slow JetStream must not hold up writes.
  defp locked(fun) do
    case :global.trans({{Board, :write}, self()}, fun, [node()]) do
      {:ok, reply, event} ->
        with {entity, verb, task_id} <- event, do: Flow.publish(entity, verb, task_id)
        {:ok, reply}

      {:error, _} = error ->
        error
    end
  end

  # `replay` finishes a write whose first row the key already names;
  # `insert` writes afresh and calls `reserve` before that first row. A key
  # whose row never landed inserts again under new ids.
  defp once({kind, table, task_id}, key, replay, insert) do
    with :ok <- Ledger.ensure_tables(),
         {:ok, record} <- lookup(kind, key, task_id),
         {:ok, row} <- reserved_row(table, record) do
      if row, do: replay.(row), else: insert.(reserver(kind, key, record))
    end
  end

  defp lookup(_kind, nil, _task_id), do: {:ok, nil}
  defp lookup(kind, key, task_id), do: Ledger.keyed(kind, key, task_id)

  defp reserved_row(_table, nil), do: {:ok, nil}

  defp reserved_row(table, record) do
    case fetch(table, record.row_id) do
      {:error, :not_found} -> {:ok, nil}
      result -> result
    end
  end

  defp reserver(_kind, nil, _record), do: &unkeyed/2

  defp reserver(kind, key, record) do
    fn task_id, row_id ->
      with {:ok, id} <- record_id(record) do
        row = %{id: id, idem_key: key, kind: kind, task_id: task_id, row_id: row_id}
        Ledger.put(:idempotency, [row])
      end
    end
  end

  defp unkeyed(_task_id, _row_id), do: :ok

  defp record_id(%{id: id}), do: {:ok, id}

  defp record_id(nil) do
    with {:ok, max} <- Ledger.max_id(:idempotency), do: {:ok, max + 1}
  end

  defp insert_task(args, reserve, now) do
    with {:ok, max} <- Ledger.max_id(:tasks) do
      id = max + 1

      task = %{
        id: id,
        title: args.title,
        prompt: args.prompt,
        uplifted_prompt: if(args.uplifted_prompt != "", do: args.uplifted_prompt),
        status_override: nil,
        sla_limit_minutes: args.sla_limit_minutes,
        chain_head_hash: nil,
        chain_head_entry_id: nil,
        chain_genesis_entry_id: nil,
        chain_checkpoint: nil,
        tracker_sync: nil,
        created_at: now,
        updated_at: now
      }

      # The task first: a partial create stays visible and keeps its id.
      with :ok <- reserve.(id, id),
           :ok <- Ledger.put(:tasks, [task]),
           {:ok, reply, _event} <- fill_task(task, args, now) do
        {:ok, reply, {:task, :created, id}}
      end
    end
  end

  # Write the thread and the waves a new task starts with, where missing.
  # Each is one statement, so it landed whole or not at all.
  defp fill_task(%{id: id} = task, args, now) do
    with {:ok, entries} <- Ledger.where(:entries, :task_id, id),
         {:ok, waves} <- Ledger.where(:waves, :task_id, id),
         {:ok, entry_max} <- Ledger.max_id(:entries),
         {:ok, wave_max} <- Ledger.max_id(:waves) do
      prompt = %{kind: "prompt", author: "user", body: task.prompt}

      uplifts =
        if task.uplifted_prompt,
          do: [%{kind: "uplift", author: "agent", body: task.uplifted_prompt}],
          else: []

      new_entries =
        if Enum.any?(entries, &(&1.kind == "prompt")) do
          []
        else
          for {fields, n} <- Enum.with_index([prompt | uplifts], entry_max + 1),
              do: entry(n, id, fields, now)
        end

      new_waves =
        if waves == [] do
          for {wave, position} <- Enum.with_index(args.waves, 1),
              do: wave(wave_max + position, id, position, wave, wave.status, now)
        else
          []
        end

      with :ok <- Ledger.put(:entries, new_entries),
           :ok <- Ledger.put(:waves, new_waves) do
        event = if new_entries != [] or new_waves != [], do: {:task, :created, id}
        {:ok, %{id: id}, event}
      end
    end
  end

  defp insert_wave(task_id, args, reserve, now) do
    with {:ok, task} <- fetch(:tasks, task_id),
         {:ok, waves} <- Ledger.where(:waves, :task_id, task_id),
         {:ok, max} <- Ledger.max_id(:waves),
         wave = wave(max + 1, task_id, length(waves) + 1, args, "running", now),
         :ok <- reserve.(task_id, wave.id),
         :ok <- Ledger.put(:waves, [wave]),
         :ok <- touch(task, now) do
      {:ok, %{id: wave.id}, {:wave, :added, task_id}}
    end
  end

  defp move_wave(task, %{status: status}, status, now) do
    with :ok <- touch(task, now), do: {:ok, %{}, nil}
  end

  defp move_wave(task, wave, status, now) do
    title = Logic.sanitize_structured_text(wave.title)

    fields = %{
      kind: "status",
      author: "agent",
      body: "Wave #{wave.position} — #{title} [##{wave.id}]: #{wave.status} → #{status}"
    }

    moved = %{wave | status: status, updated_at: now, status_changed_at: now}

    with :ok <- Ledger.put(:waves, [moved]),
         {:ok, _id} <- append(task, fields, now) do
      {:ok, %{}, {:wave, :status_changed, task.id}}
    end
  end

  defp post(task_id, body, {operation, kind, author, max}, key) do
    with :ok <- host_canonical(),
         {:ok, %{body: body}} <-
           cast(%{"body" => body}, body: {"body", {:string, 1, max}, :required}),
         {:ok, key} <- cast_key(key) do
      locked(fn ->
        fields = %{kind: kind, author: author, body: body}
        keyed_append(operation, task_id, key, fields, {:entry, :appended, task_id}, now())
      end)
    end
  end

  defp keyed_append(operation, task_id, key, fields, event, now) do
    once(
      {operation, :entries, task_id},
      key,
      fn entry ->
        with {:ok, task} <- fetch(:tasks, task_id),
             :ok <- adopt_head(task) do
          {:ok, %{id: entry.id}, nil}
        end
      end,
      fn reserve ->
        with {:ok, task} <- fetch(:tasks, task_id),
             {:ok, id} <- append(task, fields, now, reserve) do
          {:ok, %{id: id}, event}
        end
      end
    )
  end

  defp append(task, fields, now, reserve \\ &unkeyed/2) do
    with {:ok, max} <- Ledger.max_id(:entries),
         {:ok, task, entry} <- link(task, entry(max + 1, task.id, fields, now)),
         :ok <- reserve.(task.id, entry.id),
         :ok <- Ledger.put(:entries, [entry]),
         :ok <- touch(task, now) do
      {:ok, entry.id}
    end
  end

  defguardp chained(task)
            when task.chain_genesis_entry_id != nil and task.chain_head_hash != nil

  defp link(task, entry) when chained(task) do
    with {:ok, entries} <- Ledger.where(:entries, :task_id, task.id),
         {:ok, task} <- adopt_tail(task, entries),
         entry = %{entry | prev_hash: task.chain_head_hash},
         {:ok, hash} <- Chain.entry_hash(entry) do
      {:ok, head(task, entry.id, hash), %{entry | entry_hash: hash}}
    end
  end

  defp link(task, entry), do: {:ok, task, entry}

  # A replayed entry landed; the write that made it the head may not have.
  defp adopt_head(task) when chained(task) do
    with {:ok, entries} <- Ledger.where(:entries, :task_id, task.id),
         {:ok, adopted} <- adopt_tail(task, entries) do
      if adopted == task, do: :ok, else: Ledger.put(:tasks, [adopted])
    end
  end

  defp adopt_head(_task), do: :ok

  # Crash repair: an entry that was written but never became the head.
  defp adopt_tail(task, entries) do
    after_id = task.chain_head_entry_id || 0

    Enum.reduce_while(entries, {:ok, task}, fn entry, {:ok, task} ->
      if entry.id > after_id and entry.prev_hash == task.chain_head_hash do
        case Chain.entry_hash(entry) do
          {:ok, hash} when hash == entry.entry_hash ->
            {:cont, {:ok, head(task, entry.id, hash)}}

          {:ok, _other} ->
            {:cont, {:ok, task}}

          {:error, _} = error ->
            {:halt, error}
        end
      else
        {:cont, {:ok, task}}
      end
    end)
  end

  defp head(task, id, hash), do: %{task | chain_head_entry_id: id, chain_head_hash: hash}

  # The task and the entry rows to store for the completed call `done`
  # (`resealFromEntryLocked`, PR #135 F-24).
  # Resealing a tampered chain would make it verify as intact, so the chain
  # as stored (after crash repair) must verify first.
  defp reseal(task, done) when chained(task) do
    with {:ok, entries} <- Ledger.where(:entries, :task_id, task.id),
         {:ok, adopted} <- adopt_tail(task, entries),
         {:ok, %{ok: intact?}} <- Chain.verify(adopted, entries) do
      entries = Enum.map(entries, &if(&1.id == done.id, do: done, else: &1))

      cond do
        # A broken chain keeps its stored head, adopted tail or not.
        not intact? ->
          {:ok, task, [done]}

        done.id < adopted.chain_genesis_entry_id ->
          reseal_checkpoint(adopted, done, entries)

        true ->
          relink(adopted, Enum.drop_while(entries, &(&1.id < done.id)), done.prev_hash)
      end
    end
  end

  defp reseal(task, done), do: {:ok, task, [done]}

  # The call ran before the chain began, so its body feeds the checkpoint.
  defp reseal_checkpoint(task, done, entries) do
    {pre, chain} = Enum.split_while(entries, &(&1.id < task.chain_genesis_entry_id))

    with {:ok, checkpoint} <- Chain.checkpoint(pre),
         {:ok, task, rows} <- relink(task, chain, checkpoint) do
      {:ok, %{task | chain_checkpoint: checkpoint}, [done | rows]}
    end
  end

  # Re-link the hashed entries of `entries` onto `prev`, moving the head.
  defp relink(task, entries, prev) do
    entries
    |> Enum.reject(&(&1.entry_hash == nil))
    |> Enum.reduce_while({:ok, task, [], prev}, fn entry, {:ok, task, rows, prev} ->
      entry = %{entry | prev_hash: prev}

      case Chain.entry_hash(entry) do
        {:ok, hash} ->
          row = %{entry | entry_hash: hash}
          {:cont, {:ok, head(task, entry.id, hash), [row | rows], hash}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, task, rows, _prev} -> {:ok, task, Enum.reverse(rows)}
      {:error, _} = error -> error
    end
  end

  defp fetch(kind, id) do
    case Ledger.where(kind, :id, id) do
      {:ok, [row]} -> {:ok, row}
      {:ok, []} -> {:error, :not_found}
      {:ok, _rows} -> {:error, :duplicate_rows}
      {:error, _} = error -> error
    end
  end

  defp running_call(task_id, call_id) do
    case fetch(:entries, call_id) do
      {:ok, %{task_id: ^task_id, kind: "tool_call", tool_status: "running"} = call} ->
        {:ok, call}

      {:ok, %{task_id: ^task_id, kind: "tool_call"}} ->
        {:error, :already_completed}

      {:ok, _other} ->
        {:error, :not_found}

      {:error, _} = error ->
        error
    end
  end

  defp touch(task, now), do: Ledger.put(:tasks, [%{task | updated_at: now}])

  defp wave(id, task_id, position, args, status, now) do
    %{
      id: id,
      task_id: task_id,
      position: position,
      title: args.title,
      detail: args.detail,
      status: status,
      created_at: now,
      updated_at: now,
      status_changed_at: now
    }
  end

  defp entry(id, task_id, fields, now) do
    Map.merge(
      %{
        id: id,
        task_id: task_id,
        tool_name: nil,
        tool_status: nil,
        call_summary: nil,
        seat: nil,
        session_id: nil,
        model: nil,
        started_at: nil,
        completed_at: nil,
        duration_ms: nil,
        heartbeat_at: nil,
        prev_hash: nil,
        entry_hash: nil,
        created_at: now
      },
      fields
    )
  end

  defp now,
    do: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  # Imported rows were validated as ISO-8601 before they were stored.
  defp elapsed_ms(call, now) do
    {:ok, from, _} = DateTime.from_iso8601(call.started_at || call.created_at)
    {:ok, to, _} = DateTime.from_iso8601(now)
    max(0, DateTime.diff(to, from, :millisecond))
  end

  # ------------------------------------------------------------------
  # Attributes. An absent or null key takes its default; strings are
  # trimmed and measured in UTF-16 units, as zod measures them.

  defp cast_key(key) do
    with {:ok, %{key: key}} <- cast(%{"Idempotency-Key" => key}, @key_spec), do: {:ok, key}
  end

  defp cast(attrs, spec) do
    case cast_map(attrs, spec) do
      {:ok, _} = ok -> ok
      {:error, messages} -> {:error, {:invalid, messages}}
    end
  end

  defp cast_map(%{} = attrs, spec) do
    {values, errors} =
      Enum.reduce(spec, {%{}, []}, fn {field, {key, type, presence}}, {values, errors} ->
        result =
          case {Map.get(attrs, key), presence} do
            {nil, {:default, default}} -> {:ok, default}
            {nil, :required} -> {:error, ["is required"]}
            {value, _} -> cast_value(value, type)
          end

        case result do
          {:ok, value} -> {Map.put(values, field, value), errors}
          {:error, whys} -> {values, errors ++ Enum.map(whys, &"#{key} #{&1}")}
        end
      end)

    if errors == [], do: {:ok, values}, else: {:error, errors}
  end

  defp cast_map(_attrs, _spec), do: {:error, ["must be an object"]}

  defp cast_value(value, {:string, min, max}) when is_binary(value) do
    with true <- String.valid?(value) and not String.contains?(value, <<0>>),
         value = String.trim(value),
         length = utf16_length(value),
         true <- length >= min and length <= max do
      {:ok, value}
    else
      false -> {:error, ["must be #{min} to #{max} characters of text"]}
    end
  end

  defp cast_value(value, {:int, min, max})
       when is_integer(value) and value >= min and value <= max,
       do: {:ok, value}

  defp cast_value(_value, {:int, min, max}),
    do: {:error, ["must be an integer from #{min} to #{max}"]}

  defp cast_value(value, {:enum, allowed}) do
    if value in allowed,
      do: {:ok, value},
      else: {:error, ["must be one of #{Enum.join(allowed, "|")}"]}
  end

  defp cast_value(value, {:list, min, max, spec}) when is_list(value) do
    if length(value) >= min and length(value) <= max do
      results = Enum.map(value, &cast_map(&1, spec))

      errors =
        for {{:error, whys}, index} <- Enum.with_index(results), why <- whys do
          "[#{index}] #{why}"
        end

      if errors == [],
        do: {:ok, Enum.map(results, fn {:ok, item} -> item end)},
        else: {:error, errors}
    else
      {:error, ["must have #{min} to #{max} items"]}
    end
  end

  defp cast_value(_value, {:string, _, _}), do: {:error, ["must be a string"]}
  defp cast_value(_value, {:list, _, _, _}), do: {:error, ["must be a list"]}

  defp utf16_length(value),
    do: value |> :unicode.characters_to_binary(:utf8, :utf16) |> byte_size() |> div(2)
end
