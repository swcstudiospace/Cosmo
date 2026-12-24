defmodule CosmoHost.Agent.Session do
  @moduledoc """
  One agent session. The proved turn kernel decides; this process carries its
  effects out, in order, and feeds back what happened.

  Work is a FIFO of actions, drained after each message. An action that cannot
  be made durable stays at the head, the turn node is held, and a timer tries it
  again; nothing is acknowledged to the kernel before it is in the journal.

  The journal holds the transcript entries and, beside them, the records a
  restart needs: `session`, `queued`, `turn_start`, `started`, `approval` and
  `outcome`.
  """

  use GenServer, restart: :temporary

  alias CosmoHost.Agent.{Frame, Tools}
  alias CosmoHost.Native

  require Logger

  @default_max_model_calls 32
  # The kernel's queue and list limit.
  @max_queued 256
  # In-memory records are a bounded window; the journal keeps the full history
  # and the model only ever sees a capped prompt.
  @max_records 1_000
  @max_calls_bytes 524_288
  @public ["input", "assistant", "tool_result", "note", "turn_end", "event"]
  @history ["input", "assistant", "tool_result", "note"]
  @stops ["end", "tool_use", "length", "other"]

  @spec start_link({String.t(), keyword()}) :: GenServer.on_start()
  def start_link({session_id, opts}) do
    name = {:via, Registry, {CosmoHost.Agent.Registry, session_id}}
    GenServer.start_link(__MODULE__, {session_id, opts}, name: name)
  end

  # ------------------------------------------------------------------
  # Callbacks

  @impl true
  def init({id, opts}) do
    CosmoHost.Agent.Reviver.watch(id, opts)

    case safe_journal_load(Keyword.fetch!(opts, :journal), id) do
      {:ok, records} ->
        if Enum.all?(records, &is_integer(&1["seq"])) do
          case register(new_state(id, opts, records), records, opts[:new]) do
            {:ok, state} -> {:ok, state, {:continue, :recover}}
            {:error, reason} -> {:stop, reason}
          end
        else
          {:stop, :corrupt_journal}
        end

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_continue(:recover, state), do: {:noreply, state |> recover() |> drain()}
  def handle_continue(:drain, state), do: {:noreply, drain(state)}

  @impl true
  def handle_call({:submit, _content, _lane, _source}, _from, %{queue: queue} = state)
      when length(queue) >= @max_queued do
    # With no turn running the queue would never drain: start one.
    state = if state.turn, do: state, else: push(state, :maybe_start)
    {:reply, {:error, :queue_full}, state, {:continue, :drain}}
  end

  # While a stamped persist is stalled, allocating seqs for new entries
  # would let them collide with the held ones when the stall retries.
  def handle_call({:submit, _content, _lane, _source}, _from, %{stall: %{} } = state) do
    {:reply, {:error, :journal_unavailable}, state}
  end

  def handle_call({:submit, content, lane, source}, _from, state) do
    input_id = "in-" <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

    entry = %{
      "kind" => "queued",
      "id" => input_id,
      "lane" => lane,
      "source" => source,
      "content" => Frame.cap_input(content)
    }

    {stamped, state} = stamp(state, [entry])

    case state.journal.append(state.id, stamped) do
      :ok ->
        action = if state.turn, do: {:input, input_id}, else: :maybe_start
        state = state |> commit(stamped) |> push(action)
        {:reply, {:ok, input_id}, state, {:continue, :drain}}

      {:error, _} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:answer_approval, _call_id, _approved}, _from, %{turn: nil} = state) do
    {:reply, {:error, :unknown_call}, state}
  end

  def handle_call({:answer_approval, _call_id, _approved}, _from, %{stall: %{}} = state) do
    {:reply, {:error, :journal_unavailable}, state}
  end

  def handle_call({:answer_approval, call_id, approved}, _from, state) do
    pending = if state.turn, do: state.turn.pending, else: []

    # The graph has a single gate, for the head pending call: answering any
    # other call would consume the head's gate and diverge from the kernel.
    case pending do
      [%{"id" => ^call_id} | rest] ->
        decision = if approved, do: "approve", else: "reject"
        # Durable before the gate is consumed or re-armed, so a death in
        # between re-asks the approval instead of silently losing it.
        entry = %{"kind" => "approval_answer", "id" => call_id, "approved" => approved}
        {stamped, state} = stamp(state, [entry])

        case state.journal.append(state.id, stamped) do
          :ok ->
            state = commit(state, stamped)
            on_node(state, :answer_gate, [decision])

            state =
              %{state | turn: %{state.turn | pending: rest, gated: false}}
              |> gate_next()
              |> push({:event, "approval.answer", %{"id" => call_id, "approved" => approved}})

            {:reply, :ok, state, {:continue, :drain}}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end

      _other ->
        {:reply, {:error, :unknown_call}, state}
    end
  end

  def handle_call(:cancel, _from, %{turn: nil} = state),
    do: {:reply, {:error, :not_running}, state}

  def handle_call(:cancel, _from, %{stall: %{}} = state) do
    {:reply, {:error, :journal_unavailable}, state}
  end

  def handle_call(:cancel, _from, state) do
    # Journalled before it is acknowledged, so a restart cannot resume the turn.
    {stamped, state} = stamp(state, [%{"kind" => "cancel"}])

    case state.journal.append(state.id, stamped) do
      :ok ->
        state =
          state
          |> commit(stamped)
          |> stop_tasks()
          |> stop_model_task()
          |> stop_capacity_hold()
          |> ungate()

        turn = %{state.turn | cancelled: true, model_ref: nil}
        state = push(%{state | turn: turn}, {:event, "cancel", %{}})
        {:reply, :ok, state, {:continue, :drain}}

      # Not recorded: change nothing. Killing tasks or rejecting the gate
      # here would diverge live state from a journal that never saw a cancel.
      {:error, reason} ->
        {:reply, {:error, {:cancel_not_recorded, reason}}, state}
    end
  end

  def handle_call(:status, _from, state), do: {:reply, {:ok, status(state)}, state}

  def handle_call(:transcript, _from, state) do
    entries = state.records |> Enum.reverse() |> Enum.filter(&(&1["kind"] in @public))
    {:reply, {:ok, entries}, state}
  end

  @impl true
  def handle_info({:agent_model, ref, result}, %{turn: %{model_ref: ref}} = state)
      when is_reference(ref) do
    state = %{state | turn: %{state.turn | model_ref: nil, model_pid: nil}}

    state =
      case result do
        {:ok, response} -> model_replied(state, response)
        {:error, reason} -> model_failed(state, reason)
      end

    {:noreply, drain(state)}
  end

  def handle_info({ref, {ok, content}}, %{turn: %{tasks: tasks}} = state)
      when is_map_key(tasks, ref) do
    Process.demonitor(ref, [:flush])
    {task, tasks} = Map.pop(tasks, ref)
    state = %{state | turn: %{state.turn | tasks: tasks}}
    {:noreply, state |> finish_call(task.id, ok, content) |> drain()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{turn: %{tasks: tasks}} = state)
      when is_map_key(tasks, ref) do
    {task, tasks} = Map.pop(tasks, ref)
    state = %{state | turn: %{state.turn | tasks: tasks}}
    content = "tool crashed: " <> describe(reason)
    {:noreply, state |> finish_call(task.id, false, content) |> drain()}
  end

  def handle_info(:retry, %{stall: %{} = stall} = state) do
    {:noreply, drain(%{state | stall: %{stall | waiting: false}})}
  end

  def handle_info({:capacity_retry, n}, %{turn: %{n: n, capacity_timer: timer}} = state)
      when timer != nil do
    state = %{state | turn: %{state.turn | capacity_timer: nil, capacity_held: false}}
    on_node(state, :resume, [])
    {:noreply, state |> ask_model(state.turn.nudge) |> drain()}
  end

  def handle_info(_stale, state), do: {:noreply, state}

  # ------------------------------------------------------------------
  # Start and restart

  defp new_state(id, opts, records) do
    stored = Enum.find(records, %{}, &(&1["kind"] == "session"))
    revive? = records != []

    # On revive the journalled values are the session's identity: caller opts
    # must never widen owner/kind/depth/parent/max_model_calls past them.
    # Map.has_key?/2 keeps a stored false instead of falling back.
    pick = fn key, opt, default ->
      cond do
        Map.has_key?(stored, key) ->
          stored[key]

        revive? ->
          default

        true ->
          case Keyword.fetch(opts, opt) do
            {:ok, nil} -> default
            {:ok, value} -> value
            :error -> default
          end
      end
    end

    %{
      id: id,
      title: pick.("title", :title, "session " <> id),
      owner: pick.("owner", :owner, "operator"),
      kind: pick.("kind_of", :kind, "primary"),
      depth: pick.("depth", :depth, 0),
      parent: pick.("parent", :parent, nil),
      max_model_calls: pick.("max_model_calls", :max_model_calls, @default_max_model_calls),
      provider: Keyword.fetch!(opts, :provider),
      tools: grant_filter(stored, Keyword.fetch!(opts, :tools)),
      journal: Keyword.fetch!(opts, :journal),
      graph: Keyword.fetch!(opts, :graph),
      backoff:
        opts[:backoff_ms] ||
          Application.get_env(:cosmo_host, :agent_backoff_ms, {500, 30_000}),
      records: Enum.reverse(records),
      call_ids: call_ids(records),
      seq: Enum.reduce(records, 0, &max(&1["seq"], &2)) + 1,
      queue: [],
      outcomes: %{},
      turn: nil,
      turn_no: 0,
      node_id: nil,
      last_reason: nil,
      actions: :queue.new(),
      stall: nil
    }
  end

  defp grant_filter(%{"tools" => names}, tools) when is_list(names),
    do: Enum.filter(tools, &(&1.name in names))

  defp grant_filter(%{} = stored, _tools) when stored != %{}, do: []
  defp grant_filter(_stored, tools), do: tools

  defp safe_journal_load(journal, id) do
    journal.load(id)
  rescue
    _ -> {:error, :corrupt_journal}
  catch
    _, _ -> {:error, :corrupt_journal}
  end

  defp register(state, [], true) do
    entry = %{
      "kind" => "session",
      "title" => state.title,
      "owner" => state.owner,
      "kind_of" => state.kind,
      "depth" => state.depth,
      "parent" => state.parent,
      "max_model_calls" => state.max_model_calls,
      "tools" => Enum.map(state.tools, & &1.name),
      "decisions" => Map.new(state.tools, &{&1.name, &1.decision})
    }

    {stamped, state} = stamp(state, [entry])

    with :ok <- state.journal.append(state.id, stamped), do: {:ok, commit(state, stamped)}
  end

  defp register(_state, [], _new), do: {:error, :not_found}
  defp register(state, _records, _new), do: {:ok, state}

  defp recover(state) do
    records = Enum.reverse(state.records)

    admitted =
      for %{"kind" => "input", "id" => id} <- records, into: MapSet.new(), do: id

    queued =
      for %{"kind" => "queued", "id" => id} = record <- records,
          not MapSet.member?(admitted, id),
          do: record

    state = %{state | queue: Enum.map(queued, &queue_item/1)}

    case records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last() do
      nil ->
        push(state, :maybe_start)

      %{"turn" => n, "node_id" => node_id} ->
        turn_records = Enum.filter(records, &(&1["turn"] == n))
        state = %{state | turn_no: n, node_id: node_id}

        case Enum.find(turn_records, &(&1["kind"] == "turn_end")) do
          nil ->
            resume_turn(%{state | turn: new_turn(state.id, n, node_id)}, turn_records)

          ended ->
            state = %{state | last_reason: ended["reason"]}
            state = land_or_hold(state, n, node_id, turn_records, ended)
            if ended["completed"] or starts_next?(state, ended["reason"]),
              do: push(state, :maybe_start),
              else: state
        end
    end
  end

  # A refused turn admits nothing and would be refused again at once: it
  # waits for the next submit.
  defp starts_next?(state, reason), do: state.queue != [] and reason != "kernel_refused"

  # The last turn has no end: a new kernel is told what was left without a result.
  defp resume_turn(state, records) do
    # Refused when the node is already active, which is what is wanted.
    _ = state.graph.resume(state.turn.node_id)
    history = Enum.filter(records, &(&1["kind"] in @history))
    cancelled? = Enum.any?(records, &(&1["kind"] == "cancel"))

    case List.last(history) do
      # The kernel had decided to end: the note is its last word.
      %{"kind" => "note", "reason" => reason} ->
        end_turn(state, reason, reason == "text_response")

      # The closing reply was recorded; only the end of the turn was lost.
      %{"kind" => "assistant", "calls" => [], "text" => text}
      when text != "" and not cancelled? ->
        end_turn(state, "text_response", true)

      nil when state.queue == [] ->
        end_turn(state, "interrupted", false)

      _ ->
        {state, unfinished} = unfinished(state, records)
        state = push(state, {:open_kernel, unfinished, history != []})

        if cancelled?,
          do: push(%{state | turn: %{state.turn | cancelled: true}}, {:event, "cancel", %{}}),
          else: state
    end
  end

  defp unfinished(state, records) do
    case records |> Enum.reverse() |> Enum.split_while(&(&1["kind"] != "assistant")) do
      {_, []} ->
        {state, []}

      {since, [%{"calls" => calls} | _]} when is_list(calls) ->
        done = for %{"kind" => "tool_result", "id" => id} <- since, into: MapSet.new(), do: id
        started = for %{"kind" => "started", "id" => id} <- since, into: MapSet.new(), do: id
        asked = for %{"kind" => "approval", "id" => id} <- since, into: MapSet.new(), do: id
        outcomes = for %{"kind" => "outcome"} = o <- since, into: %{}, do: {o["id"], o}

        left =
          calls
          |> Enum.uniq_by(& &1["id"])
          |> Enum.reject(&MapSet.member?(done, &1["id"]))

        # The question died with the old process; the call is reported as not run.
        if Enum.any?(left, &MapSet.member?(asked, &1["id"])) do
          _ = state.graph.answer_gate(state.turn.node_id, "reject")
        end

        unfinished =
          Enum.map(left, fn %{"id" => id, "name" => name} ->
            started? = MapSet.member?(started, id)
            call = %{"id" => id, "name" => name, "started" => started?}

            case outcomes do
              %{^id => %{"ok" => ok}} when started? -> Map.put(call, "ok", ok)
              _ -> call
            end
          end)

        contents = Map.new(outcomes, fn {id, o} -> {id, o["content"]} end)
        {%{state | outcomes: contents}, unfinished}

      {_, _} ->
        {state, []}
    end
  end

  # ------------------------------------------------------------------
  # Actions

  defp push(state, action), do: %{state | actions: :queue.in(action, state.actions)}

  defp push_front(state, actions) do
    queue = actions |> Enum.reverse() |> Enum.reduce(state.actions, &:queue.in_r/2)
    %{state | actions: queue}
  end

  defp drain(%{stall: %{waiting: true}} = state), do: state

  defp drain(state) do
    case :queue.out(state.actions) do
      {:empty, _} -> state
      {{:value, action}, rest} -> drain(act(action, %{state | actions: rest}))
    end
  end

  defp act(:maybe_start, %{turn: nil, queue: [_ | _]} = state) do
    n = state.turn_no + 1
    state = %{state | turn: new_turn(state.id, n, nil), turn_no: n, outcomes: %{}}
    push_front(state, [:open_node])
  end

  defp act(:maybe_start, state), do: state

  defp act(:open_node, %{turn: %{n: n}} = state) do
    case state.graph.open_turn(state.id, n, state.title, state.owner) do
      {:ok, node_id} ->
        state = recovered(state)
        state = %{state | turn: %{state.turn | node_id: node_id}, node_id: node_id}

        push_front(state, [
          {:persist, [%{"kind" => "turn_start", "node_id" => node_id}]},
          {:open_kernel, [], false}
        ])

      {:error, reason} ->
        stall(state, :open_node, "graph unavailable: " <> describe(reason))
    end
  end

  defp act({:persist, entries}, state) do
    {stamped, state} = stamp(state, entries)

    case state.journal.append(state.id, stamped) do
      :ok ->
        state |> recovered() |> commit(stamped)

      {:error, reason} ->
        stall(state, {:persist, stamped}, "journal unavailable: " <> describe(reason))
    end
  end

  defp act({:open_kernel, unfinished, resume}, %{turn: %{}} = state) do
    queued = Enum.take(state.queue, @max_queued)
    fields = [:name, :class, :decision, :interruptible, :ends_turn, :required]

    body = %{
      "tools" => Enum.map(state.tools, &Map.take(&1, fields)),
      "max_model_calls" => state.max_model_calls,
      "unfinished" => unfinished,
      "queued" => Enum.map(queued, &Map.take(&1, ["id", "lane", "source"])),
      "resume" => resume
    }

    kernel =
      try do
        Native.turn_new()
      rescue
        _ -> nil
      catch
        _, _ -> nil
      end

    if kernel do
      turn = %{
        state.turn
        | kernel: kernel,
          sent: MapSet.new(queued, & &1["id"]),
          seq: 0
      }

      feed(%{state | turn: turn}, "open", body)
    else
      stall(state, {:open_kernel, unfinished, resume}, "the kernel refused to open: native_unavailable")
    end
  end

  defp act({:input, input_id}, %{turn: %{kernel: kernel, sent: sent}} = state)
       when kernel != nil do
    item = Enum.find(state.queue, &(&1["id"] == input_id))

    if item && not MapSet.member?(sent, input_id) do
      state = %{state | turn: %{state.turn | sent: MapSet.put(sent, input_id)}}
      feed(state, "input", item)
    else
      state
    end
  end

  defp act({:event, type, body}, %{turn: %{kernel: kernel}} = state) when kernel != nil,
    do: feed(state, type, body)

  defp act({:effect, type, body}, %{turn: %{}} = state), do: effect(type, body, state)

  defp act({:launch, calls}, %{turn: %{cancelled: false}} = state),
    do: Enum.reduce(calls, state, &launch/2)

  defp act({:ask, call}, %{turn: %{cancelled: false}} = state) do
    state = %{state | turn: %{state.turn | pending: state.turn.pending ++ [call]}}
    state = gate_next(state)
    notify(state, "approval_requested", call)
    state
  end

  defp act({:close_turn, reason, completed}, %{turn: %{}} = state) do
    state = state |> stop_tasks() |> stop_model_task() |> stop_capacity_hold() |> ungate()
    n = state.turn.n

    if completed do
      entries =
        state.records
        |> Enum.filter(&(&1["turn"] == n and &1["kind"] in @public))
        |> Enum.reverse()

      on_node(state, :land, [entries])
    else
      on_node(state, :hold, [reason])
    end

    announce(state, n, reason, completed)
    state = %{state | turn: nil, last_reason: reason, outcomes: %{}}
    if starts_next?(state, reason), do: push(state, :maybe_start), else: state
  end

  # Left over from a turn that has ended or been cancelled.
  defp act(_stale, state), do: state

  # ------------------------------------------------------------------
  # The kernel

  defp feed(%{turn: turn} = state, type, body) do
    case Frame.encode(turn.seq, type, turn.run_id, body) do
      {:ok, payload} ->
        state = %{state | turn: %{turn | seq: turn.seq + 1}}

        case native_frame(turn.kernel, payload) do
          {:fatal, frames} when is_list(frames) ->
            refused(state, type, {:fatal, frames})

          {:ok, frames} when is_list(frames) ->
            effects = Enum.map(frames, &Frame.decode/1)

            case Enum.find(effects, &match?({"error", _}, &1)) do
              nil ->
                Enum.reduce(effects, state, fn {kind, effect}, acc ->
                  push(acc, {:effect, kind, effect})
                end)

              {"error", %{"reason" => reason}} ->
                refused(state, type, reason)
            end

          _tag ->
            refused(state, type, "kernel_error")
        end

      {:error, :frame_too_large} ->
        refused(state, type, "frame_too_large")
    end
  end

  defp native_frame(kernel, payload) do
    case Native.turn_frame(kernel, payload) do
      {:fatal, frames} -> {:fatal, frames}
      {_tag, frames} -> {:ok, frames}
      other -> other
    end
  rescue
    _ -> {:error, :native_unavailable}
  catch
    _, _ -> {:error, :native_unavailable}
  end

  # A fatal frame ends the turn whatever frame it answered. An ended turn that
  # did not complete starts no other, so this cannot loop.
  defp refused(state, type, {:fatal, _frames}) do
    error = "the kernel fatally refused #{type}"
    state = %{state | turn: %{state.turn | error: error}}
    end_turn(state, "kernel_refused", false)
  end

  defp refused(state, "model.done", reason) do
    error = "the kernel refused the model reply: " <> reason
    state = %{state | turn: %{state.turn | error: error}}
    push(state, {:event, "model.error", %{}})
  end

  defp refused(state, "open", reason) do
    state = %{state | turn: %{state.turn | error: "the kernel refused to open: " <> reason}}
    end_turn(state, "kernel_refused", false)
  end

  # An input that came too late stays queued; a late result has no one to go to.
  defp refused(state, type, reason) do
    Logger.debug("agent #{state.id}: kernel refused #{type}: #{reason}")
    state
  end

  defp end_turn(state, reason, completed) do
    unadmitted = Enum.map(state.queue, & &1["id"])

    effect(
      "turn.end",
      %{"reason" => reason, "completed" => completed, "unadmitted" => unadmitted},
      state
    )
  end

  # ------------------------------------------------------------------
  # Effects

  defp effect("journal.append", %{"n" => n, "rows" => rows}, state) do
    push_front(state, [
      {:persist, Enum.map(rows, &row(&1, state))},
      {:event, "journal.ack", %{"n" => n}}
    ])
  end

  defp effect("model.request", %{"nudge" => nudge}, state) do
    if state.turn.cancelled, do: state, else: ask_model(state, nudge)
  end

  defp effect("tool.execute", %{"calls" => calls}, state) do
    if state.turn.cancelled do
      state
    else
      started = Enum.map(calls, &%{"kind" => "started", "id" => &1["id"]})
      push_front(state, [{:persist, started}, {:launch, calls}])
    end
  end

  defp effect("tool.interrupt", %{"id" => id}, state) do
    case Enum.find(state.turn.tasks, fn {_ref, task} -> task.id == id end) do
      nil ->
        state

      {ref, task} ->
        stop_task(ref, task)
        state = %{state | turn: %{state.turn | tasks: Map.delete(state.turn.tasks, ref)}}
        finish_call(state, id, false, "interrupted: new input arrived")
    end
  end

  defp effect("approval.request", %{"id" => id} = call, state) do
    if state.turn.cancelled do
      state
    else
      push_front(state, [{:persist, [%{"kind" => "approval", "id" => id}]}, {:ask, call}])
    end
  end

  defp effect("event.emit", %{"kind" => kind, "content" => content}, state) do
    notify(state, kind, %{"content" => content})
    state
  end

  defp effect("turn.end", %{"reason" => reason, "completed" => completed} = body, state) do
    entry = %{
      "kind" => "turn_end",
      "reason" => reason,
      "completed" => completed,
      "unadmitted" => body["unadmitted"]
    }

    entry =
      if state.turn.error, do: Map.put(entry, "detail", state.turn.error), else: entry

    push_front(state, [{:persist, [entry]}, {:close_turn, reason, completed}])
  end

  defp effect(type, _body, state) do
    Logger.warning("agent #{state.id}: unexpected effect #{type}")
    state
  end

  defp row(%{"row" => "input", "id" => id, "lane" => lane, "source" => source}, state) do
    item = Enum.find(state.queue, &(&1["id"] == id))

    %{
      "kind" => "input",
      "id" => id,
      "lane" => lane,
      "source" => source,
      "content" => item["content"]
    }
  end

  defp row(%{"row" => "assistant", "calls" => calls}, state),
    do: %{"kind" => "assistant", "text" => state.turn.reply_text, "calls" => calls}

  defp row(%{"row" => "result", "id" => id, "name" => name, "status" => status} = row, state) do
    entry = %{
      "kind" => "tool_result",
      "id" => id,
      "name" => name,
      "status" => status,
      "content" => result_content(status, row["why"], state.outcomes[id])
    }

    if row["why"], do: Map.put(entry, "why", row["why"]), else: entry
  end

  defp row(%{"row" => "note", "reason" => reason}, _state),
    do: %{"kind" => "note", "reason" => reason}

  defp result_content(status, _why, output) when status in ["ok", "failed"] and output != nil,
    do: output

  defp result_content("not_executed", why, _output), do: "not executed: " <> why

  defp result_content("may_have_had_effects", _why, _output),
    do: "cancelled while running; it may have had effects"

  defp result_content("unknown", _why, _output),
    do: "interrupted by a restart; the outcome is unknown"

  defp result_content(status, _why, _output), do: status <> ": the output was not recorded"

  # ------------------------------------------------------------------
  # The model

  defp ask_model(state, nudge) do
    ref = make_ref()

    request = %{
      session_id: state.id,
      turn: state.turn.n,
      messages: state.records |> Enum.reverse() |> Enum.flat_map(&message/1),
      tools: state.tools,
      nudge: nudge
    }

    state = %{state | turn: %{state.turn | model_ref: ref, nudge: nudge}}

    result =
      try do
        state.provider.request(request, self(), ref)
      rescue
        _ -> {:error, :provider_crash}
      catch
        _, _ -> {:error, :provider_crash}
      end

    case result do
      :ok -> state
      {:started, pid} -> %{state | turn: %{state.turn | model_pid: pid}}
      {:error, reason} -> model_failed(%{state | turn: %{state.turn | model_ref: nil}}, reason)
      _other -> model_failed(%{state | turn: %{state.turn | model_ref: nil}}, :provider_crash)
    end
  end

  defp message(%{"kind" => "input", "content" => content}),
    do: [%{role: "user", content: content}]

  defp message(%{"kind" => "assistant"} = entry) do
    calls = entry["calls"] || []
    calls = if is_list(calls), do: Enum.map(calls, &%{id: &1["id"], name: &1["name"], args: &1["args"]}), else: []
    [%{role: "assistant", content: entry["text"], calls: calls}]
  end

  defp message(%{"kind" => "tool_result"} = entry) do
    [
      %{
        role: "tool",
        content: entry["content"],
        call_id: entry["id"],
        name: entry["name"],
        ok: entry["status"] == "ok"
      }
    ]
  end

  defp message(_record), do: []

  # The asynchronous reply is a trust boundary: validate its shape before
  # touching any field, so a malformed reply is a model error, not a crash.
  defp model_replied(state, response) do
    case valid_response(response) do
      {:ok, raw_text, raw_calls, stop, usage} ->
        text = if is_binary(raw_text), do: Frame.cap_input(raw_text), else: ""

        used =
          Enum.reduce(state.records, state.call_ids, fn
            %{"kind" => "assistant", "calls" => earlier}, acc when is_list(earlier) ->
              Enum.reduce(earlier, acc, fn call, acc2 ->
                if is_map(call), do: MapSet.put(acc2, call["id"]), else: acc2
              end)

            _record, acc ->
              acc
          end)

        {calls, used} =
          raw_calls
          |> Enum.with_index(1)
          |> Enum.map_reduce(used, fn {call, at}, used ->
            id = unique_id(Frame.name(response_field(call, :id), "call-#{at}"), state.seq, used)

            {%{
               "id" => id,
               "name" => Frame.name(response_field(call, :name), "unknown"),
               "args" => Frame.cap_args(response_field(call, :args))
             }, MapSet.put(used, id)}
          end)

        # The aggregate reply, not each call, is what the frame limit enforces.
        calls = cap_call_count(calls)
        body = %{"stop" => stop, "calls" => calls}
        body = if text == "", do: body, else: Map.put(body, "text", text)
        body = if is_map(usage), do: Map.put(body, "usage", usage), else: body

        state = %{
          state
          | call_ids: used,
            turn: %{state.turn | reply_text: text, attempt: 0}
        }

        push(state, {:event, "model.done", body})

      :error ->
        model_failed(state, :invalid_model_response)
    end
  end

  defp valid_response(response) when is_map(response) do
    text = response_field(response, :text)
    calls = response_field(response, :calls)
    stop = response_field(response, :stop)

    cond do
      not (is_binary(text) or is_nil(text)) -> :error
      not is_list(calls) -> :error
      not Enum.all?(calls, &valid_call?/1) -> :error
      true -> {:ok, text, calls, if(stop in @stops, do: stop, else: "other"), response_field(response, :usage)}
    end
  end

  defp valid_response(_response), do: :error

  defp valid_call?(call) when is_map(call) do
    name = response_field(call, :name)
    id = response_field(call, :id)
    args = response_field(call, :args)

    (is_binary(name) or is_nil(name)) and (is_binary(id) or is_nil(id)) and
      (is_map(args) or is_nil(args))
  end

  defp valid_call?(_call), do: false

  defp response_field(map, key) when is_map(map) do
    Map.get(map, key, Map.get(map, Atom.to_string(key)))
  end

  defp cap_call_count(calls) do
    {kept, _size} =
      Enum.reduce_while(calls, {[], 0}, fn call, {acc, size} ->
        n = byte_size(Jason.encode!(call))

        if size + n <= @max_calls_bytes,
          do: {:cont, {[call | acc], size + n}},
          else: {:halt, {acc, size}}
      end)

    Enum.reverse(kept)
  end

  defp call_ids(records) do
    for %{"kind" => "assistant", "calls" => calls} <- records,
        is_list(calls),
        call <- calls,
        is_map(call),
        into: MapSet.new(),
        do: call["id"]
  end

  # Call ids are unique in the session: a provider may reuse them on a later
  # reply, and an approval must only ever reach the call it was asked about.
  defp unique_id(id, n, used) do
    if MapSet.member?(used, id) do
      base = Frame.name(binary_part(id, 0, min(byte_size(id), 96)), "call")
      unique_id("#{base}-#{n}", n + 1, used)
    else
      id
    end
  end

  defp model_failed(state, {:capacity, message}) do
    reason = "provider capacity: " <> Frame.cap_input(to_string(message))
    attempt = state.turn.attempt

    # Hold on every capacity failure that follows a resume, not only the
    # first: the retry resumes the node, so a renewed failure must hold
    # it again or graph and session state diverge.
    state =
      if state.turn.capacity_held do
        state
      else
        on_node(state, :hold, [reason])
        notify(state, "held", %{"reason" => reason})
        %{state | turn: %{state.turn | capacity_held: true}}
      end

    n = state.turn.n
    timer = Process.send_after(self(), {:capacity_retry, n}, delay(state, attempt))
    %{state | turn: %{state.turn | capacity_timer: timer, attempt: attempt + 1}}
  end

  defp model_failed(state, reason) do
    message = describe(reason)
    state = %{state | turn: %{state.turn | error: message}}
    push(state, {:event, "model.error", %{"message" => message}})
  end

  defp stop_capacity_hold(%{turn: %{capacity_timer: nil}} = state), do: state

  defp stop_capacity_hold(state) do
    Process.cancel_timer(state.turn.capacity_timer)
    on_node(state, :resume, [])
    %{state | turn: %{state.turn | capacity_timer: nil, capacity_held: false}}
  end

  # ------------------------------------------------------------------
  # Tools

  defp launch(%{"id" => id, "name" => name, "args" => args}, state) do
    context = %{
      session_id: state.id,
      turn: state.turn.n,
      principal: state.owner,
      kind: state.kind,
      depth: state.depth,
      tools: Enum.map(state.tools, & &1.name)
    }

    task =
      Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, Tools, :run, [
        Tools.lookup(state.tools, name),
        args,
        context,
        self()
      ])

    tasks = Map.put(state.turn.tasks, task.ref, %{id: id, pid: task.pid})
    %{state | turn: %{state.turn | tasks: tasks}}
  end

  # The outcome is durable before the kernel hears of it.
  defp finish_call(state, id, ok, content) do
    content = Frame.cap_result(content)

    state
    |> push({:persist, [%{"kind" => "outcome", "id" => id, "ok" => ok, "content" => content}]})
    |> push({:event, "tool.result", %{"id" => id, "ok" => ok, "content" => content}})
  end

  defp stop_task(ref, %{pid: pid}) do
    _ = Task.Supervisor.terminate_child(CosmoHost.Agent.TaskSupervisor, pid)
    Process.demonitor(ref, [:flush])
  end

  defp stop_tasks(state) do
    Enum.each(state.turn.tasks, fn {ref, task} -> stop_task(ref, task) end)
    %{state | turn: %{state.turn | tasks: %{}}}
  end

  # The provider task Muse runs (if any) is not in `tasks`; without this a
  # cancelled turn keeps its in-flight slot and polls until the window ends.
  defp stop_model_task(%{turn: %{model_pid: nil}} = state), do: state

  defp stop_model_task(state) do
    _ = Task.Supervisor.terminate_child(CosmoHost.Agent.TaskSupervisor, state.turn.model_pid)
    %{state | turn: %{state.turn | model_pid: nil}}
  end

  # ------------------------------------------------------------------
  # The turn node

  defp gate_next(%{turn: %{gated: false, pending: [call | _]}} = state) do
    args = call["args"] |> Jason.encode!() |> String.slice(0, 500)
    on_node(state, :gate, ["Allow #{call["name"]} (#{call["id"]})? #{args}"])
    %{state | turn: %{state.turn | gated: true}}
  end

  defp gate_next(state), do: state

  defp ungate(%{turn: %{gated: true}} = state) do
    on_node(state, :answer_gate, ["reject"])
    %{state | turn: %{state.turn | gated: false, pending: []}}
  end

  defp ungate(state), do: %{state | turn: %{state.turn | pending: []}}

  # The journal is the truth of a turn: a graph refusal is logged, not fatal.
  defp on_node(%{turn: %{node_id: node_id}} = state, operation, args) when node_id != nil do
    case apply(state.graph, operation, [node_id | args]) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("agent #{state.id}: #{operation} on #{node_id}: #{describe(reason)}")
    end
  end

  defp on_node(_state, _operation, _args), do: :ok

  defp stall(state, action, reason) do
    attempt =
      case state.stall do
        nil ->
          Logger.warning("agent #{state.id}: held, #{reason}")
          on_node(state, :hold, [reason])
          notify(state, "held", %{"reason" => reason})
          0

        %{attempt: attempt} ->
          attempt + 1
      end

    Process.send_after(self(), :retry, delay(state, attempt))
    state = push_front(state, [action])
    %{state | stall: %{attempt: attempt, waiting: true}}
  end

  defp recovered(%{stall: nil} = state), do: state

  defp recovered(state) do
    on_node(state, :resume, [])
    %{state | stall: nil}
  end

  defp delay(%{backoff: {first, longest}}, attempt),
    do: min(first * Integer.pow(2, min(attempt, 20)), longest)

  # ------------------------------------------------------------------
  # State

  defp new_turn(session_id, n, node_id) do
    %{
      n: n,
      node_id: node_id,
      run_id: "#{session_id}/#{n}",
      kernel: nil,
      seq: 0,
      sent: MapSet.new(),
      model_ref: nil,
      model_pid: nil,
      capacity_held: false,
      reply_text: "",
      nudge: false,
      capacity_timer: nil,
      attempt: 0,
      pending: [],
      gated: false,
      tasks: %{},
      cancelled: false,
      error: nil
    }
  end

  # Recovery for a turn whose turn_end was persisted but whose close_turn
  # never ran: land or hold its node instead of leaving it active.
  defp land_or_hold(state, n, node_id, turn_records, ended) do
    turn_state = %{state | turn: new_turn(state.id, n, node_id)}

    if ended["completed"] do
      entries = Enum.filter(turn_records, &(&1["kind"] in @public))
      on_node(turn_state, :land, [entries])
    else
      on_node(turn_state, :hold, [ended["reason"] || "interrupted"])
    end

    state
  end

  defp stamp(state, entries) do
    Enum.map_reduce(entries, state, fn
      %{"seq" => seq} = entry, acc when is_integer(seq) ->
        {entry, %{acc | seq: max(acc.seq, seq + 1)}}

      entry, acc ->
        stamped = Map.merge(entry, %{"seq" => acc.seq, "at" => now(), "turn" => acc.turn_no})
        {stamped, %{acc | seq: acc.seq + 1}}
    end)
  end

  defp commit(state, entries) do
    Enum.reduce(entries, state, fn %{"kind" => kind} = entry, acc ->
      if kind in @public, do: broadcast(acc, entry)
      apply_entry(%{acc | records: Enum.take([entry | acc.records], @max_records)}, entry)
    end)
  end

  defp apply_entry(state, %{"kind" => "queued"} = entry),
    do: %{state | queue: state.queue ++ [queue_item(entry)]}

  defp apply_entry(state, %{"kind" => "input", "id" => id}),
    do: %{state | queue: Enum.reject(state.queue, &(&1["id"] == id))}

  defp apply_entry(state, %{"kind" => "assistant"}), do: %{state | outcomes: %{}}

  defp apply_entry(state, %{"kind" => "outcome", "id" => id, "content" => content}),
    do: %{state | outcomes: Map.put(state.outcomes, id, content)}

  defp apply_entry(state, _entry), do: state

  defp queue_item(entry), do: Map.take(entry, ["id", "lane", "source", "content"])

  defp status(state) do
    turn = state.turn

    name =
      cond do
        state.stall != nil -> "held"
        turn != nil and turn.capacity_timer != nil -> "held"
        turn != nil and turn.pending != [] -> "awaiting_approval"
        turn != nil -> "running"
        state.queue != [] -> "held"
        true -> "idle"
      end

    %{
      "id" => state.id,
      "title" => state.title,
      "owner" => state.owner,
      "kind" => state.kind,
      "depth" => state.depth,
      "parent" => state.parent,
      "state" => name,
      "turn" => state.turn_no,
      "pending_approvals" =>
        if(turn, do: Enum.map(turn.pending, &Map.take(&1, ["id", "name", "args"])), else: []),
      "last_reason" => state.last_reason,
      "node_id" => state.node_id
    }
  end

  defp notify(state, event, fields) do
    entry = %{
      "seq" => state.seq - 1,
      "at" => now(),
      "turn" => state.turn_no,
      "kind" => "event",
      "event" => event
    }

    broadcast(state, Map.merge(fields, entry))
  end

  defp broadcast(state, entry) do
    Phoenix.PubSub.broadcast(
      CosmoHost.PubSub,
      "agent:" <> state.id,
      {:agent_event, state.id, entry}
    )
  end

  # Every ended turn, for the processes that act between turns.
  defp announce(state, turn, reason, completed) do
    summary = %{
      "turn" => turn,
      "reason" => reason,
      "completed" => completed,
      "kind" => state.kind,
      "depth" => state.depth,
      "parent" => state.parent
    }

    Phoenix.PubSub.broadcast(CosmoHost.PubSub, "agent:turns", {:agent_turn, state.id, summary})
  end

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())

  defp describe(reason), do: inspect(reason, limit: 20, printable_limit: 500)
end
