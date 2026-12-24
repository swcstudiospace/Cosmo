defmodule CosmoHost.Agent.Session do
  @moduledoc """
  One agent session. The proved turn kernel decides; this process carries its
  effects out, in order, and feeds back what happened.

  Work is a FIFO of actions, drained after each message. An action that cannot
  be made durable stays at the head, the turn node is held, and a timer tries it
  again; nothing is acknowledged to the kernel before it is in the journal.

  The journal holds the transcript entries and, beside them, the records a
  restart needs: `session`, `queued`, `turn_start`, `started`, `approval` and
  `outcome`, and the `summary` records of compaction.
  """

  use GenServer, restart: :temporary

  alias CosmoHost.Agent.{Compaction, Frame, Tools}
  alias CosmoHost.Native

  require Logger

  @default_max_model_calls 32
  # The kernel's queue and list limit.
  @max_queued 256
  @public ["input", "assistant", "tool_result", "note", "turn_end", "event"]
  @history ["input", "assistant", "tool_result", "note"]
  @stops ["end", "tool_use", "length", "other"]
  @compaction_window_ms 35 * 60 * 1_000
  # A session with nothing to do stops; any call revives it from its journal.
  @idle_stop_ms 10 * 60 * 1_000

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
    Process.send_after(self(), :idle_check, idle_stop_ms())

    case Keyword.fetch!(opts, :journal).load(id) do
      {:ok, records} ->
        case register(new_state(id, opts, records), records, opts[:new]) do
          {:ok, state} -> {:ok, state, {:continue, :recover}}
          {:error, reason} -> {:stop, reason}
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
    {:reply, {:error, :queue_full}, state}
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

  def handle_call({:answer_approval, call_id, approved}, _from, state) do
    pending = if state.turn, do: state.turn.pending, else: []

    case Enum.split_with(pending, &(&1["id"] == call_id)) do
      {[], _} ->
        {:reply, {:error, :unknown_call}, state}

      {_answered, rest} ->
        decision = if approved, do: "approve", else: "reject"
        on_node(state, :answer_gate, [decision])

        state =
          %{state | turn: %{state.turn | pending: rest, gated: false}}
          |> gate_next()
          |> push({:event, "approval.answer", %{"id" => call_id, "approved" => approved}})

        {:reply, :ok, state, {:continue, :drain}}
    end
  end

  def handle_call(:cancel, _from, %{turn: nil} = state),
    do: {:reply, {:error, :not_running}, state}

  def handle_call(:cancel, _from, state) do
    state = state |> stop_tasks() |> stop_capacity_hold() |> ungate()
    turn = %{state.turn | cancelled: true, model_ref: nil}
    state = push(%{state | turn: turn}, {:event, "cancel", %{}})
    {:reply, :ok, state, {:continue, :drain}}
  end

  def handle_call(:status, _from, state), do: {:reply, {:ok, status(state)}, state}

  def handle_call(:transcript, _from, state) do
    entries = state.records |> Enum.reverse() |> Enum.filter(&(&1["kind"] in @public))
    {:reply, {:ok, entries}, state}
  end

  @impl true
  def handle_info({:agent_model, ref, result}, %{turn: %{model_ref: ref}} = state)
      when is_reference(ref) do
    state = %{state | turn: %{state.turn | model_ref: nil}}

    state =
      case result do
        {:ok, response} -> model_replied(state, response)
        {:error, reason} -> model_failed(state, reason)
      end

    {:noreply, drain(state)}
  end

  def handle_info({:agent_model, ref, result}, %{compaction: %{ref: ref} = compaction} = state) do
    Process.cancel_timer(compaction.timer)
    {:noreply, compacted(%{state | compaction: nil}, compaction.plan, result)}
  end

  def handle_info({:compaction_timeout, ref}, %{compaction: %{ref: ref} = compaction} = state),
    do: {:noreply, %{state | compaction: nil, compact_floor: grown(compaction.plan)}}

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
    state = %{state | turn: %{state.turn | capacity_timer: nil}}
    on_node(state, :resume, [])
    {:noreply, state |> ask_model(state.turn.nudge) |> drain()}
  end

  def handle_info(:idle_check, state) do
    idle_ms = idle_stop_ms()

    if idle?(state) and monotonic() - state.active_at >= idle_ms do
      {:stop, :normal, state}
    else
      Process.send_after(self(), :idle_check, idle_ms)
      {:noreply, state}
    end
  end

  def handle_info(_stale, state), do: {:noreply, state}

  defp idle?(state) do
    state.turn == nil and state.queue == [] and state.stall == nil and
      state.compaction == nil and :queue.is_empty(state.actions)
  end

  defp idle_stop_ms, do: Application.get_env(:cosmo_host, :agent_idle_stop_ms, @idle_stop_ms)

  defp monotonic, do: System.monotonic_time(:millisecond)

  # ------------------------------------------------------------------
  # Stopped sessions

  @doc "The status of a stopped session, read from its journal (oldest first)."
  @spec summary(String.t(), [map()]) :: map()
  def summary(id, records) do
    session = Enum.find(records, %{}, &(&1["kind"] == "session"))
    started = records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last()
    ended = records |> Enum.filter(&(&1["kind"] == "turn_end")) |> List.last()

    %{
      "id" => id,
      "title" => session["title"] || "session " <> id,
      "owner" => session["owner"] || "operator",
      "kind" => session["kind_of"] || "primary",
      "depth" => session["depth"] || 0,
      "parent" => session["parent"],
      "state" => if(CosmoHost.Agent.Reviver.unfinished?(records), do: "held", else: "idle"),
      "turn" => (started && started["turn"]) || 0,
      "pending_approvals" => [],
      "last_reason" => ended && ended["reason"],
      "node_id" => started && started["node_id"]
    }
  end

  # ------------------------------------------------------------------
  # Start and restart

  defp new_state(id, opts, records) do
    stored = Enum.find(records, %{}, &(&1["kind"] == "session"))

    %{
      id: id,
      title: stored["title"] || opts[:title] || "session " <> id,
      owner: stored["owner"] || opts[:owner] || "operator",
      kind: stored["kind_of"] || opts[:kind] || "primary",
      depth: stored["depth"] || opts[:depth] || 0,
      parent: stored["parent"] || opts[:parent],
      max_model_calls:
        stored["max_model_calls"] || opts[:max_model_calls] || @default_max_model_calls,
      provider: Keyword.fetch!(opts, :provider),
      tools: Keyword.fetch!(opts, :tools),
      journal: Keyword.fetch!(opts, :journal),
      graph: Keyword.fetch!(opts, :graph),
      backoff:
        opts[:backoff_ms] ||
          Application.get_env(:cosmo_host, :agent_backoff_ms, {500, 30_000}),
      records: Enum.reverse(records),
      seq: Enum.reduce(records, 0, &max(&1["seq"], &2)) + 1,
      queue: [],
      outcomes: %{},
      turn: nil,
      turn_no: 0,
      node_id: nil,
      last_reason: nil,
      actions: :queue.new(),
      stall: nil,
      compaction: nil,
      compact_floor: 0,
      active_at: monotonic()
    }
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
      "tools" => Enum.map(state.tools, & &1.name)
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
            newer? = Enum.any?(queued, &(&1["seq"] > ended["seq"]))
            if ended["completed"] or newer?, do: push(state, :maybe_start), else: state
        end
    end
  end

  # The last turn has no end: a new kernel is told what was left without a result.
  defp resume_turn(state, records) do
    # Refused when the node is already active, which is what is wanted.
    _ = state.graph.resume(state.turn.node_id)
    history = Enum.filter(records, &(&1["kind"] in @history))

    case List.last(history) do
      # The kernel had decided to end: the note is its last word.
      %{"kind" => "note", "reason" => reason} ->
        end_turn(state, reason, reason == "text_response")

      nil when state.queue == [] ->
        end_turn(state, "interrupted", false)

      _ ->
        {state, unfinished} = unfinished(state, records)
        push(state, {:open_kernel, unfinished, history != []})
    end
  end

  defp unfinished(state, records) do
    case records |> Enum.reverse() |> Enum.split_while(&(&1["kind"] != "assistant")) do
      {_, []} ->
        {state, []}

      {since, [%{"calls" => calls} | _]} ->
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
      {:empty, _} -> %{state | active_at: monotonic()}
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

    turn = %{state.turn | kernel: Native.turn_new(), sent: MapSet.new(queued, & &1["id"])}
    feed(%{state | turn: turn}, "open", body)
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
    state = state |> stop_tasks() |> stop_capacity_hold() |> ungate()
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
    state = compact(%{state | turn: nil, last_reason: reason, outcomes: %{}})
    if completed, do: push(state, :maybe_start), else: state
  end

  # Left over from a turn that has ended or been cancelled.
  defp act(_stale, state), do: state

  # ------------------------------------------------------------------
  # The kernel

  defp feed(%{turn: turn} = state, type, body) do
    case Frame.encode(turn.seq, type, turn.run_id, body) do
      {:ok, payload} ->
        {_tag, frames} = Native.turn_frame(turn.kernel, payload)
        effects = Enum.map(frames, &Frame.decode/1)
        state = %{state | turn: %{turn | seq: turn.seq + 1}}

        case Enum.find(effects, &match?({"error", _}, &1)) do
          nil ->
            Enum.reduce(effects, state, fn {kind, effect}, acc ->
              push(acc, {:effect, kind, effect})
            end)

          {"error", %{"reason" => reason}} ->
            refused(state, type, reason)
        end

      {:error, :frame_too_large} ->
        refused(state, type, "frame_too_large")
    end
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
      messages: state.records |> Enum.reverse() |> Compaction.messages(),
      tools: state.tools,
      nudge: nudge
    }

    state = %{state | turn: %{state.turn | model_ref: ref, nudge: nudge}}

    case state.provider.request(request, self(), ref) do
      :ok -> state
      {:error, reason} -> model_failed(%{state | turn: %{state.turn | model_ref: nil}}, reason)
    end
  end

  # One request, beside the turns: the next one does not wait for it, and the
  # summary covers only the records up to its `through`.
  defp compact(%{compaction: nil} = state) do
    records = Enum.reverse(state.records)

    case Compaction.plan(records, Compaction.threshold(), state.compact_floor) do
      nil ->
        state

      plan ->
        ref = make_ref()

        request = %{
          session_id: state.id,
          turn: state.turn_no,
          messages: [%{role: "user", content: plan.prompt}],
          tools: [],
          nudge: false
        }

        case state.provider.request(request, self(), ref) do
          :ok ->
            timer =
              Process.send_after(self(), {:compaction_timeout, ref}, @compaction_window_ms)

            %{state | compaction: %{ref: ref, plan: plan, timer: timer}}

          {:error, reason} ->
            Logger.debug("agent #{state.id}: not compacted: #{describe(reason)}")
            state
        end
    end
  end

  defp compact(state), do: state

  # A lost summary costs nothing but the next attempt; it never holds the session.
  defp compacted(state, plan, {:ok, %{text: text}}) when is_binary(text) and text != "" do
    {stamped, next} = stamp(state, [Compaction.record(plan, text)])

    case state.journal.append(state.id, stamped) do
      :ok ->
        commit(%{next | compact_floor: 0}, stamped)

      {:error, reason} ->
        Logger.warning("agent #{state.id}: summary not stored: #{describe(reason)}")
        state
    end
  end

  # Capacity is "try later"; anything else waits until the transcript has grown.
  defp compacted(state, _plan, {:error, {:capacity, _}}), do: state
  defp compacted(state, plan, _result), do: %{state | compact_floor: grown(plan)}

  defp grown(plan), do: plan.bytes + div(Compaction.threshold(), 4)

  defp model_replied(state, response) do
    text = if is_binary(response.text), do: Frame.cap_input(response.text), else: ""

    calls =
      response.calls
      |> Enum.with_index(1)
      |> Enum.map(fn {call, at} ->
        %{
          "id" => Frame.name(call.id, "call-#{at}"),
          "name" => Frame.name(call.name, "unknown"),
          "args" => call.args
        }
      end)

    stop = if response.stop in @stops, do: response.stop, else: "other"
    body = %{"stop" => stop, "calls" => calls}
    body = if text == "", do: body, else: Map.put(body, "text", text)

    body =
      case Map.get(response, :usage) do
        usage when is_map(usage) -> Map.put(body, "usage", usage)
        _ -> body
      end

    state = %{state | turn: %{state.turn | reply_text: text, attempt: 0}}
    push(state, {:event, "model.done", body})
  end

  defp model_failed(state, {:capacity, message}) do
    reason = "provider capacity: " <> Frame.cap_input(to_string(message))
    attempt = state.turn.attempt

    if attempt == 0 do
      on_node(state, :hold, [reason])
      notify(state, "held", %{"reason" => reason})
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
    %{state | turn: %{state.turn | capacity_timer: nil}}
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
      tools: state.tools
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

  defp stamp(state, entries) do
    Enum.map_reduce(entries, state, fn
      %{"seq" => _} = entry, acc ->
        {entry, acc}

      entry, acc ->
        stamped = Map.merge(entry, %{"seq" => acc.seq, "at" => now(), "turn" => acc.turn_no})
        {stamped, %{acc | seq: acc.seq + 1}}
    end)
  end

  defp commit(state, entries) do
    Enum.reduce(entries, state, fn %{"kind" => kind} = entry, acc ->
      if kind in @public, do: broadcast(acc, entry)
      apply_entry(%{acc | records: [entry | acc.records]}, entry)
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
