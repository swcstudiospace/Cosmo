defmodule CosmoHost.Agent.Session do
  @moduledoc """
  One agent session. The proved turn kernel decides; this process carries its
  effects out, in order, and feeds back what happened.

  Work is a FIFO of actions, drained after each message. An action that cannot
  be made durable stays at the head, the turn node is held, and a timer tries it
  again; nothing is acknowledged to the kernel before it is in the journal.

  The journal holds the transcript entries and, beside them, the records a
  restart needs: `session`, `queued` (with its entry `version`), `prepared`,
  `input_updated`, `input_reordered`, `input_promoted`, `requeued`, `turn_start`,
  `started`, `approval`, `approval_answer`, `outcome`, `mode`, `plan`, `question`,
  `answer`, `usage`, `dispatch` (the model request in flight) and
  `dispatch_failed`, `link`, `job_start` and `job_end`, `halted`, `resumed`,
  `delegation_receipt`, `delegation_continuation`, `checkpoint`,
  `checkpoint_undo` and `checkpoint_pruned`, `withdrawn`, `inbox` and
  `inbox_ack`, `provider` (the one switched to), `quota_park` and
  `quota_resume`, `effect_fence` and `effect_fence_clear`, and the `summary`
  records of compaction. A `memory_snapshot` record freezes the notes a session
  renders.

  Every call is checked by `CosmoHost.Agent.Verifier` before it runs and before
  its result is journalled; the verdict is kept as the outcome's `verify`.

  The core decides Allow, Ask or Deny from the declarations, which carry the
  operator's rules (`CosmoHost.Agent.Policy.Rules`), and from the mode. A call
  still waiting for approval when the process stops is asked about again, under
  the same id, by the process that takes the turn up.

  The kernel's hook points are answered by the guards of
  `CosmoHost.Agent.Hooks`. Operator input with magic words is held while
  `CosmoHost.Agent.Preparation` plans it, beside the turns.
  """

  use GenServer, restart: :temporary

  alias CosmoHost.Agent.{
    Admission,
    BlobStore,
    Compaction,
    CompactionSupervision,
    Journal,
    DelegationReceipts,
    Effort,
    Frame,
    Guards,
    Hooks,
    Inbox,
    InputQueue,
    Memory,
    Preparation,
    Provider,
    RefineGate,
    SessionRescue,
    Spill,
    ToolResult,
    Tools,
    Words
  }

  alias CosmoHost.Agent.{
    ChildPool,
    Core,
    Drain,
    EffectFence,
    GateRunner,
    Guardian,
    Policy,
    Redact,
    Scheduler,
    SecretVault,
    Shown,
    ToolPlanner,
    Verifier,
    Warden,
    Workspace,
    Workspaces
  }

  alias CosmoHost.Agent.Provider.{Failure, ModelRules, Prompt, Retry, Slots, Usage}

  require Logger

  @default_max_model_calls 32
  @default_child_pool_size 2
  @default_child_pool_ttl_ms 60_000
  # The kernel's queue and list limit.
  @max_queued 256
  @max_questions 50
  @public ["input", "assistant", "tool_result", "note", "turn_end", "event"]
  # Built-in stop gates evaluated after the configured stop hooks.
  @builtin_stop_gates [Guards.OwedJobs, Guards.OwedSubagents]
  @default_max_stop_nudges 3
  @history ["input", "assistant", "tool_result", "note"]
  @stops ["end", "tool_use", "length", "other"]
  @compaction_window_ms 35 * 60 * 1_000
  # A session with nothing to do stops; any call revives it from its journal.
  @idle_stop_ms 10 * 60 * 1_000
  @outage_max_ms 30 * 60 * 1_000
  # Capacity refusals are waited out for longer than an outage, but not for ever.
  @capacity_max_ms 2 * 60 * 60 * 1_000
  # Above the providers' 30 minute window: a request still unanswered is dead.
  @model_deadline_ms 35 * 60 * 1_000
  # What the preparation task gets past its own bound to hand back a partial plan.
  @prepare_margin_ms 5_000
  # How often one turn takes up a new core for one that ended under it.
  @max_core_losses 3
  # Unreadable model replies asked again in a row before the turn fails.
  @max_reasks 2
  # Compaction recoveries (overflow, empty reply, refusal) in one turn.
  @max_recoveries 2
  # A turn that ended with one of these starts nothing that waited through it.
  @holding_reasons ["kernel_refused", "kernel_lost", "provider_failed"]
  # The tools that are held to the lines the model was shown.
  @edit_tools ["workspace_edit", "workspace_write"]
  @budget_keys [:max_turn_tokens, :max_session_tokens, :max_turn_ms]
  @efforts %{"low" => :low, "medium" => :medium, "high" => :high}
  @no_tokens %{
    "input" => 0,
    "output" => 0,
    "cache_read_tokens" => 0,
    "cache_write_tokens" => 0,
    "reasoning_tokens" => 0,
    "cost_usd" => 0
  }
  @quota_tag "quota_park"
  @quota_default_ms 5 * 60 * 1_000
  @quota_max_ms 7 * 24 * 60 * 60 * 1_000
  @retry_max_attempts 5
  # Records that change what status shows without being part of the transcript.
  @announced ["mode", "plan", "question", "answer", "link", "halted", "resumed", "provider"]
  @max_links 10
  @writes_refused_while_stalled [
    :set_mode,
    :write_plan,
    :ask_question,
    :answer_question,
    :add_link,
    :retry_turn,
    :set_provider,
    :withdraw,
    :withdraw_input,
    :update_input,
    :reorder_input,
    :promote_input,
    :approve_fence,
    :clear_fence,
    :inbox_notice,
    :inbox_flush,
    :halt,
    :resume,
    :job_started,
    :job_ended,
    :reconcile_jobs,
    :quota_wake
  ]

  @spec start_link({String.t(), keyword()}) :: GenServer.on_start()
  def start_link({session_id, opts}) do
    name = {:via, Registry, {CosmoHost.Agent.Registry, session_id}}
    GenServer.start_link(__MODULE__, {session_id, opts}, name: name)
  end

  # ------------------------------------------------------------------
  # Callbacks

  # No I/O here: the supervisor starts one session at a time, and a slow journal
  # must hold up only its own session. `:ready` in the options is told how the
  # load went.
  @impl true
  def init({id, opts}), do: {:ok, {:loading, id, opts}, {:continue, :load}}

  @impl true
  def handle_continue(:load, {:loading, id, opts} = loading) do
    CosmoHost.Agent.Reviver.watch(id, opts)
    CosmoHost.Agent.Jobs.watch(id)
    _ = Phoenix.PubSub.subscribe(CosmoHost.PubSub, "agent:turns")
    Process.send_after(self(), :idle_check, idle_stop_ms())

    case load(id, opts) do
      {:ok, state} ->
        report(opts[:ready], :ok)
        {:noreply, state, {:continue, :recover}}

      {:error, reason} = error ->
        report(opts[:ready], error)
        reason = if reason == :gave_up, do: {:shutdown, reason}, else: reason
        {:stop, reason, loading}
    end
  end

  def handle_continue(:recover, state),
    do: {:noreply, state |> recover() |> reconcile_jobs() |> drain()}

  def handle_continue(:drain, state), do: {:noreply, drain(state)}

  @impl true
  def handle_call(:ready, _from, state), do: {:reply, :ok, state}

  # For `Drain`.
  def handle_call(:busy_tools, _from, state),
    do: {:reply, state.turn != nil and state.turn.tasks != %{}, state}

  # While a stamped persist is stalled, allocating seqs for new entries
  # would let them collide with the held ones when the stall retries.
  def handle_call(message, _from, %{stall: %{}} = state)
      when is_tuple(message) and elem(message, 0) in @writes_refused_while_stalled do
    {:reply, {:error, :journal_unavailable}, state}
  end

  def handle_call({:submit, content, lane, source, key, original, effort}, _from, state) do
    cond do
      # A repeat of an input already recorded is answered even when a new one
      # would be refused.
      id = key && keyed_input(state.records, key) ->
        {:reply, {:ok, id}, state}

      length(state.queue) >= @max_queued ->
        # With no turn running the queue would never drain: start one.
        state = if state.turn, do: state, else: push(state, :maybe_start)
        {:reply, {:error, :queue_full}, state, {:continue, :drain}}

      state.stall != nil ->
        {:reply, {:error, :journal_unavailable}, state}

      true ->
        input_id = new_id("in-")
        entry = queued(input_id, lane, source, content)
        entry = if key, do: Map.put(entry, "key", key), else: entry
        entry = if effort, do: Map.put(entry, "effort", effort), else: entry

        entry =
          if original,
            do: Map.put(entry, "original", Frame.cap_input(original)),
            else: entry

        entry =
          if source == "operator" and state.preparation.needed?(original || content),
            do: Map.put(entry, "prepare", true),
            else: entry

        case record(state, [entry], divert?: true) do
          {:ok, state} ->
            {:reply, {:ok, input_id}, submitted(state, input_id), {:continue, :drain}}

          # The caller may send it again: an outage, not a fault of the input.
          {_error, state} ->
            {:reply, {:error, :journal_unavailable}, state}
        end
    end
  end

  def handle_call({:add_link, link}, _from, state) do
    key = CosmoHost.Agent.link_key(link)

    cond do
      Enum.any?(state.links, &(CosmoHost.Agent.link_key(&1) == key)) -> {:reply, :ok, state}
      length(state.links) >= @max_links -> {:reply, {:error, :too_many_links}, state}
      true -> reply_recorded(state, %{"kind" => "link", "link" => link})
    end
  end

  def handle_call({:job_started, id, command}, _from, state) do
    # A fast job's end may be recorded before its start.
    if job_recorded?(state, id, ["job_start", "job_end"]) do
      {:reply, :ok, state}
    else
      case record(state, [%{"kind" => "job_start", "id" => id, "command" => command}]) do
        {:ok, state} -> {:reply, :ok, state}
        {error, state} -> {:reply, error, state}
      end
    end
  end

  def handle_call({:job_ended, id, content}, _from, state) do
    cond do
      job_recorded?(state, id, ["job_end"]) ->
        # A retry after the notice was journalled delivers what is still pending.
        if content == nil,
          do: {:reply, :ok, state},
          else: reply_delivered(state)

      content != nil and length(state.queue) >= @max_queued ->
        state = if state.turn, do: state, else: push(state, :maybe_start)
        {:reply, {:error, :queue_full}, state, {:continue, :drain}}

      true ->
        case end_job(state, id, content) do
          {:ok, state} -> {:reply, :ok, state, {:continue, :drain}}
          {:error, reason, state} -> {:reply, {:error, reason}, state}
        end
    end
  end

  def handle_call({:reconcile_jobs}, _from, state),
    do: {:reply, :ok, reconcile_jobs(state), {:continue, :drain}}

  def handle_call(:compact, _from, state) do
    cond do
      state.halted ->
        {:reply, {:error, :halted}, state}

      state.stall != nil ->
        {:reply, {:error, :journal_unavailable}, state}

      state.compaction != nil ->
        {:reply, {:error, :busy}, state}

      true ->
        state = compact(state, :requested)

        if state.compaction != nil,
          do: {:reply, :ok, state, {:continue, :drain}},
          else: {:reply, {:error, :nothing_to_compact}, state}
    end
  end

  def handle_call({:retry_turn}, _from, state) do
    cond do
      state.halted ->
        {:reply, {:error, :halted}, state}

      state.turn != nil ->
        {:reply, {:error, :busy}, state}

      state.queue != [] ->
        state = state |> push(:maybe_start) |> push(:prepare)
        {:reply, {:ok, %{"input_id" => nil}}, state, {:continue, :drain}}

      true ->
        retry_ended(state)
    end
  end

  def handle_call({:set_provider, name, module}, _from, state) do
    case reply_recorded(state, %{"kind" => "provider", "provider" => name}) do
      {:reply, :ok, state} ->
        {:reply, :ok, moved(%{state | provider: module}), {:continue, :drain}}

      refused ->
        refused
    end
  end

  def handle_call({:withdraw, id}, _from, state) do
    if Enum.any?(state.queue, &(&1["id"] == id)),
      do: withdraw(state, id),
      else: {:reply, {:error, :not_queued}, state}
  end

  def handle_call({:withdraw_input, id, version}, _from, state),
    do: withdraw(state, id, version)

  def handle_call({:update_input, id, version, changes}, _from, state),
    do: update_input(state, id, version, changes)

  def handle_call({:reorder_input, id, version, position}, _from, state),
    do: reorder_input(state, id, version, position, false)

  def handle_call({:promote_input, id, version}, _from, state),
    do: reorder_input(state, id, version, 0, true)

  def handle_call({:inbox_notice, notice}, _from, state),
    do: inbox_notice_call(state, notice)

  def handle_call({:inbox_flush}, _from, state), do: inbox_flush_call(state)

  def handle_call(:inbox, _from, state), do: {:reply, {:ok, state.inbox}, state}

  def handle_call({:halt, drop?}, _from, state) do
    running? = state.turn != nil and not state.turn.cancelled
    dropped = if drop?, do: Enum.map(state.queue, & &1["id"]), else: []

    requeue =
      if running? and not drop?,
        do: requeue_record(state),
        else: []

    entries =
      if(state.halted, do: [], else: [%{"kind" => "halted"}]) ++
        if(running?, do: [%{"kind" => "cancel"}], else: []) ++
        requeue ++
        Enum.map(dropped, &%{"kind" => "withdrawn", "id" => &1})

    recorded = if entries == [], do: {:ok, state}, else: record(state, entries)

    case recorded do
      {:ok, state} ->
        notify(state, "halted", %{})
        # A plan in the making asks the model too: it is made again on resume.
        state = drop_prep(state, List.wrap(state.prep && state.prep.id))
        state = if running?, do: cancel_turn(state), else: state
        {:reply, :ok, state, {:continue, :drain}}

      {error, state} ->
        {:reply, error, state}
    end
  end

  def handle_call({:resume}, _from, %{halted: false} = state), do: {:reply, :ok, state}

  def handle_call({:resume}, _from, state) do
    case reply_recorded(state, %{"kind" => "resumed"}) do
      {:reply, :ok, state} ->
        {:reply, :ok, state |> push(:maybe_start) |> push(:prepare), {:continue, :drain}}

      refused ->
        refused
    end
  end

  def handle_call({:set_mode, mode}, _from, state) do
    case reply_recorded(state, %{"kind" => "mode", "mode" => mode}) do
      {:reply, :ok, state} -> {:reply, :ok, send_mode(state), {:continue, :drain}}
      refused -> refused
    end
  end

  def handle_call({:write_plan, items}, _from, state),
    do: reply_recorded(state, %{"kind" => "plan", "items" => items})

  def handle_call({:ask_question, _question, _choices}, _from, %{questions: open} = state)
      when length(open) >= @max_questions,
      do: {:reply, {:error, :too_many_questions}, state}

  def handle_call({:ask_question, question, choices}, _from, state) do
    id = new_id("q-")
    entry = %{"kind" => "question", "id" => id, "question" => question, "choices" => choices}

    case record(state, [entry]) do
      {:ok, state} ->
        emit(state.id, :question, id)
        {:reply, {:ok, id}, state}

      {error, state} ->
        {:reply, error, state}
    end
  end

  def handle_call({:answer_question, _id, _answer}, _from, %{queue: queue} = state)
      when length(queue) >= @max_queued,
      do: {:reply, {:error, :queue_full}, state}

  def handle_call({:answer_question, id, answer}, _from, state) do
    case Enum.find(state.questions, &(&1["id"] == id)) do
      nil ->
        {:reply, {:error, :unknown_question}, state}

      %{"question" => question} ->
        input_id = new_id("in-")
        # The question is the model's text: encoded, it cannot pass for the operator's.
        content =
          "Answer to a question the model asked (quoted model text): " <>
            Words.fence(Jason.encode!(question)) <> "\nThe operator's answer: " <> answer

        # Only the operator's words are classified and planned.
        input =
          input_id
          |> queued("follow_up", "operator", content)
          |> Map.put("original", Frame.cap_input(answer))

        input =
          if state.preparation.needed?(answer),
            do: Map.put(input, "prepare", true),
            else: input

        case record(state, [%{"kind" => "answer", "id" => id, "answer" => answer}, input]) do
          {:ok, state} ->
            {:reply, {:ok, input_id}, submitted(state, input_id), {:continue, :drain}}

          {error, state} ->
            {:reply, error, state}
        end
    end
  end

  def handle_call({:answer_approval, _call_id, _approved}, _from, %{turn: nil} = state) do
    {:reply, {:error, :unknown_call}, state}
  end

  def handle_call({:answer_approval, call_id, approved}, _from, state) do
    pending = if state.turn, do: state.turn.pending, else: []

    # The graph has a single gate, for the head pending call: answering any
    # other call would consume the head's gate and diverge from the kernel.
    # While draining the approved call would not start: it stays pending and is
    # asked again after the restart.
    case {draining?(state), pending} do
      {true, [%{"id" => ^call_id} | _]} ->
        {:reply, {:error, :unavailable}, state}

      {false, [%{"id" => ^call_id} = call | rest]} ->
        decision = if approved, do: "approve", else: "reject"
        on_node(state, :answer_gate, [decision])
        answered = %{"kind" => "approval_answer", "id" => call_id, "approved" => approved}
        state = %{state | turn: %{state.turn | pending: rest, gated: false}}

        state =
          if approved do
            state
            |> reset_denials()
            |> gate_next()
            |> push({:persist, [answered]})
            |> answer_kernel(call, true)
          else
            state =
              state
              |> gate_next()
              |> push({:persist, [answered]})
              |> answer_kernel(call, false)

            case count_denial(state, call_id) do
              {:cont, state} -> state
              {:trip, state} -> hard_stop(state, "the operator rejected it")
            end
          end

        {:reply, :ok, state, {:continue, :drain}}

      _other ->
        {:reply, {:error, :unknown_call}, state}
    end
  end

  # No turn yet: the input being planned is what is cancelled.
  def handle_call(:cancel, _from, %{turn: nil, prep: %{id: id}} = state) do
    if state.stall,
      do: {:reply, {:error, :journal_unavailable}, state},
      else: withdraw(state, id)
  end

  def handle_call(:cancel, _from, %{turn: nil} = state),
    do: {:reply, {:error, :not_running}, state}

  def handle_call(:cancel, _from, state) do
    # Journalled before it is acknowledged, so a restart cannot resume the turn.
    entries = [%{"kind" => "cancel"} | requeue_record(state)]

    {reply, state} =
      case record(state, entries) do
        {:ok, state} -> {:ok, state}
        {{:error, reason}, state} -> {{:error, {:cancel_not_recorded, reason}}, state}
      end

    {:reply, reply, cancel_turn(state), {:continue, :drain}}
  end

  def handle_call({:quota_wake, _id, _instant}, _from, %{turn: %{quota_parked: parked}} = state)
      when is_map(parked) do
    if state.halted or state.turn.cancelled do
      {:reply, :ok, state}
    else
      case resume_quota(state) do
        {:ok, state} -> {:reply, :ok, state, {:continue, :drain}}
        {:error, reason} -> {:reply, {:error, reason}, state}
      end
    end
  end

  def handle_call({:quota_wake, _id, _instant}, _from, state), do: {:reply, :ok, state}

  def handle_call({:approve_fence, digest}, _from, state),
    do: approve_fence_call(state, digest, "approval")

  def handle_call({:clear_fence, digest}, _from, state),
    do: approve_fence_call(state, digest, "approval")

  def handle_call(:status, _from, state), do: {:reply, {:ok, status(state)}, state}

  def handle_call(:transcript, _from, state),
    do: {:reply, {:ok, state.records |> Enum.reverse() |> public()}, state}

  def handle_call({:transcript, opts}, _from, state) do
    branch = Keyword.get(opts, :branch) || state.branch

    entries =
      state.records
      |> Enum.reverse()
      |> Journal.records_on(branch)
      |> public()
      |> Journal.window(opts)

    {:reply, {:ok, entries}, state}
  end

  def handle_call(:branches, _from, state),
    do: {:reply, branch_list(state.records), state}

  def handle_call({:create_branch, branch, opts}, _from, state) do
    case branch_entry(state.records, branch, opts, state.branch) do
      {:ok, entry} ->
        case record(state, [entry]) do
          {:ok, state} ->
            {:reply,
             {:ok,
              %{
                "branch" => entry["branch"],
                "parent" => entry["parent"],
                "from_seq" => entry["from_seq"]
              }}, state}

          {error, state} ->
            {:reply, error, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:rewind, to_seq, opts}, _from, state) do
    branch = Keyword.get(opts, :branch) || state.branch
    records = Enum.reverse(state.records)
    visible = Journal.records_on(records, branch)

    cond do
      not is_integer(to_seq) or to_seq < 0 ->
        {:reply, {:error, :invalid_seq}, state}

      not Journal.branch_id?(branch) ->
        {:reply, {:error, :invalid_branch}, state}

      not Enum.any?(Journal.branch_defs(records), &(&1["branch"] == branch)) ->
        {:reply, {:error, :unknown_branch}, state}

      to_seq > 0 and not Enum.any?(visible, &(&1["seq"] == to_seq)) ->
        {:reply, {:error, :unknown_seq}, state}

      true ->
        entry = %{"kind" => "rewind", "branch" => branch, "to_seq" => to_seq}

        case record(state, [entry]) do
          {:ok, state} -> {:reply, {:ok, entry}, state}
          {error, state} -> {:reply, error, state}
        end
    end
  end

  @impl true
  def handle_info({ref, {content, note}}, %{prep: %{ref: ref} = prep} = state) do
    Process.demonitor(ref, [:flush])
    Process.cancel_timer(prep.timer)
    {:noreply, state |> prepared(content, note) |> drain()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{prep: %{ref: ref} = prep} = state) do
    Process.cancel_timer(prep.timer)
    note = "preparation crashed: " <> describe(reason)
    {:noreply, state |> prepared(nil, note) |> drain()}
  end

  def handle_info({:prepare_timeout, ref}, %{prep: %{ref: ref} = prep} = state) do
    stop_task(ref, prep)
    {:noreply, state |> prepared(nil, "planning timed out") |> drain()}
  end

  # Marked, so that it counts for the session and not for a running turn.
  def handle_info({:planning_usage, used}, state) do
    used =
      used
      |> Map.put("off_turn", true)
      |> put_provider(Provider.name(state.provider))
      |> put_usage_model(state.model)

    {:noreply, state |> push({:persist, [used]}) |> drain()}
  end

  def handle_info({:agent_model, ref, result}, %{turn: %{model_ref: ref}} = state)
      when is_reference(ref) do
    if Drain.phase() == :stopped do
      {:noreply, state}
    else
      state = clear_model_wait(state)

      state =
        case result do
          {:ok, response} -> model_replied(state, response)
          {:error, reason} -> model_failed(state, reason)
        end

      {:noreply, drain(state)}
    end
  end

  def handle_info({:agent_model, ref, result}, %{compaction: %{ref: ref} = compaction} = state) do
    Process.cancel_timer(compaction.timer)
    state = compacted(%{state | compaction: nil}, compaction.plan, result, compaction.arm)
    {:noreply, drain(state)}
  end

  # Journalled, so that a restart waits for this dispatch instead of making another.
  def handle_info({:agent_dispatch, ref, id}, %{turn: %{model_ref: ref}} = state)
      when is_reference(ref) do
    # The provider asked, which may not be the session's any more.
    provider = Provider.name(state.turn.model_provider)
    entry = %{"kind" => "dispatch", "id" => id, "provider" => provider}
    {:noreply, state |> push({:persist, [entry]}) |> drain()}
  end

  # The provider task died without replying.
  def handle_info({:DOWN, mon, :process, _pid, reason}, %{turn: %{model_mon: mon}} = state) do
    if Drain.phase() == :stopped do
      {:noreply, state}
    else
      state = clear_model_wait(state)
      {:noreply, state |> model_failed({:unavailable, describe(reason)}) |> drain()}
    end
  end

  # The request has its model slot: the time it waited for one does not count.
  def handle_info({:agent_slot, ref}, %{turn: %{model_ref: ref, model_timer: timer}} = state)
      when is_reference(ref) do
    # A deadline that fired while it waited is dropped with its timer.
    if timer && !Process.cancel_timer(timer) do
      receive do
        {:model_deadline, ^ref} -> :ok
      after
        0 -> :ok
      end
    end

    {:noreply, put_in(state.turn.model_timer, model_timer(ref))}
  end

  def handle_info({:model_deadline, ref}, %{turn: %{model_ref: ref, model_pid: pid}} = state)
      when is_reference(ref) do
    if pid && Slots.queued(pid) do
      {:noreply, put_in(state.turn.model_timer, model_timer(ref))}
    else
      if pid, do: Task.Supervisor.terminate_child(CosmoHost.Agent.TaskSupervisor, pid)
      state = clear_model_wait(state)
      {:noreply, state |> model_failed({:timeout, :deadline}) |> drain()}
    end
  end

  def handle_info({:compaction_timeout, ref}, %{compaction: %{ref: ref} = compaction} = state) do
    # It may still be waiting for a model slot.
    if compaction.pid, do: send(compaction.pid, :agent_cancel)

    state =
      compacted(%{state | compaction: nil}, compaction.plan, {:error, :timeout}, compaction.arm)

    {:noreply, drain(state)}
  end

  # Once the drain is over, what the shutdown kills is not this session's to
  # tell: a call left without a result recovers as unknown, not as failed.
  def handle_info({ref, {ok, content}}, %{turn: %{tasks: tasks}} = state)
      when is_map_key(tasks, ref) do
    if Drain.phase() == :stopped do
      {:noreply, state}
    else
      Process.demonitor(ref, [:flush])
      {task, tasks} = Map.pop(tasks, ref)
      span_stop(task.span, %{ok: ok, outcome: if(ok, do: "ok", else: "failed")})
      state = %{state | turn: %{state.turn | tasks: tasks}}
      {:noreply, state |> finish_call(task, ok, content) |> drain()}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{turn: %{tasks: tasks}} = state)
      when is_map_key(tasks, ref) do
    if Drain.phase() == :stopped do
      {:noreply, state}
    else
      {task, tasks} = Map.pop(tasks, ref)
      span_stop(task.span, %{ok: false, outcome: "crashed"})
      state = %{state | turn: %{state.turn | tasks: tasks}}
      content = "tool crashed: " <> describe(reason)
      {:noreply, state |> finish_call(task, false, content) |> drain()}
    end
  end

  def handle_info(:retry, %{stall: %{} = stall} = state) do
    {:noreply, drain(%{state | stall: %{stall | waiting: false}})}
  end

  def handle_info({:capacity_retry, n}, %{turn: %{n: n, capacity_timer: timer}} = state)
      when timer != nil do
    turn = %{state.turn | capacity_timer: nil, capacity_held: false, held_reason: nil}
    state = %{state | turn: turn}
    on_node(state, :resume, [])
    {:noreply, state |> ask_model(state.turn.nudge) |> drain()}
  end

  def handle_info({:agent_core_down, handle}, %{turn: %{kernel: kernel}} = state) do
    if Core.handle?(kernel, handle),
      do: {:noreply, state |> core_lost() |> drain()},
      else: {:noreply, state}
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

  # A review session is internal to Learning, not a delegated subagent: its
  # turn end leaves the parent's inbox alone.
  def handle_info({:agent_turn, _child_id, %{"kind" => "review"}}, state),
    do: {:noreply, state}

  # A child session that named this one its parent ended a turn: its notice
  # joins the durable inbox and is delivered like any other notice.
  def handle_info({:agent_turn, child_id, %{"parent" => parent} = summary}, %{id: id} = state)
      when parent == id and child_id != id do
    # A delegated child already delivered its result through the synchronous
    # delegate call; only a synthetic child without a receipt gets a notice.
    # Receipts are appended to the journal by the delegate tool, which the
    # session's in-memory records need not include yet, so read both.
    journal_records =
      case safe_journal_load(state.journal, state.id) do
        {:ok, records} -> records
        _other -> []
      end

    if Enum.any?(
         DelegationReceipts.receipts(state.records ++ journal_records),
         &(&1["child_id"] == child_id)
       ) do
      {:noreply, state}
    else
      content =
        "Subagent #{child_id} ended turn #{summary["turn"]}: #{summary["reason"]} " <>
          "(completed: #{summary["completed"]})."

      key = "subagent:#{child_id}:#{summary["turn"]}"

      notice =
        Inbox.notice("subagent", content, %{
          key: key,
          source: "runtime",
          lane: "continuation",
          child_id: child_id,
          turn: summary["turn"]
        })

      state =
        case ensure_inbox_notice(state, notice) do
          {:ok, state, _delivered} ->
            case deliver_pending_sync(state) do
              {:ok, state, _ids} -> state
              {:error, _reason, state} -> state
            end

          {:error, _reason, state} ->
            state
        end

      {:noreply, drain(state)}
    end
  end

  def handle_info({:agent_turn, _session_id, _summary}, state), do: {:noreply, state}

  def handle_info(_stale, state), do: {:noreply, state}

  # What a crash report shows: no transcript, queue or output, and no secrets.
  @impl true
  def format_status(status) do
    vault = SecretVault.configured()

    Map.new(status, fn
      {:state, state} -> {:state, format_state(state)}
      {key, value} -> {key, value |> Redact.deep() |> then(&SecretVault.protect(vault, &1))}
    end)
  end

  defp format_state({:loading, id, _opts}), do: {:loading, id}

  defp format_state(state) do
    %{
      id: state.id,
      kind: state.kind,
      turn: state.turn_no,
      running: state.turn != nil,
      records: length(state.records),
      queue: Enum.map(state.queue, & &1["id"]),
      inbox: length(state.inbox),
      stalled: state.stall != nil
    }
  end

  # A child's turns go on: the parent's call that waits for it can then finish.
  defp draining?(state), do: state.kind != "child" and Drain.phase() != :running

  defp idle?(state) do
    state.turn == nil and (state.queue == [] or state.halted) and state.stall == nil and
      state.compaction == nil and state.prep == nil and :queue.is_empty(state.actions)
  end

  defp idle_stop_ms, do: Application.get_env(:cosmo_host, :agent_idle_stop_ms, @idle_stop_ms)

  defp monotonic, do: System.monotonic_time(:millisecond)

  # ------------------------------------------------------------------
  # Stopped sessions

  @doc "The transcript among a session's records (oldest first), secrets masked."
  @spec public([map()]) :: [map()]
  def public(records),
    do: records |> Enum.filter(&(&1["kind"] in @public)) |> Redact.deep()

  @doc false
  # What operators are alerted on.
  @spec emit(String.t(), atom(), term()) :: :ok
  def emit(session_id, event, reason) do
    :telemetry.execute(
      [:cosmo_host, :agent, :session],
      %{count: 1},
      %{event: event, session: session_id, reason: reason}
    )
  end

  @doc "The status of a stopped session, read from its journal (oldest first)."
  @spec summary(String.t(), [map()]) :: map()
  def summary(id, records) do
    session = Enum.find(records, %{}, &(&1["kind"] == "session"))
    started = records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last()
    ended = records |> Enum.filter(&(&1["kind"] == "turn_end")) |> List.last()
    turn = (started && started["turn"]) || 0

    facts = %{
      mode: "execute",
      plan: [],
      questions: [],
      usage: @no_tokens,
      usage_models: %{},
      quota_park: nil,
      effort: nil,
      links: [],
      halted: false,
      moved_to: nil,
      memory_snapshot: nil,
      memory_digest: nil
    }

    facts = Enum.reduce(records, facts, &apply_meta(&2, &1))
    gave_up? = Warden.gave_up?(records)

    given_up =
      if gave_up?, do: records |> Enum.filter(&(&1["kind"] == "gave_up")) |> List.last()

    # A child is not taken up again after a restart, so nothing of it waits.
    pending =
      if gave_up? or session["kind_of"] == "child" or ended?(records, turn) or
           cancelled?(records, turn),
         do: [],
         else: records |> Enum.filter(&(&1["turn"] == turn)) |> pending_approvals()

    name =
      cond do
        gave_up? -> "gave_up"
        pending != [] -> "awaiting_approval"
        facts.halted -> "halted"
        CosmoHost.Agent.Reviver.unfinished?(records) -> "held"
        true -> "idle"
      end

    %{
      "id" => id,
      "title" => session["title"] || "session " <> id,
      "owner" => session["owner"] || "operator",
      "kind" => session["kind_of"] || "primary",
      "depth" => session["depth"] || 0,
      "parent" => session["parent"],
      "provider" => facts.moved_to || session["provider"],
      "state" => name,
      "turn" => turn,
      "pending_approvals" => shown_approvals(pending),
      "last_reason" => ended && ended["reason"],
      "node_id" => started && started["node_id"],
      "mode" => facts.mode,
      "plan" => Redact.deep(facts.plan),
      "questions" => shown_questions(facts.questions),
      "effort" => facts.effort,
      "workspace" => session["workspace"] || Workspace.root(),
      "usage" => %{
        "turn" => turn_usage(records, turn),
        "session" => facts.usage,
        "models" => facts.usage_models
      },
      "queued" => length(CosmoHost.Agent.Reviver.queued(records)),
      "inbox_pending" => Inbox.count(records),
      "halted" => facts.halted,
      "links" => facts.links,
      "pending_fences" => EffectFence.pending_digests(records),
      "quota_park" => quota_view(nil, facts.quota_park),
      "stall" => nil,
      "held_reason" => summary_held_reason(name, facts),
      "held_since" => summary_held_since(name, facts),
      "last_error" => last_error(ended),
      "give_up_reason" => given_up && given_up["reason"],
      "consecutive_denials" => 0,
      "denial_breaker_threshold" => denial_threshold([]),
      "hard_stopped" => (ended && ended["reason"] == "denial_breaker") || false,
      "updated_at" => List.last(records)["at"],
      "planning" => false
    }
  end

  defp quota_view(turn, fact) do
    parked = if is_map(turn), do: Map.get(turn, :quota_parked), else: nil

    cond do
      is_map(parked) -> parked
      is_map(fact) -> Map.take(fact, ["turn", "reset_at", "reason"])
      true -> nil
    end
  end

  defp summary_held_reason("held", %{quota_park: %{"reason" => reason}}) when is_binary(reason),
    do: reason

  defp summary_held_reason("held", _facts), do: "not running: work left unfinished"
  defp summary_held_reason(_name, _facts), do: nil

  defp summary_held_since("held", %{quota_park: %{"at" => at}}) when is_binary(at), do: at
  defp summary_held_since(_name, _facts), do: nil

  defp shown_approvals(pending),
    do: pending |> Enum.map(&Map.take(&1, ["id", "name", "args", "reason"])) |> Redact.deep()

  # The choices stay exact: the operator sends one back as the answer.
  defp shown_questions(questions),
    do: Enum.map(questions, &%{&1 | "question" => Redact.deep(&1["question"])})

  defp last_error(%{"completed" => false} = ended), do: ended["detail"] || ended["reason"]
  defp last_error(_ended), do: nil

  defp ended?(records, turn),
    do: Enum.any?(records, &(&1["kind"] == "turn_end" and &1["turn"] == turn))

  defp cancelled?(records, turn),
    do: Enum.any?(records, &(&1["kind"] == "cancel" and &1["turn"] == turn))

  # ------------------------------------------------------------------
  # Start and restart

  defp load(id, opts) do
    # A new session has no journal yet, and asking the default one may fail.
    loaded =
      if opts[:new] do
        {:ok, []}
      else
        case safe_journal_load(Keyword.fetch!(opts, :journal), id) do
          {:error, :not_found} = error ->
            # A-09: a session whose store was replaced is unknown to
            # the new store, but its diverted entries survive in the
            # rescue file. Start from an empty record set and let the
            # single rescue_reconcile below bring them in. If the
            # journal refuses them there, the file stays for the next
            # start (and reconcile's equivalence check keeps any
            # seq collision from dropping them silently). With no
            # rescue file the session is simply not found.
            if SessionRescue.rescued?(id), do: {:ok, []}, else: error

          other ->
            other
        end
      end

    with {:ok, loaded_records} <- loaded,
         {:ok, records} <- rescue_reconcile(id, opts, loaded_records),
         false <- Warden.gave_up?(records) do
      state = new_state(id, opts, records)
      started(state)
      register(state, records, opts[:new])
    else
      true -> {:error, :gave_up}
      {:error, _} = error -> error
    end
  end

  # Entries diverted to the rescue file while the store was replaced
  # or unavailable (A-09) are reconciled into the journal at start, so
  # a revived session takes up its pending records. A new session has
  # nothing to reconcile. Reconciliation never fails the load.
  defp rescue_reconcile(id, opts, records) do
    if opts[:new] do
      {:ok, records}
    else
      SessionRescue.reconcile(id, Keyword.fetch!(opts, :journal), records)
    end
  end

  # The session-start lifecycle hook: observers and guards told with the facts
  # known before any turn; failures are ignored (see Hooks.on_session_start/3).
  defp started(state) do
    context = %{
      session_id: state.id,
      turn: state.turn_no,
      kind: state.kind,
      depth: state.depth,
      mode: state.mode,
      branch: state.branch,
      turn_records: [],
      usage: %{"turn" => @no_tokens, "session" => state.usage},
      plan: state.plan,
      nudged: MapSet.new(),
      tools: state.tools,
      budgets: budgets(state),
      elapsed_ms: 0,
      jobs: [],
      subagents: []
    }

    _updates = Hooks.on_session_start(state.hooks, context, state.observers)
    :ok
  end

  # Who waits for the load hears how it went.
  defp report({pid, ref}, result), do: send(pid, {ref, result})
  defp report(nil, _result), do: :ok

  defp new_state(id, opts, records) do
    stored = Enum.find(records, %{}, &(&1["kind"] == "session"))
    frozen = Memory.freeze()
    kind = stored["kind_of"] || opts[:kind] || "primary"

    gates =
      stored["gates"] || opts[:gates] ||
        if(kind != "child", do: Application.get_env(:cosmo_host, :agent_gates), else: nil)

    state = %{
      id: id,
      title: stored["title"] || opts[:title] || "session " <> id,
      owner: stored["owner"] || opts[:owner] || "operator",
      kind: kind,
      depth: stored["depth"] || opts[:depth] || 0,
      parent: stored["parent"] || opts[:parent],
      max_model_calls:
        stored["max_model_calls"] || opts[:max_model_calls] || @default_max_model_calls,
      fixed_calls: fixed_calls?(stored, opts),
      budgets: own_budgets(stored, opts),
      hooks: opts[:hooks] || Hooks.configured(),
      observers: observers(opts),
      branch: stored["branch"] || opts[:branch] || Journal.default_branch(),
      preparation:
        opts[:preparation] ||
          Application.get_env(:cosmo_host, :agent_preparation, Preparation),
      prep: nil,
      mode: "execute",
      plan: [],
      questions: [],
      usage: @no_tokens,
      usage_models: %{},
      quota_park: nil,
      effort: nil,
      model: stored["model"] || opts[:model],
      memory_snapshot: frozen.text,
      memory_digest: frozen.digest,
      workspace: stored["workspace"] || opts[:workspace],
      links: opts[:links] || [],
      halted: false,
      moved_to: nil,
      provider: Keyword.fetch!(opts, :provider),
      guardian: Guardian.configured(opts[:guardian]),
      denial_breaker: denial_threshold(opts),
      secret_vault: SecretVault.new(secret_values(opts)),
      tools: grant_filter(stored, Keyword.fetch!(opts, :tools)),
      journal: Keyword.fetch!(opts, :journal),
      graph: Keyword.fetch!(opts, :graph),
      backoff:
        opts[:backoff_ms] ||
          Application.get_env(:cosmo_host, :agent_backoff_ms, {500, 30_000}),
      records: Enum.reverse(records),
      seq: Enum.reduce(records, 0, &max(&1["seq"], &2)) + 1,
      queue: [],
      inbox: Inbox.pending(records),
      inbox_threshold: stored["inbox_threshold"] || opts[:inbox_threshold],
      max_stop_nudges: stored["max_stop_nudges"] || opts[:max_stop_nudges],
      gates: gates,
      keep_alive_children:
        stored["keep_alive_children"] || opts[:keep_alive_children] ||
          Application.get_env(:cosmo_host, :agent_keep_alive_children, false),
      child_pool_size:
        stored["child_pool_size"] || opts[:child_pool_size] ||
          Application.get_env(:cosmo_host, :agent_child_pool_size, @default_child_pool_size),
      child_pool_ttl_ms:
        stored["child_pool_ttl_ms"] || opts[:child_pool_ttl_ms] ||
          Application.get_env(:cosmo_host, :agent_child_pool_ttl_ms, @default_child_pool_ttl_ms),
      family_tools: stored["family_tools"] || opts[:family_tools] || false,
      outcomes: %{},
      turn: nil,
      turn_no: 0,
      node_id: nil,
      # Keys the requests of a child, which are cancelled with its process.
      incarnation: Provider.incarnation(),
      last_reason: nil,
      actions: :queue.new(),
      stall: nil,
      compaction: nil,
      compact_floor: 0,
      active_at: monotonic()
    }

    state =
      records
      |> Enum.reduce(state, &apply_meta(&2, &1))
      |> apply_model_aliases()
      |> moved_provider()
      |> remember_workspace()

    register_stream_vault(state)
    state
  end

  defp observers(opts) do
    case Keyword.fetch(opts, :observers) do
      {:ok, list} when is_list(list) -> list
      _other -> Hooks.observers()
    end
  end

  defp register_stream_vault(%{secret_vault: %{pairs: []}}), do: :ok

  defp register_stream_vault(state) do
    CosmoHost.Agent.ToolStream.register_vault(state.id, state.secret_vault)
    :ok
  rescue
    _error -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp denial_threshold(opts) do
    threshold =
      case Keyword.fetch(opts, :denial_breaker) do
        {:ok, value} -> value
        :error -> Application.get_env(:cosmo_host, :agent_denial_breaker, 3)
      end

    if is_integer(threshold) and threshold > 0, do: threshold, else: 3
  end

  defp secret_values(opts) do
    case Keyword.fetch(opts, :secrets) do
      {:ok, values} ->
        values

      :error ->
        Keyword.get(
          opts,
          :secret_values,
          Application.get_env(:cosmo_host, :agent_secret_values, [])
        )
    end
  end

  # Per-model rule aliases belong to the tool surface: a call by alias resolves
  # to the tool. Invalid rules already refused by `ModelRules.resolve/1`.
  defp apply_model_aliases(%{model: model} = state) when is_binary(model) and model != "" do
    case ModelRules.resolve(model) do
      {:ok, %{tool_aliases: aliases}} when map_size(aliases) > 0 ->
        %{state | tools: Tools.apply_aliases(state.tools, aliases)}

      _other ->
        state
    end
  end

  defp apply_model_aliases(state), do: state

  defp remember_workspace(state) do
    if is_binary(state.workspace), do: Workspaces.put(state.id, state.workspace)
    state
  end

  # A journalled switch outlasts the provider the session was started with.
  defp moved_provider(%{moved_to: nil} = state), do: state

  defp moved_provider(%{moved_to: name} = state) do
    {:ok, module} = Provider.resolve(name)
    %{state | provider: module}
  end

  # A record from before `fixed_calls` was stored: any limit but the default
  # was asked for.
  defp fixed_calls?(stored, opts) when stored == %{},
    do: Keyword.has_key?(opts, :max_model_calls)

  defp fixed_calls?(stored, _opts) do
    Map.get(
      stored,
      "fixed_calls",
      stored["max_model_calls"] not in [nil, @default_max_model_calls]
    )
  end

  # The limits this session was opened with; the configured ones apply beside them.
  defp own_budgets(stored, opts) do
    for key <- @budget_keys,
        limit = (stored["budgets"] || %{})[Atom.to_string(key)] || opts[key],
        is_integer(limit),
        into: %{},
        do: {key, limit}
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
      "provider" => Provider.name(state.provider),
      "max_model_calls" => state.max_model_calls,
      "fixed_calls" => state.fixed_calls,
      "budgets" => Map.new(state.budgets, fn {key, limit} -> {Atom.to_string(key), limit} end),
      "tools" => Enum.map(state.tools, & &1.name),
      "decisions" => Map.new(state.tools, &{&1.name, &1.decision}),
      "links" => state.links
    }

    entry = if state.workspace, do: Map.put(entry, "workspace", state.workspace), else: entry
    entry = if is_binary(state.model), do: Map.put(entry, "model", state.model), else: entry

    entry =
      if state.branch != Journal.default_branch(),
        do: Map.put(entry, "branch", state.branch),
        else: entry

    entry =
      if is_integer(state.inbox_threshold),
        do: Map.put(entry, "inbox_threshold", state.inbox_threshold),
        else: entry

    entry =
      if is_integer(state.max_stop_nudges),
        do: Map.put(entry, "max_stop_nudges", state.max_stop_nudges),
        else: entry

    entry =
      if state.gates not in [nil, [], %{}], do: Map.put(entry, "gates", state.gates), else: entry

    entry =
      if state.keep_alive_children == true,
        do: Map.put(entry, "keep_alive_children", true),
        else: entry

    entry =
      if state.child_pool_size not in [nil, @default_child_pool_size],
        do: Map.put(entry, "child_pool_size", state.child_pool_size),
        else: entry

    entry =
      if state.child_pool_ttl_ms not in [nil, @default_child_pool_ttl_ms],
        do: Map.put(entry, "child_pool_ttl_ms", state.child_pool_ttl_ms),
        else: entry

    entry =
      if state.family_tools == true, do: Map.put(entry, "family_tools", true), else: entry

    snapshot = %{
      "kind" => "memory_snapshot",
      "digest" => state.memory_digest,
      "text" => state.memory_snapshot
    }

    case record(state, [entry, snapshot]) do
      {:ok, state} -> {:ok, state}
      {error, _state} -> error
    end
  end

  defp register(_state, [], _new), do: {:error, :not_found}
  defp register(state, _records, _new), do: {:ok, state}

  defp recover(state) do
    records = Enum.reverse(state.records)

    prepared =
      for %{"kind" => "prepared", "id" => id, "content" => content} <- records,
          into: %{},
          do: {id, content}

    queued = records |> InputQueue.replay() |> Enum.map(&queue_item/1)

    # Planning does not survive a restart: the input starts without its plan.
    {queue, unplanned} =
      Enum.map_reduce(queued, [], fn %{"id" => id} = item, unplanned ->
        cond do
          content = prepared[id] ->
            {%{item | "content" => content, "prepare" => false}, unplanned}

          # A halted session plans its inputs when it is resumed.
          item["prepare"] and not state.halted ->
            note = "the host restarted while planning"
            content = without_plan(item["content"], note)
            entry = %{"kind" => "prepared", "id" => id, "content" => content, "note" => note}
            {%{item | "content" => content, "prepare" => false}, [entry | unplanned]}

          true ->
            {item, unplanned}
        end
      end)

    state = recover_turn(%{state | queue: queue}, records)
    state = if state.inbox == [], do: state, else: push(state, :deliver_inbox)

    case Enum.reverse(unplanned) do
      [] -> state
      entries -> push_front(state, [{:persist, entries}])
    end
  end

  defp recover_turn(state, records) do
    case records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last() do
      nil ->
        push(state, :maybe_start)

      %{"turn" => n, "node_id" => node_id} = start ->
        turn_records = Enum.filter(records, &(&1["turn"] == n))
        state = %{state | turn_no: n, node_id: node_id}

        case Enum.find(turn_records, &(&1["kind"] == "turn_end")) do
          nil ->
            turn = %{
              new_turn(state.id, n, node_id)
              | effort: start["effort"],
                span: span_start(:turn, span_meta(state, n))
            }

            resume_turn(%{state | turn: turn}, turn_records)

          ended ->
            state = %{state | last_reason: ended["reason"]}
            state = land_or_hold(state, n, node_id, turn_records, ended)

            if ended["completed"] or starts_next?(state, ended["reason"]),
              do: push(state, :maybe_start),
              else: state
        end
    end
  end

  # A refused turn admits nothing and would be refused again at once, and a
  # provider that failed would spend another outage window: both wait for the
  # next submit or retry.
  defp starts_next?(state, reason),
    do:
      ready(state.queue) != [] and
        reason not in @holding_reasons

  # The last turn has no end: a new kernel is told what was left without a result.
  defp resume_turn(state, records) do
    # Refused when the node is already active, which is what is wanted.
    _ = state.graph.resume(state.turn.node_id)
    history = Enum.filter(records, &(&1["kind"] in @history))
    cancelled? = Enum.any?(records, &(&1["kind"] == "cancel"))

    # A new kernel counts from nothing: the replies the turn already had come off its limit.
    spent =
      Enum.count(records, &(&1["kind"] == "usage" and not Map.get(&1, "off_turn", false)))

    state = %{state | turn: %{state.turn | spent: spent}}

    parked = active_quota_park(records, state.turn.n)

    if is_map(parked) and not cancelled? do
      restore_quota_park(state, parked)
    else
      # The gate of the old process is closed; asking again opens a new one.
      settled = ids(records, ["started", "tool_result"])

      if Enum.any?(
           records,
           &(&1["kind"] == "approval" and not MapSet.member?(settled, &1["id"]))
         ),
         do: on_node(state, :answer_gate, ["reject"])

      if not cancelled? and pending_approvals(records) != [],
        do: replay(state, records),
        else: resume_history(state, records, history, cancelled?)
    end
  end

  # The calls still waiting for the operator: asked about, neither started nor
  # given a result, and not answered since they were last asked about.
  defp pending_approvals(records) do
    settled = ids(records, ["started", "tool_result"])
    last = last_approvals(records)

    for(
      %{"kind" => "approval", "id" => id} <- records,
      not MapSet.member?(settled, id),
      %{"kind" => "approval"} = asked <- [last[id]],
      do: asked
    )
    |> Enum.uniq_by(& &1["id"])
  end

  defp last_approvals(records) do
    for %{"kind" => kind, "id" => id} = record <- records,
        kind in ["approval", "approval_answer"],
        into: %{},
        do: {id, record}
  end

  defp ids(records, kinds) do
    for %{"kind" => kind, "id" => id} <- records, kind in kinds, into: MapSet.new(), do: id
  end

  # The kernel never runs what an earlier process left unfinished. So the calls
  # that never started are put to the new kernel as a reply of the model, under
  # their ids, and go through the hooks and the policy again. Those the kernel
  # asked about are in the journalled reply already; those a hook asked about
  # were not yet, and are known from their approval records.
  defp replay(state, records) do
    {state, unfinished} = unfinished(state, records)
    {started, waiting} = Enum.split_with(unfinished, & &1["started"])
    waiting = MapSet.new(waiting, & &1["id"])
    {since, rest} = records |> Enum.reverse() |> Enum.split_while(&(&1["kind"] != "assistant"))

    recorded =
      case rest do
        [%{"calls" => calls} | _] -> Enum.filter(calls, &MapSet.member?(waiting, &1["id"]))
        [] -> []
      end

    calls =
      if recorded != [] do
        recorded
      else
        settled = ids(since, ["started", "tool_result"])

        for(
          %{"kind" => "approval", "id" => id} = asked <- Enum.reverse(since),
          not MapSet.member?(settled, id),
          do: asked
        )
        |> Enum.uniq_by(& &1["id"])
      end

    refused =
      for {id, %{"kind" => "approval_answer", "approved" => false}} <- last_approvals(records),
          into: MapSet.new(),
          do: id

    # A call restored from a redacted ledger copy is not what was asked.
    redacted =
      for %{"kind" => "approval", "redacted" => true, "id" => id} <- since,
          into: MapSet.new(),
          do: id

    redacted =
      case rest do
        [%{"redacted" => true} | _] -> Enum.reduce(recorded, redacted, &MapSet.put(&2, &1["id"]))
        _ -> redacted
      end

    turn = %{
      state.turn
      | replay: Enum.map(calls, &Map.take(&1, ["id", "name", "args"])),
        recorded: recorded != [],
        asked: ids(records, ["approval"]),
        refused: refused,
        redacted: redacted
    }

    push(%{state | turn: turn}, {:open_kernel, started, true})
  end

  defp resume_history(state, records, history, cancelled?) do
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
        outcomes = for %{"kind" => "outcome"} = o <- since, into: %{}, do: {o["id"], o}

        call_args =
          Map.new(calls, fn call -> {call["id"], call["args"]} end)

        started_args =
          for %{"kind" => "started", "id" => id, "args" => args} <- since,
              is_binary(id),
              into: %{},
              do: {id, args}

        args = Map.merge(call_args, started_args)

        left =
          calls
          |> Enum.uniq_by(& &1["id"])
          |> Enum.reject(&MapSet.member?(done, &1["id"]))

        unfinished =
          Enum.map(left, fn %{"id" => id, "name" => name} ->
            started? = MapSet.member?(started, id)
            call = %{"id" => id, "name" => name, "started" => started?}

            case outcomes do
              %{^id => %{"ok" => ok}} when started? -> Map.put(call, "ok", ok)
              _ -> call
            end
          end)

        # A started call with no outcome is about to be reported unknown by
        # the kernel: fence its effect digest before the kernel opens.
        fence_calls =
          for %{"id" => id, "name" => name, "started" => true} = call <- unfinished,
              not Map.has_key?(call, "ok") do
            %{"id" => id, "name" => name, "args" => Map.get(args, id, %{})}
          end

        fence_entries =
          EffectFence.ensure_entries(state.records, fence_calls, planner_context(state))

        state =
          if fence_entries == [],
            do: state,
            else: push_front(state, [{:persist, fence_entries}])

        {%{state | outcomes: outcomes}, unfinished}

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
      {:empty, _} -> %{state | active_at: monotonic()}
      {{:value, action}, rest} -> drain(act(action, %{state | actions: rest}))
    end
  end

  defp act(:maybe_start, %{turn: nil, halted: false} = state) do
    case if(draining?(state), do: [], else: ready(state.queue)) do
      [] ->
        state

      items ->
        n = state.turn_no + 1

        turn = %{
          new_turn(state.id, n, nil)
          | effort: effort(state, items),
            span: span_start(:turn, span_meta(state, n))
        }

        state = %{state | turn: turn, turn_no: n, outcomes: %{}}

        case Hooks.before_turn(state.hooks, context(state), state.observers) do
          :cont ->
            push_front(state, [:open_node])

          {:stop, reason} ->
            span_stop(turn.span, %{reason: "hook_stopped", outcome: "hook_stopped"})
            stopped = %{state | turn: nil}

            entry = %{
              "kind" => "turn_end",
              "reason" => "hook_stopped",
              "completed" => false,
              "detail" => "before_turn: " <> reason
            }

            note = %{"kind" => "note", "reason" => "before_turn: " <> reason}

            case record(stopped, [note, entry]) do
              {:ok, state} -> state
              {_error, state} -> state
            end
        end
    end
  end

  defp act(:maybe_start, state), do: state

  defp act(:prepare, %{prep: nil, halted: false} = state) do
    case not draining?(state) && Enum.find(state.queue, & &1["prepare"]) do
      false ->
        state

      nil ->
        state

      %{"id" => id, "content" => content, "original" => original} ->
        turn = if state.turn, do: state.turn_no, else: state.turn_no + 1
        session = self()

        opts = [
          session_id: state.id,
          turn: turn,
          subject: original,
          max_tokens: planning_tokens(state),
          on_usage: &send(session, {:planning_usage, &1})
        ]

        task =
          Task.Supervisor.async_nolink(
            CosmoHost.Agent.TaskSupervisor,
            state.preparation,
            :run,
            [content, state.provider, opts]
          )

        limit = Preparation.timeout_ms() + @prepare_margin_ms
        timer = Process.send_after(self(), {:prepare_timeout, task.ref}, limit)
        notify(state, "planning", %{"input_id" => id})
        %{state | prep: %{ref: task.ref, pid: task.pid, id: id, timer: timer}}
    end
  end

  # What a finished preparation held back goes on.
  defp act(:release, %{turn: nil} = state), do: act(:maybe_start, state)

  defp act(:release, state),
    do: Enum.reduce(ready(state.queue), state, &push(&2, {:input, &1["id"]}))

  # Pending inbox notices are delivered as inline rows or one coalesced row.
  defp act(:deliver_inbox, state) do
    case deliver_pending(state) do
      {:ok, state, actions, _ids} ->
        push_front(state, actions)

      {:error, :queue_full, state} ->
        state

      {:error, reason, state} ->
        stall(state, :deliver_inbox, "journal unavailable: " <> describe(reason))
    end
  end

  defp act(:open_node, %{turn: %{n: n}} = state) do
    case state.graph.open_turn(state.id, n, state.title, state.owner) do
      {:ok, node_id} ->
        state = recovered(state)
        state = %{state | turn: %{state.turn | node_id: node_id}, node_id: node_id}

        start = %{"kind" => "turn_start", "node_id" => node_id, "effort" => state.turn.effort}
        push_front(state, [{:persist, [start]}, {:open_kernel, [], false}])

      {:error, reason} ->
        stall(state, :open_node, "graph unavailable: " <> describe(reason))
    end
  end

  defp act({:persist, entries}, state) do
    {stamped, state} = stamp(state, entries)

    case append(state, stamped) do
      :ok ->
        state = state |> recovered() |> commit(stamped)

        stamped
        |> Enum.filter(&(&1["kind"] in @announced))
        |> Enum.each(&notify(state, &1["kind"], %{}))

        state

      {:error, reason} ->
        _ = SessionRescue.divert(state.id, stamped)
        stall(state, {:persist, stamped}, "journal unavailable: " <> describe(reason))
    end
  end

  defp act({:open_kernel, unfinished, resume}, %{turn: %{}} = state) do
    # A dispatch made before the restart never saw what has queued since: that
    # is sent after the open frame, and the kernel admits it after the reply.
    awaiting? =
      state.turn.replay == nil and not state.halted and not state.turn.cancelled and
        in_flight(state) != nil

    # Inputs wait for the replayed reply, so that it follows its results.
    {queued, hooks, limit} =
      case state.turn.replay do
        nil ->
          # A turn being cancelled, or of a halted session, admits nothing.
          admits =
            if state.halted or state.turn.cancelled or awaiting?,
              do: [],
              else: state.queue |> ready() |> opening(resume) |> Enum.take(@max_queued)

          {admits, Hooks.points(state.hooks), max(max_model_calls(state), 1)}

        # The replayed reply is one of the kernel's calls, but asks no model.
        _calls ->
          {[], Enum.uniq(["before_tool" | Hooks.points(state.hooks)]),
           max(max_model_calls(state), 0) + 1}
      end

    # The operator's rules are read as each turn opens.
    tools = Policy.Rules.apply_to(state.tools)
    state = %{state | turn: %{state.turn | tools: tools}}

    body = %{
      "tools" => Enum.map(tools, &Policy.declaration/1),
      "mode" => kernel_mode(state.mode),
      "hooks" => hooks,
      "max_model_calls" => limit,
      "unfinished" => unfinished,
      "queued" => Enum.map(queued, &Map.take(&1, ["id", "lane", "source"])),
      "resume" => resume,
      # A resumed turn whose last row is a result may not end without a closing note.
      "on_result" => resume and last_on_result?(state.records)
    }

    case Core.open(state.turn.run_id) do
      {:ok, kernel} ->
        turn = %{
          state.turn
          | kernel: kernel,
            sent: MapSet.new(queued, & &1["id"]),
            seq: 0
        }

        state = feed(recovered(%{state | turn: turn}), "open", body)

        # Only what the kernel admits now: a held follow-up can still be withdrawn.
        if awaiting?,
          do:
            state.queue
            |> ready()
            |> opening(true)
            |> Enum.reduce(state, &push(&2, {:input, &1["id"]})),
          else: state

      {:error, reason} ->
        stall(
          state,
          {:open_kernel, unfinished, resume},
          "the kernel refused to open: " <> describe(reason)
        )
    end
  end

  # Admission while a turn runs: steering immediately, follow_up at turn end,
  # continuation only when the ready set holds nothing else.
  defp act({:input, input_id}, %{turn: %{calls: calls}} = state) do
    item = Enum.find(ready(state.queue), &(&1["id"] == input_id))

    if item && Admission.admit_during_turn?(item, calls, ready(state.queue)),
      do: act({:feed, input_id}, state),
      else: state
  end

  defp act({:input, _input_id}, state), do: state

  defp act({:feed, input_id}, %{halted: false, turn: %{kernel: kernel, sent: sent}} = state)
       when kernel != nil do
    item = Enum.find(ready(state.queue), &(&1["id"] == input_id))

    if item && not MapSet.member?(sent, input_id) do
      state = %{state | turn: %{state.turn | sent: MapSet.put(sent, input_id)}}
      feed(state, "input", Map.take(item, ["id", "lane", "source", "content"]))
    else
      state
    end
  end

  defp act({:event, type, body}, %{turn: %{kernel: kernel}} = state) when kernel != nil,
    do: feed(state, type, body)

  defp act({:effect, type, body}, %{turn: %{}} = state), do: effect(type, body, state)

  defp act(:launch_next, %{turn: %{cancelled: false, segments: [segment | rest]}} = state) do
    case segment do
      {:parallel, calls} ->
        state = %{
          state
          | turn: %{state.turn | segments: rest, active_segment: Enum.map(calls, & &1["id"])}
        }

        state = Enum.reduce(calls, state, &launch_call(&2, &1))
        finish_launch(state)

      {:sequential, [call | more]} ->
        segments = if more == [], do: rest, else: [{:sequential, more} | rest]
        state = %{state | turn: %{state.turn | segments: segments, active_segment: [call["id"]]}}
        state |> launch_call(call) |> finish_launch()

      {:sequential, []} ->
        act(:launch_next, %{state | turn: %{state.turn | segments: rest}})
    end
  end

  defp act(:launch_next, state), do: state

  defp act({:ask, call}, %{turn: %{cancelled: false}} = state) do
    state = %{state | turn: %{state.turn | pending: state.turn.pending ++ [call]}}
    state = gate_next(state)
    notify(state, "approval_requested", call)
    emit(state.id, :approval, call["name"])
    state
  end

  defp act(:reask, %{turn: %{cancelled: false, model_ref: nil, nudge: nudge}} = state),
    do: ask_model(state, nudge)

  # The journal is what a new core is told, as after a restart.
  defp act(:resume_core, %{turn: %{node_id: node_id} = lost} = state) do
    n = lost.n
    records = state.records |> Enum.reverse() |> Enum.filter(&(&1["turn"] == n))

    turn = %{
      new_turn(state.id, n, node_id)
      | effort: lost.effort,
        span: lost.span,
        cancelled: lost.cancelled,
        core_losses: lost.core_losses
    }

    resume_turn(%{state | turn: turn, outcomes: %{}}, records)
  end

  defp act({:close_turn, reason, completed}, %{turn: %{}} = state) do
    Core.close(state.turn.kernel)
    state = state |> stop_tasks() |> stop_model_task() |> stop_capacity_hold() |> ungate()
    n = state.turn.n

    if completed do
      entries = state.records |> Enum.filter(&(&1["turn"] == n)) |> Enum.reverse() |> public()
      on_node(state, :land, [entries])
    else
      on_node(state, :hold, [reason])
    end

    announce(state, n, reason, completed)

    _outcome =
      Hooks.after_turn(
        state.hooks,
        context(state),
        %{reason: reason, completed: completed},
        state.observers
      )

    span_stop(state.turn.span, %{reason: reason, outcome: reason})
    state = compact(%{state | turn: nil, last_reason: reason, outcomes: %{}})
    if completed, do: start_gates(state)
    if starts_next?(state, reason), do: push(state, :maybe_start), else: state
  end

  # Left over from a turn that has ended or been cancelled.
  defp act(_stale, state), do: state

  # After a settled completed turn, run configured quality gates in a task so
  # the session is never held up; GateRunner records state and submits at most
  # one bounded continuation reminder.
  defp start_gates(%{gates: gates} = state) when gates != nil and gates != [] and gates != %{} do
    if GateRunner.configured?(state.id, gates: gates) do
      session_id = state.id
      workspace = state.workspace

      _ =
        Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
          GateRunner.after_turn(session_id, gates: gates, workspace: workspace)
        end)

      :ok
    else
      :ok
    end
  end

  defp start_gates(_state), do: :ok

  # What a kernel admits as it opens or at turn end: the explicit rules of
  # `CosmoHost.Agent.Admission`.
  defp opening(items, resume), do: Admission.opening(items, resume)

  defp kernel_mode("plan"), do: "plan"
  defp kernel_mode(_execute), do: "work"

  # A running turn holds its new mode from the next verdict on.
  defp send_mode(%{turn: %{kernel: kernel}} = state) when kernel != nil,
    do: push(state, {:event, "mode", %{"mode" => kernel_mode(state.mode)}})

  defp send_mode(state), do: state

  # Records are newest first.
  defp last_on_result?(records),
    do: match?(%{"kind" => "tool_result"}, Enum.find(records, &(&1["kind"] in @history)))

  # ------------------------------------------------------------------
  # The kernel

  defp feed(%{turn: turn} = state, type, body) do
    case Frame.encode(turn.seq, type, turn.run_id, body) do
      {:ok, payload} ->
        state = %{state | turn: %{turn | seq: turn.seq + 1}}

        case Core.frame(turn.kernel, payload) do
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

          {:error, :lost} ->
            core_lost(state)

          {:error, _reason} ->
            refused(state, type, "kernel_error")
        end

      {:error, :frame_too_large} ->
        refused(state, type, "frame_too_large")
    end
  end

  # The core's process ended under the turn. What must reach the journal still
  # does; what was meant for that core is dropped, and a new one takes the turn
  # up from the journal.
  defp core_lost(state) do
    Logger.warning("agent #{state.id}: the turn core ended during turn #{state.turn_no}")
    # The request in flight is about to be cancelled.
    state = if state.turn.model_pid, do: dispatch_spent(state, :core_lost), else: state
    state = state |> stop_tasks() |> stop_model_task() |> stop_capacity_hold()
    Core.close(state.turn.kernel)
    losses = state.turn.core_losses + 1

    kept =
      state.actions
      |> :queue.to_list()
      |> Enum.filter(&(match?({:persist, _}, &1) or &1 in [:prepare, :release, :maybe_start]))

    state = %{
      state
      | actions: :queue.from_list(kept),
        turn: %{
          state.turn
          | kernel: nil,
            core_losses: losses,
            call_order: [],
            pending_outcomes: %{},
            segments: [],
            active_segment: []
        }
    }

    if losses > @max_core_losses do
      error = "the turn core ended #{losses} times"
      state = %{state | turn: %{state.turn | error: error}}
      end_turn(state, "kernel_lost", false)
    else
      push(state, :resume_core)
    end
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
    # A replayed reply that was journalled before the restart is not written twice.
    {rows, state} =
      if state.turn.recorded and Enum.any?(rows, &(&1["row"] == "assistant")) do
        {Enum.reject(rows, &(&1["row"] == "assistant")),
         %{state | turn: %{state.turn | recorded: false}}}
      else
        {rows, state}
      end

    persist =
      case rows do
        [] -> []
        rows -> [{:persist, Enum.flat_map(rows, &journal_row(&1, state))}]
      end

    push_front(state, persist ++ [{:event, "journal.ack", %{"n" => n}}])
  end

  # The reply of a replay is the host's: the calls that waited, then what queued.
  defp effect("model.request", %{"call" => call}, %{turn: %{replay: calls}} = state)
       when calls != nil do
    state = %{state | turn: %{state.turn | calls: call, replay: nil}}

    if state.turn.cancelled do
      state
    else
      state = push(state, {:event, "model.done", %{"stop" => "tool_use", "calls" => calls}})
      Enum.reduce(ready(state.queue), state, &push(&2, {:input, &1["id"]}))
    end
  end

  defp effect("model.request", %{"call" => call, "nudge" => nudge}, state) do
    state = %{state | turn: %{state.turn | calls: call}}
    if state.turn.cancelled, do: state, else: ask_model(state, nudge)
  end

  # While draining nothing starts: the calls recover as not executed.
  defp effect("tool.execute", %{"calls" => calls}, state) do
    if state.turn.cancelled or draining?(state) do
      state
    else
      {calls, state} = normalize_calls(calls, state)

      started =
        Enum.map(calls, fn call ->
          started_entry(call, state.turn.rewritten, state.turn.intents[call["id"]])
        end)

      segments = ToolPlanner.plan(calls, planner_context(state))
      call_order = state.turn.call_order ++ Enum.map(calls, & &1["id"])

      state = %{
        state
        | turn: %{
            state.turn
            | call_order: call_order,
              segments: state.turn.segments ++ segments
          }
      }

      push_front(state, [{:persist, started}, :launch_next])
    end
  end

  defp effect("tool.interrupt", %{"id" => id}, state) do
    case Enum.find(state.turn.tasks, fn {_ref, task} -> task.id == id end) do
      nil ->
        state

      {ref, task} ->
        stop_task(ref, task)
        span_stop(task.span, %{ok: false, outcome: "interrupted"})
        state = %{state | turn: %{state.turn | tasks: Map.delete(state.turn.tasks, ref)}}
        finish_call(state, task, false, "interrupted: new input arrived")
    end
  end

  defp effect("approval.request", %{"id" => id} = call, state) do
    if state.turn.cancelled do
      state
    else
      state = remember_intent(state, id, call["args"])
      call = Map.put(call, "args", ToolPlanner.strip_intent(call["args"]))

      call =
        case state.turn.reasons do
          %{^id => reason} -> Map.put(call, "reason", reason)
          _ -> call
        end

      tool = Tools.lookup(state.turn.tools, call["name"])
      guardian = guardian_check(state, id, call["name"], tool, call["args"], call["reason"])

      case guardian do
        {:deny, why} ->
          reason = "guardian denied it: " <> why
          state = denied(state, id, reason)
          entry = %{"kind" => "approval_answer", "id" => id, "approved" => false}

          state =
            state
            |> push({:persist, [entry]})
            |> push({:event, "approval.answer", %{"id" => id, "approved" => false}})

          case count_denial(state, id) do
            {:cont, state} -> state
            {:trip, state} -> hard_stop(state, reason)
          end

        {:ask, why} ->
          reason =
            case call["reason"] do
              nil -> "guardian asks: " <> why
              existing -> "guardian asks: " <> why <> " (" <> existing <> ")"
            end

          ask(state, Map.put(call, "reason", reason))

        _allow_or_none ->
          ask(state, call)
      end
    end
  end

  # The kernel hears the cancel next and ends the turn from the hook it waits on.
  defp effect("hook.invoke", _body, %{turn: %{cancelled: true}} = state), do: state

  # No model is asked for a replayed reply, so no guard is asked about it.
  defp effect("hook.invoke", %{"point" => "before_model"}, %{turn: %{replay: calls}} = state)
       when calls != nil,
       do: hook_result(state, %{"stop" => false})

  defp effect("hook.invoke", %{"point" => "before_model"}, state) do
    case Hooks.before_model(state.hooks, context(state), state.observers) do
      :cont ->
        hook_result(state, %{"stop" => false})

      {:stop, reason} ->
        hook_result(%{state | turn: %{state.turn | error: reason}}, %{"stop" => true})
    end
  end

  # The kernel asks after every step; only a reply without calls and with no
  # input waiting would end the turn, so only then may a guard send the model
  # back. That needs a model call and budget left, else the nudge would turn a
  # finished turn into a stopped one.
  defp effect("hook.invoke", %{"point" => "stop"}, state) do
    context = context(state)

    with true <- stopping?(state) and ready(state.queue) == [],
         true <- state.turn.calls < max_model_calls(state),
         true <- nudges_used(state) < stop_nudge_limit(state),
         :cont <- Hooks.before_model(state.hooks, context, state.observers),
         {:continue, note, guard} when length(state.queue) < @max_queued <-
           Hooks.stop(stop_hooks(state), context, state.observers) do
      id = new_id("in-nudge-")
      entry = Map.put(queued(id, "continuation", "runtime", note), "guard", guard)

      push_front(state, [
        {:persist, [entry]},
        {:feed, id},
        {:event, "hook.result", %{"stop" => false}}
      ])
    else
      _ -> hook_result(state, %{"stop" => false})
    end
  end

  defp effect("hook.invoke", %{"point" => "before_tool"} = body, state) do
    %{"id" => id, "name" => name, "args" => raw_args} = body
    state = remember_intent(state, id, raw_args)
    args = ToolPlanner.strip_intent(raw_args)
    tool = Tools.lookup(state.turn.tools, name)
    call = %{id: id, name: name, args: args, class: tool && tool.class}

    verdict =
      cond do
        MapSet.member?(state.turn.redacted, id) ->
          {:deny, "arguments were redacted"}

        MapSet.member?(state.turn.refused, id) ->
          {:deny, "the operator rejected it"}

        true ->
          case Hooks.before_tool(state.hooks, call, context(state), state.observers) do
            # What the operator was asked about before a restart is asked about again.
            {:allow, new_args} ->
              if MapSet.member?(state.turn.asked, id),
                do: {:ask, "asked before the host restarted", new_args},
                else: {:allow, new_args}

            other ->
              other
          end
      end

    guardian? = match?({:ask, _, _}, verdict) and state.guardian != nil

    {verdict, state} =
      case verdict do
        {:ask, reason, new_args} when state.guardian != nil ->
          case guardian_check(state, id, name, tool, new_args, reason) do
            {:allow, _why} ->
              if tool && tool.decision == "allow" && tool.class != "external" &&
                   (state.mode != "plan" or Policy.runs_in_plan?(tool.class, name)) do
                {{:allow, new_args}, state}
              else
                {{:ask, reason, new_args}, state}
              end

            {:ask, why} ->
              {{:ask, "guardian asks: " <> why <> " (" <> reason <> ")", new_args}, state}

            {:deny, why} ->
              {{:deny, "guardian denied it: " <> why}, state}
          end

        other ->
          {other, state}
      end

    state =
      case verdict do
        {:deny, _reason} -> state
        {:allow, new_args} -> decided(state, id, args, new_args)
        {:ask, _reason, new_args} -> decided(state, id, args, new_args)
      end

    case verdict do
      {:allow, new_args} ->
        state = if reset_after_allow?(tool), do: reset_denials(state), else: state
        hook_result(state, verdict(id, args, new_args))

      {:deny, reason} ->
        state = denied(state, id, reason)

        count? =
          guardian? or MapSet.member?(state.turn.refused, id) or
            policy_deny?(state, call, reason)

        if count? do
          case count_denial(state, id) do
            {:cont, state} -> hook_result(state, %{"id" => id, "stop" => true})
            {:trip, state} -> hard_stop(state, reason)
          end
        else
          hook_result(state, %{"id" => id, "stop" => true})
        end

      {:ask, reason, new_args} ->
        # The kernel never allows an external action outright: it asks for that one itself.
        # Nor does it ask about what plan mode or the operator's rules refuse.
        if tool && tool.decision == "allow" && tool.class != "external" &&
             (state.mode != "plan" or Policy.runs_in_plan?(tool.class, name)) do
          ask(state, %{
            "id" => id,
            "name" => name,
            "args" => new_args,
            "reason" => reason,
            "hook" => true,
            "rewritten" => new_args != args
          })
        else
          # The kernel asks, or refuses, on its own; the reason goes with its question.
          reasons = Map.put(state.turn.reasons, id, reason)
          state = %{state | turn: %{state.turn | reasons: reasons}}
          hook_result(state, verdict(id, args, new_args))
        end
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

  # A call a guard rewrote says what ran: nothing else tells it from what was asked.
  defp started_entry(%{"id" => id, "args" => args}, rewritten, intent) do
    entry = %{"kind" => "started", "id" => id}
    entry = if MapSet.member?(rewritten, id), do: Map.put(entry, "args", args), else: entry
    if is_binary(intent), do: Map.put(entry, "intent", intent), else: entry
  end

  defp row(%{"row" => "input", "id" => id, "lane" => lane, "source" => source}, state) do
    item = Enum.find(state.queue, &(&1["id"] == id))

    entry = %{
      "kind" => "input",
      "id" => id,
      "lane" => lane,
      "source" => source,
      "content" => item["content"]
    }

    if item["effort"], do: Map.put(entry, "effort", item["effort"]), else: entry
  end

  defp row(%{"row" => "assistant", "calls" => calls}, state),
    do: %{"kind" => "assistant", "text" => state.turn.reply_text, "calls" => calls}

  # A tool result too large for the journal spills to a reference
  # (A-07): its spill record is journalled beside it.

  defp row(%{"row" => "result", "id" => id, "name" => name, "status" => status} = row, state) do
    outcome = state.outcomes[id] || %{}
    status = outcome["status"] || status
    why = outcome["why"] || row["why"]
    row = Map.put(row, "why", why)

    content =
      case {why, state.turn.denials} do
        {"denied", %{^id => reason}} ->
          if MapSet.member?(state.turn.redacted, id),
            do: "not executed: " <> reason,
            else: "not executed: denied — " <> reason

        {why, _} ->
          result_content(status, why, outcome["content"])
      end

    entry = %{
      "kind" => "tool_result",
      "id" => id,
      "name" => name,
      "status" => status,
      "content" => content
    }

    entry =
      case outcome do
        %{"verify" => verify} -> Map.put(entry, "verify", verify)
        _ -> entry
      end

    entry =
      case outcome do
        %{"intent" => intent} when is_binary(intent) -> Map.put(entry, "intent", intent)
        _ -> entry
      end

    entry = if row["why"], do: Map.put(entry, "why", row["why"]), else: entry
    BlobStore.maybe_externalize(entry)
  end

  defp row(%{"row" => "note", "reason" => reason}, _state),
    do: %{"kind" => "note", "reason" => reason}

  defp result_content(status, _why, output) when status in ["ok", "failed"] and output != nil,
    do: output

  defp result_content(status, _why, output)
       when is_binary(output) and
              status not in ["not_executed", "may_have_had_effects", "unknown"],
       do: output

  defp result_content("not_executed", why, _output), do: "not executed: " <> why

  defp result_content("may_have_had_effects", _why, _output),
    do: "cancelled while running; it may have had effects"

  defp result_content("unknown", _why, _output),
    do: "interrupted by a restart; the outcome is unknown"

  defp result_content(status, _why, _output), do: status <> ": the output was not recorded"

  # ------------------------------------------------------------------
  # Hooks and approvals

  defp context(state) do
    n = state.turn.n
    turn_records = state.records |> Enum.take_while(&(&1["turn"] == n)) |> Enum.reverse()

    %{
      session_id: state.id,
      turn: n,
      kind: state.kind,
      branch: state.branch,
      depth: state.depth,
      mode: state.mode,
      turn_records: turn_records,
      usage: %{"turn" => turn_usage(turn_records, n), "session" => state.usage},
      plan: state.plan,
      nudged: for(%{"guard" => guard} <- turn_records, into: MapSet.new(), do: guard),
      tools: state.tools,
      budgets: budgets(state),
      elapsed_ms: elapsed_ms(turn_records),
      jobs: owed_jobs(state),
      subagents: owed_subagents(state)
    }
  end

  defp journal_row(row, state) do
    case Spill.maybe_spill(row(row, state)) do
      {entry, nil} -> [entry]
      {entry, spill_record} -> [entry, spill_record]
    end
  end

  defp budgets(state) do
    configured = Map.new(Application.get_env(:cosmo_host, :agent_budgets) || [])
    Map.merge(configured, state.budgets)
  end

  # Work the session still owes: jobs the journal says were started and the
  # runner no longer holds (lost, or an end never delivered), plus pending job
  # inbox notices. A job the runner still holds is live, not owed.
  defp owed_jobs(state) do
    open = state.records |> Enum.reverse() |> CosmoHost.Agent.Reviver.open_jobs()

    live =
      case CosmoHost.Agent.Jobs.known(state.id) do
        {:ok, ids} -> MapSet.new(ids)
        _error -> MapSet.new()
      end

    owed = Enum.reject(open, &MapSet.member?(live, &1))
    pending = for %{"type" => "job"} = notice <- state.inbox, do: notice["job_id"] || notice["id"]
    Enum.uniq(owed ++ pending)
  end

  defp owed_subagents(state) do
    receipts =
      state.records
      |> Enum.reverse()
      |> DelegationReceipts.receipts()
      |> Enum.filter(&(&1["status"] == "started"))
      |> Enum.map(& &1["child_id"])

    pending =
      for %{"type" => "subagent"} = notice <- state.inbox,
          do: notice["child_id"] || notice["id"]

    Enum.uniq(receipts ++ pending)
  end

  # Ordered stop gates: the configured hooks first, then the owed-work gates.
  defp stop_hooks(state), do: Enum.uniq(state.hooks ++ @builtin_stop_gates)

  defp nudges_used(state) do
    n = if state.turn, do: state.turn.n, else: state.turn_no
    Enum.count(state.records, &(&1["turn"] == n and Map.has_key?(&1, "guard")))
  end

  defp stop_nudge_limit(state) do
    configured =
      state.max_stop_nudges ||
        Application.get_env(:cosmo_host, :agent_max_stop_nudges, @default_max_stop_nudges)

    if is_integer(configured) and configured >= 0,
      do: configured,
      else: @default_max_stop_nudges
  end

  # What planning one input may spend: a turn's limit, within what is left of
  # the session's; nil when neither is set.
  defp planning_tokens(state) do
    budgets = budgets(state)
    spent = state.usage["input"] + state.usage["output"]

    left =
      if limit = budgets[:max_session_tokens],
        do: max(limit - spent, 0)

    [budgets[:max_turn_tokens], left]
    |> Enum.filter(&is_integer/1)
    |> Enum.min(fn -> nil end)
  end

  defp elapsed_ms(turn_records) do
    with %{"at" => at} <- Enum.find(turn_records, &(&1["kind"] == "turn_start")),
         {:ok, started, _} <- DateTime.from_iso8601(at) do
      max(DateTime.diff(DateTime.utc_now(), started, :millisecond), 0)
    else
      _ -> 0
    end
  end

  defp hook_result(state, body), do: push_front(state, [{:event, "hook.result", body}])

  defp stopping?(%{turn: %{n: n}, records: records}) do
    case Enum.find(records, &(&1["kind"] == "assistant" and &1["turn"] == n)) do
      %{"calls" => [_ | _]} -> false
      _ -> true
    end
  end

  # The kernel matches a `before_tool` answer to its call by id.
  defp verdict(id, args, args), do: %{"id" => id, "stop" => false}
  defp verdict(id, _args, rewritten), do: %{"id" => id, "stop" => false, "args" => rewritten}

  defp decided(state, id, args, args), do: put_in(state.turn.decided[id], args)

  defp decided(state, id, _asked, args) do
    state = put_in(state.turn.decided[id], args)
    update_in(state.turn.rewritten, &MapSet.put(&1, id))
  end

  defp denied(state, id, reason),
    do: %{state | turn: %{state.turn | denials: Map.put(state.turn.denials, id, reason)}}

  defp count_denial(
         %{turn: %{denial_counted: counted, denials_streak: streak} = turn} = state,
         id
       ) do
    if MapSet.member?(counted, id) do
      {:cont, state}
    else
      streak = streak + 1

      turn = %{
        turn
        | denials_streak: streak,
          denial_counted: MapSet.put(counted, id)
      }

      state = %{state | turn: turn}

      if streak >= state.denial_breaker,
        do: {:trip, state},
        else: {:cont, state}
    end
  end

  defp count_denial(state, _id), do: {:cont, state}

  defp reset_denials(%{turn: %{} = turn} = state),
    do: %{state | turn: %{turn | denials_streak: 0}}

  # A declared ask call or an external action still waits for the operator's
  # answer; only a call that is really allowed resets the streak.
  defp reset_after_allow?(%{decision: decision, class: class}) do
    decision != "ask" and class != "external"
  end

  defp reset_after_allow?(_tool), do: false

  defp hard_stop(state, reason) do
    threshold = state.denial_breaker
    count = state.turn.denials_streak

    text =
      "hard stop: #{count} consecutive tool denials reached the limit of #{threshold}; " <>
        "the last denial: #{reason}"

    unadmitted = Enum.map(state.queue, & &1["id"])

    turn_end = %{
      "kind" => "turn_end",
      "reason" => "denial_breaker",
      "completed" => false,
      "unadmitted" => unadmitted,
      "detail" => text
    }

    note = %{"kind" => "note", "reason" => text}

    state = %{state | turn: %{state.turn | error: text, denial_tripped: true}}

    notify(state, "hard_stopped", %{
      "reason" => text,
      "denials" => count,
      "threshold" => threshold
    })

    emit(state.id, :hard_stopped, SecretVault.protect(state.secret_vault, text))

    state
    |> push({:persist, [note, turn_end]})
    |> push({:close_turn, "denial_breaker", false})
  end

  defp policy_deny?(%{turn: %{}} = state, call, reason) do
    case Policy.decide(call, state.mode) do
      {:deny, same} -> same == reason
      _other -> false
    end
  end

  defp guardian_check(state, id, name, tool, args, reason) do
    if state.guardian do
      call = %{id: id, name: name, args: args, class: tool && tool.class, reason: reason}
      context = %{session_id: state.id, turn: state.turn.n, mode: state.mode, reason: reason}
      verdict = Guardian.check(state.guardian, call, context)
      {kind, why} = verdict

      notify(state, "guardian_verdict", %{
        "id" => id,
        "name" => name,
        "verdict" => to_string(kind),
        "reason" => why
      })

      verdict
    else
      nil
    end
  end

  # Durable before the operator sees it, so that a restart can say what was waiting.
  defp ask(state, call) do
    fields = ["id", "name", "args", "reason", "hook"]
    asked = Map.merge(%{"kind" => "approval"}, Map.take(call, fields))
    push_front(state, [{:persist, [asked]}, {:ask, call}])
  end

  defp answer_kernel(state, %{"id" => id} = call, approved) do
    state =
      if approved do
        state
      else
        why = if call["reason"], do: ": " <> call["reason"], else: ""
        denied(state, id, "the operator rejected it" <> why)
      end

    case call do
      %{"hook" => true, "args" => args, "rewritten" => rewritten} ->
        body = %{"id" => id, "stop" => not approved}
        body = if rewritten, do: Map.put(body, "args", args), else: body
        push(state, {:event, "hook.result", body})

      _ ->
        push(state, {:event, "approval.answer", %{"id" => id, "approved" => approved}})
    end
  end

  # ------------------------------------------------------------------
  # Inputs and their preparation

  defp queued(id, lane, source, content) do
    %{
      "kind" => "queued",
      "id" => id,
      "lane" => lane,
      "source" => source,
      "content" => Frame.cap_input(content),
      "version" => 1
    }
  end

  defp submitted(state, input_id) do
    action = if state.turn, do: {:input, input_id}, else: :maybe_start
    state |> push(action) |> push(:prepare)
  end

  defp keyed_input(records, key) do
    Enum.find_value(records, fn
      %{"kind" => "queued", "key" => ^key, "id" => id} ->
        id

      %{"kind" => "queued", "notice_keys" => keys, "id" => id} when is_list(keys) ->
        if key in keys, do: id

      _ ->
        nil
    end)
  end

  # ------------------------------------------------------------------
  # Inbox and cancel requeue

  defp inbox_notice_call(state, notice) do
    case Inbox.normalize(notice) do
      {:ok, attrs} ->
        notice_record = Inbox.new(attrs)

        case ensure_inbox_notice(state, notice_record) do
          {:ok, state, _delivered} ->
            case deliver_pending_sync(state) do
              {:ok, state, ids} ->
                {:reply, {:ok, %{"input_ids" => ids}}, state, {:continue, :drain}}

              {:error, reason, state} ->
                {:reply, {:error, reason}, state}
            end

          {:error, reason, state} ->
            {:reply, {:error, reason}, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  defp inbox_flush_call(state) do
    case deliver_pending_sync(state) do
      {:ok, state, ids} ->
        {:reply, {:ok, %{"input_ids" => ids}}, state, {:continue, :drain}}

      {:error, reason, state} ->
        {:reply, {:error, reason}, state}
    end
  end

  defp reply_delivered(state) do
    case deliver_pending_sync(state) do
      {:ok, state, _ids} -> {:reply, :ok, state, {:continue, :drain}}
      {:error, reason, state} -> {:reply, {:error, reason}, state}
    end
  end

  defp ensure_inbox_notice(state, notice) do
    key = notice["key"]
    id = if key != nil, do: keyed_input(state.records, key)

    cond do
      id != nil ->
        {:ok, state, id}

      key != nil and Enum.any?(state.inbox, &(&1["key"] == key)) ->
        {:ok, state, nil}

      true ->
        case record(state, [notice]) do
          {:ok, state} -> {:ok, state, nil}
          {{:error, _reason}, state} -> {:error, :journal_unavailable, state}
        end
    end
  end

  defp deliver_pending_sync(state) do
    case deliver_pending(state) do
      {:ok, state, actions, ids} -> {:ok, push_front(state, actions), ids}
      {:error, reason, state} -> {:error, reason, state}
    end
  end

  defp deliver_pending(state) do
    pending = state.inbox
    capacity = @max_queued - length(state.queue)

    cond do
      pending == [] ->
        {:ok, state, [], []}

      capacity <= 0 ->
        {:error, :queue_full, state}

      true ->
        notices = Enum.take(pending, capacity)

        {entries, ids} =
          case Inbox.delivery(notices, inbox_threshold(state)) do
            {:coalesced, batch} -> coalesced_entries(batch)
            {:inline, batch} -> inline_entries(batch)
          end

        ack = Inbox.ack_entries(notices)

        case record(state, entries ++ ack) do
          {:ok, state} ->
            {:ok, state, input_actions(state, ids), ids}

          {{:error, _reason}, state} ->
            {:error, :journal_unavailable, state}
        end
    end
  end

  defp coalesced_entries(notices) do
    id = new_id("in-")
    content = Inbox.coalesce(notices)

    entry =
      queued(id, "continuation", "runtime", content)
      |> Map.merge(%{
        "coalesced" => true,
        "notices" => Enum.map(notices, & &1["id"])
      })

    keys = notices |> Enum.map(& &1["key"]) |> Enum.reject(&is_nil/1)
    entry = if keys == [], do: entry, else: Map.put(entry, "notice_keys", keys)

    {[entry], [id]}
  end

  defp inline_entries(notices) do
    {entries, ids} =
      Enum.map_reduce(notices, [], fn notice, ids ->
        id = new_id("in-")
        lane = notice["lane"] || "continuation"
        source = notice["source"] || "runtime"
        entry = queued(id, lane, source, notice["content"])

        entry = if key = notice["key"], do: Map.put(entry, "key", key), else: entry

        entry =
          if effort = notice["effort"],
            do: Map.put(entry, "effort", effort),
            else: entry

        entry =
          if original = notice["original"],
            do: Map.put(entry, "original", Frame.cap_input(original)),
            else: entry

        entry = if meta = notice["meta"], do: Map.put(entry, "meta", meta), else: entry
        {entry, [id | ids]}
      end)

    {entries, Enum.reverse(ids)}
  end

  defp input_actions(_state, []), do: []
  defp input_actions(%{turn: nil}, _ids), do: [:maybe_start, :prepare]

  defp input_actions(_state, ids),
    do: Enum.map(ids, &{:input, &1}) ++ [:prepare]

  defp inbox_threshold(state),
    do: Inbox.threshold(inbox_threshold: state.inbox_threshold)

  defp requeue_record(state),
    do: requeue_entry(InputQueue.requeue_order(state.queue, sent_ids(state)))

  defp requeue_record(state, exclude) do
    queue = Enum.reject(state.queue, &(&1["id"] == exclude))

    queue
    |> InputQueue.requeue_order(sent_ids(state))
    |> requeue_entry()
  end

  defp requeue_entry([]), do: []

  defp requeue_entry(queue) do
    [%{"kind" => "requeued", "entries" => InputQueue.requeue_entries(queue)}]
  end

  defp sent_ids(%{turn: %{sent: sent}}), do: sent
  defp sent_ids(_state), do: MapSet.new()

  # ------------------------------------------------------------------
  # Cancel, retry and halt

  # Takes a queued input back. One the kernel already holds cannot be removed
  # from it, so the turn is cancelled with it. The versioned call needs the
  # caller's expected version and answers with the withdrawn entry's new
  # version; the legacy call keeps answering `:ok`.
  defp withdraw(state, id), do: withdraw(state, id, nil)

  defp withdraw(state, id, expected_version) do
    case find_queue_item(state, id, expected_version) do
      {:ok, item, _index} ->
        version = item["version"] || 1

        held? =
          state.turn != nil and not state.turn.cancelled and
            MapSet.member?(state.turn.sent, id)

        # Only an input being planned holds others back. Those that waited through a
        # failed turn still do: they are started by a submit or a retry.
        release? =
          item["prepare"] and (state.turn != nil or not failure_hold?(state, id))

        new_version = version + 1
        entries = [%{"kind" => "withdrawn", "id" => id, "version" => new_version}]

        entries =
          if held?,
            do: entries ++ [%{"kind" => "cancel"} | requeue_record(state, id)],
            else: entries

        case record(state, entries) do
          {:ok, state} ->
            notify(state, "withdrawn", %{"input_id" => id, "version" => new_version})
            state = drop_prep(state, [id])

            state =
              cond do
                held? -> cancel_turn(state)
                release? -> push(state, :release)
                true -> state
              end

            reply =
              if expected_version == nil,
                do: :ok,
                else: {:ok, Map.put(item, "version", new_version)}

            {:reply, reply, push(state, :prepare), {:continue, :drain}}

          {error, state} ->
            {:reply, error, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  defp update_input(state, id, expected_version, changes) do
    with {:ok, changes} <- normalize_changes(changes),
         {:ok, item, _index} <- find_queue_item(state, id, expected_version) do
      if admitted?(state, id) do
        {:reply, {:error, :already_admitted}, state}
      else
        version = item["version"] || 1
        changes = apply_preparation(state, item, changes)
        new_version = version + 1

        entry = %{
          "kind" => "input_updated",
          "id" => id,
          "version" => new_version,
          "changes" => changes
        }

        case record(state, [entry]) do
          {:ok, state} ->
            state = if state.prep && state.prep.id == id, do: drop_prep(state, [id]), else: state
            updated = Enum.find(state.queue, &(&1["id"] == id))
            {:reply, {:ok, updated}, push(state, :prepare), {:continue, :drain}}

          {error, state} ->
            {:reply, error, state}
        end
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  defp reorder_input(state, id, expected_version, position, promote?) do
    cond do
      not promote? and not (is_integer(position) and position >= 0) ->
        {:reply, {:error, :invalid_position}, state}

      true ->
        case find_queue_item(state, id, expected_version) do
          {:ok, item, _index} ->
            if admitted?(state, id) do
              {:reply, {:error, :already_admitted}, state}
            else
              version = item["version"] || 1
              new_version = version + 1
              kind = if promote?, do: "input_promoted", else: "input_reordered"

              entry = %{
                "kind" => kind,
                "id" => id,
                "version" => new_version,
                "position" => if(promote?, do: 0, else: position)
              }

              case record(state, [entry]) do
                {:ok, state} ->
                  updated = Enum.find(state.queue, &(&1["id"] == id))
                  {:reply, {:ok, updated}, state}

                {error, state} ->
                  {:reply, error, state}
              end
            end

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  defp find_queue_item(state, id, expected_version) do
    item = Enum.find(state.queue, &(&1["id"] == id))
    version = if item, do: item["version"] || 1

    cond do
      item == nil ->
        {:error, :not_queued}

      expected_version != nil and not valid_version?(expected_version) ->
        {:error, :invalid_version}

      expected_version != nil and expected_version != version ->
        {:error, {:stale_version, version}}

      true ->
        {:ok, item, 0}
    end
  end

  defp valid_version?(version), do: is_integer(version) and version >= 1

  defp admitted?(state, id),
    do:
      state.turn != nil and not state.turn.cancelled and
        MapSet.member?(state.turn.sent, id)

  defp normalize_changes(changes) when is_list(changes),
    do: changes |> Map.new(fn {key, value} -> {to_string(key), value} end) |> normalize_changes()

  defp normalize_changes(changes) when is_map(changes) do
    changes =
      for {key, value} <- changes, into: %{} do
        {to_string(key), value}
      end

    allowed = ["content", "effort", "meta", "original"]
    content? = Map.has_key?(changes, "content")
    content = changes["content"]

    cond do
      map_size(changes) == 0 ->
        {:error, :invalid_changes}

      Enum.any?(Map.keys(changes), &(&1 not in allowed)) ->
        {:error, :invalid_changes}

      content? and (not is_binary(content) or content == "" or not String.valid?(content)) ->
        {:error, :invalid_content}

      true ->
        validate_change_values(changes)
    end
  end

  defp normalize_changes(_changes), do: {:error, :invalid_changes}

  defp validate_change_values(changes) do
    cond do
      Map.has_key?(changes, "effort") and
          changes["effort"] not in [nil | Map.keys(@efforts)] ->
        {:error, :invalid_effort}

      Map.has_key?(changes, "meta") and changes["meta"] != nil and
          not is_map(changes["meta"]) ->
        {:error, :invalid_changes}

      Map.has_key?(changes, "original") and
          not (changes["original"] == nil or is_binary(changes["original"])) ->
        {:error, :invalid_changes}

      true ->
        {:ok, changes}
    end
  end

  defp apply_preparation(state, item, %{"content" => content} = changes) do
    prepare? = item["source"] == "operator" and state.preparation.needed?(content)

    changes
    |> Map.put("content", Frame.cap_input(content))
    |> Map.put("prepare", prepare?)
  end

  defp apply_preparation(_state, _item, changes), do: changes

  # Whether an input other than `id` was queued before a turn that ended holding
  # the queue (`starts_next?/2`). Records are newest first.
  defp failure_hold?(%{last_reason: reason} = state, id) when reason in @holding_reasons do
    waiting = for %{"id" => other} <- state.queue, other != id, into: MapSet.new(), do: other

    state.records
    |> Enum.drop_while(&(&1["kind"] != "turn_end"))
    |> Enum.any?(&(&1["kind"] == "queued" and MapSet.member?(waiting, &1["id"])))
  end

  defp failure_hold?(_state, _id), do: false

  # A running turn starts afresh with the new provider: a parked one asks it at
  # once, and a request still in line for the old one is made again.
  defp moved(%{turn: nil} = state), do: state

  defp moved(state) do
    turn = %{
      state.turn
      | attempt: 0,
        outage_since: nil,
        capacity_since: nil,
        redispatched: 0,
        reasks: 0
    }

    state = %{state | turn: turn}

    cond do
      turn.quota_parked != nil ->
        state = %{
          state
          | turn: %{
              turn
              | quota_parked: nil,
                quota_reset_at_ms: nil,
                held_reason: nil,
                held_since: nil,
                capacity_held: false
            }
        }

        on_node(state, :resume, [])
        state = push(state, {:persist, [%{"kind" => "quota_resume", "turn" => turn.n}]})
        push(state, :reask)

      turn.capacity_timer != nil ->
        Process.cancel_timer(turn.capacity_timer)
        timer = Process.send_after(self(), {:capacity_retry, turn.n}, 0)
        put_in(state.turn.capacity_timer, timer)

      turn.model_pid != nil and turn.model_provider != state.provider and
          Slots.queued(turn.model_pid) != nil ->
        state |> stop_model_task() |> ask_model(turn.nudge)

      true ->
        state
    end
  end

  defp cancel_turn(state) do
    state = state |> stop_tasks() |> stop_model_task() |> stop_capacity_hold() |> ungate()

    {state, actions} = flush_pending_outcomes(state)

    turn = %{
      state.turn
      | cancelled: true,
        model_ref: nil,
        call_order: [],
        pending_outcomes: %{},
        segments: [],
        active_segment: []
    }

    state = push(%{state | turn: turn}, {:event, "cancel", %{}})
    if actions == [], do: state, else: push_front(state, actions)
  end

  defp drop_prep(%{prep: %{id: id, ref: ref} = prep} = state, dropped) when ref != nil do
    if id in dropped do
      Process.cancel_timer(prep.timer)
      stop_task(ref, prep)
      %{state | prep: nil}
    else
      state
    end
  end

  defp drop_prep(state, _dropped), do: state

  # The runtime asks again for what a turn that did not complete was doing.
  defp retry_ended(state) do
    case Enum.find(state.records, &(&1["kind"] == "turn_end")) do
      %{"completed" => false, "turn" => n} = ended ->
        input_id = new_id("in-")
        content = "Retry: the previous turn ended: " <> last_error(ended)
        entry = queued(input_id, "continuation", "runtime", content)

        # The operator's words still set the retried turn's effort.
        entry =
          case asked_in(state.records, n) do
            nil -> entry
            original -> Map.put(entry, "original", original)
          end

        case record(state, [entry]) do
          {:ok, state} ->
            state = submitted(state, input_id)
            {:reply, {:ok, %{"input_id" => input_id}}, state, {:continue, :drain}}

          {error, state} ->
            {:reply, error, state}
        end

      _ ->
        {:reply, {:error, :nothing_to_retry}, state}
    end
  end

  defp asked_in(records, turn) do
    admitted =
      for %{"kind" => "input", "turn" => ^turn, "id" => id} <- records,
          into: MapSet.new(),
          do: id

    Enum.find_value(records, fn
      %{"kind" => "queued", "id" => id} = entry ->
        if MapSet.member?(admitted, id),
          do: entry["original"] || (entry["source"] == "operator" && entry["content"]) || nil

      _ ->
        nil
    end)
  end

  # ------------------------------------------------------------------
  # Background jobs

  defp job_recorded?(state, id, kinds),
    do: Enum.any?(state.records, &(&1["id"] == id and &1["kind"] in kinds))

  # The end and the notice that tells of it are one append: told once or not at all.
  defp end_job(state, id, content) do
    ended = %{"kind" => "job_end", "id" => id}

    case content do
      nil ->
        case record(state, [ended]) do
          {:ok, state} -> {:ok, state}
          {{:error, reason}, state} -> {:error, reason, state}
        end

      content ->
        notice =
          Inbox.notice("job", content, %{
            key: "job_end:" <> id,
            source: "runtime",
            lane: "continuation",
            job_id: id
          })

        case record(state, [ended, notice]) do
          {:ok, state} ->
            case deliver_pending_sync(state) do
              {:ok, state, _ids} -> {:ok, state}
              {:error, reason, state} -> {:error, reason, state}
            end

          {{:error, reason}, state} ->
            {:error, reason, state}
        end
    end
  end

  # A job the journal says is running and the runner does not hold was lost to
  # a restart, or its result never arrived. With no runner to ask, nothing is said.
  defp reconcile_jobs(state) do
    case state.records |> Enum.reverse() |> CosmoHost.Agent.Reviver.open_jobs() do
      [] ->
        state

      open ->
        # A runner that restarted no longer watches this process.
        CosmoHost.Agent.Jobs.watch(state.id)

        case CosmoHost.Agent.Jobs.known(state.id) do
          {:ok, held} -> Enum.reduce(open -- held, state, &lost_job/2)
          {:error, _} -> state
        end
    end
  end

  defp lost_job(id, state) do
    content =
      "Background job #{id} was lost (a restart, or its result was not delivered); " <>
        "its outcome is unknown."

    if length(state.queue) < @max_queued do
      ended = %{"kind" => "job_end", "id" => id}

      notice =
        Inbox.notice("job", content, %{
          key: "job_end:" <> id,
          source: "runtime",
          lane: "continuation",
          job_id: id
        })

      case record(state, [ended, notice]) do
        {:ok, state} ->
          # While work is already queued or running, keep the notice pending:
          # the owed-jobs guard raises it in this turn and it delivers later.
          if state.turn == nil and ready(state.queue) == [] do
            case deliver_pending_sync(state) do
              {:ok, state, _ids} -> state
              {:error, _reason, state} -> state
            end
          else
            state
          end

        {{:error, _reason}, state} ->
          state
      end
    else
      state
    end
  end

  # The inputs a turn may take now. While one is being planned, the operator's
  # later follow-ups wait behind it; steering, asides and the runtime's do not.
  defp ready(queue) do
    {before, held} = Enum.split_while(queue, &(!&1["prepare"]))

    before ++
      Enum.filter(held, fn item ->
        !item["prepare"] and
          (item["source"] == "runtime" or item["lane"] in ["steering", "aside"])
      end)
  end

  defp prepared(%{prep: %{id: id}} = state, content, note) do
    content =
      content ||
        without_plan(Enum.find(state.queue, &(&1["id"] == id))["content"], note)

    entry = %{"kind" => "prepared", "id" => id, "content" => Frame.cap_input(content)}
    entry = if note, do: Map.put(entry, "note", note), else: entry

    # `prep` is cleared when the entry is applied: until then, a stalled journal
    # must not let the same input be planned again.
    %{state | prep: %{state.prep | ref: nil}}
    |> push({:persist, [entry]})
    |> push(:release)
    |> push(:prepare)
  end

  defp without_plan(content, note),
    do: content <> "\n\n[no plan: " <> Words.fence(note) <> "]"

  # What is left of the turn's limit to the kernel that runs it now.
  defp max_model_calls(state), do: turn_limit(state) - state.turn.spent

  defp turn_limit(%{fixed_calls: false, turn: %{effort: effort}}) when effort != nil,
    do: Effort.budget(Map.fetch!(@efforts, effort))

  defp turn_limit(state), do: state.max_model_calls

  # The broadest of the operator's requests sets the turn's budget, else of
  # whatever the turn starts with.
  defp effort(%{fixed_calls: true}, _items), do: nil

  defp effort(_state, items) do
    asked =
      case Enum.filter(items, &(&1["source"] == "operator")) do
        [] -> items
        operator -> operator
      end

    asked
    |> Enum.map(&item_effort/1)
    |> Enum.max_by(&Effort.budget/1)
    |> Atom.to_string()
  end

  # An explicit effort on the input overrides what its words classify as.
  defp item_effort(%{"effort" => effort} = item) when is_binary(effort) do
    case Map.fetch(@efforts, effort) do
      {:ok, level} -> level
      :error -> Effort.classify(item["original"])
    end
  end

  defp item_effort(item), do: Effort.classify(item["original"])

  # ------------------------------------------------------------------
  # The model

  # While draining the model is not asked: the turn is taken up after the restart.
  defp ask_model(state, nudge) do
    if draining?(state), do: state, else: request_model(state, nudge)
  end

  defp request_model(state, nudge) do
    state = abandon_moved_dispatch(state)
    ref = make_ref()

    messages =
      state.records
      |> Enum.reverse()
      |> Compaction.messages(branch: state.branch)

    request = %{
      session_id: state.id,
      turn: state.turn.n,
      messages: messages,
      tools: state.tools,
      nudge: nudge,
      mode: state.mode,
      attempt: requests_spent(state),
      memory_snapshot: state.memory_snapshot,
      memory_snapshot_digest: state.memory_digest,
      # A turn's request is made again by the process that takes the turn up.
      # No one takes a child up after a restart: its dispatch is cancelled.
      resumable: state.kind != "child"
    }

    request =
      request
      |> put_model(state.model)
      |> put_cache_metadata()

    request =
      if state.kind == "child",
        do: Map.put(request, :incarnation, state.incarnation),
        else: request

    request =
      if state.turn.reasks > 0, do: Map.put(request, :correction, true), else: request

    request =
      case in_flight(state) do
        nil -> request
        id -> Map.put(request, :resume_dispatch_id, id)
      end

    request = SecretVault.protect(state.secret_vault, request)

    turn = %{
      state.turn
      | model_ref: ref,
        model_provider: state.provider,
        nudge: nudge,
        request_bytes: Compaction.size(messages),
        model_span: span_start(:model, span_meta(state, state.turn.n))
    }

    state = %{state | turn: turn}

    result =
      try do
        state.provider.request(request, self(), ref)
      rescue
        _ -> {:error, :provider_crash}
      catch
        _, _ -> {:error, :provider_crash}
      end

    case result do
      :ok -> await_model(state, nil)
      {:started, pid} -> await_model(state, pid)
      {:error, reason} -> model_failed(%{state | turn: %{state.turn | model_ref: nil}}, reason)
      _other -> model_failed(%{state | turn: %{state.turn | model_ref: nil}}, :provider_crash)
    end
  end

  defp put_model(request, model) when is_binary(model) and model != "",
    do: Map.put(request, :model, model)

  defp put_model(request, _model), do: request

  # Cacheable prefix metadata rides on the request; Muse ignores it.
  defp put_cache_metadata(request) do
    metadata = Prompt.cache_metadata(request)

    request
    |> Map.put(:cache_prefix_bytes, metadata.prefix_bytes)
    |> Map.put(:prompt_cache_key, metadata.prompt_cache_key)
  end

  # A dispatch left unsettled on a provider the session has moved from would run
  # on there: it is cancelled, without waiting for the bridge, and settled.
  defp abandon_moved_dispatch(state) do
    with %{"id" => id, "provider" => name} when is_binary(name) <-
           unsettled_dispatch(state.records),
         false <- name == Provider.name(state.provider),
         {:ok, old} <- Provider.resolve(name) do
      Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
        old.cancel_dispatch(id, "the session moved to another provider")
      end)

      dispatch_spent(state, :provider_switched)
    else
      _ -> state
    end
  end

  # The id of the dispatch this turn still waits for, if its provider is ours.
  defp in_flight(state) do
    provider = Provider.name(state.provider)

    case unsettled_dispatch(state.records) do
      %{"id" => id, "provider" => ^provider} -> id
      _ -> nil
    end
  end

  @doc false
  # The newest journalled dispatch of the last turn that no reply or failure
  # has settled. `records` is newest first.
  @spec unsettled_dispatch([map()]) :: map() | nil
  def unsettled_dispatch(records) do
    records
    |> Enum.find(fn
      %{"kind" => "usage"} = used -> not Map.get(used, "off_turn", false)
      %{"kind" => kind} -> kind in ["dispatch", "assistant", "dispatch_failed", "turn_start"]
    end)
    |> case do
      %{"kind" => "dispatch"} = dispatch -> dispatch
      _ -> nil
    end
  end

  # The dispatches of this turn that are over: a retry after one is a new request.
  defp requests_spent(%{turn: %{n: n}, records: records}) do
    records
    |> Enum.take_while(&(&1["turn"] == n))
    |> Enum.count(fn
      %{"kind" => "usage"} = used -> not Map.get(used, "off_turn", false)
      %{"kind" => kind} -> kind == "dispatch_failed"
    end)
  end

  defp model_timer(ref) do
    deadline = Application.get_env(:cosmo_host, :agent_model_deadline_ms, @model_deadline_ms)
    Process.send_after(self(), {:model_deadline, ref}, deadline)
  end

  defp await_model(state, pid) do
    timer = model_timer(state.turn.model_ref)
    monitor = pid && Process.monitor(pid)
    %{state | turn: %{state.turn | model_pid: pid, model_mon: monitor, model_timer: timer}}
  end

  defp clear_model_wait(%{turn: turn} = state) do
    if turn.model_mon, do: Process.demonitor(turn.model_mon, [:flush])
    if turn.model_timer, do: Process.cancel_timer(turn.model_timer)
    %{state | turn: %{turn | model_ref: nil, model_pid: nil, model_mon: nil, model_timer: nil}}
  end

  # One request, beside the turns: the next one does not wait for it, and the
  # summary covers only the records up to its `through`.
  defp compact(state), do: compact(state, :threshold)

  defp compact(%{compaction: nil, halted: false} = state, arm) do
    records = Enum.reverse(state.records)
    force = arm in [:overflow, :empty_reply, :refusal, :requested]
    floor = if force, do: 0, else: state.compact_floor

    case not draining?(state) &&
           Compaction.plan(records, compact_limit(state), floor,
             force: force,
             branch: state.branch
           ) do
      false ->
        state

      nil ->
        state

      plan ->
        ref = make_ref()

        request = %{
          session_id: state.id,
          turn: state.turn_no,
          messages: [%{role: "user", content: plan.prompt}],
          tools: [],
          nudge: false,
          purpose: :summary,
          memory_snapshot_digest: state.memory_digest,
          # A summary that failed is asked anew, not looked up by its key.
          attempt: state.seq
        }

        request = put_model(request, state.model)
        request = SecretVault.protect(state.secret_vault, request)

        case state.provider.request(request, self(), ref) do
          {:error, reason} ->
            Logger.debug("agent #{state.id}: summary request failed: #{describe(reason)}")
            fallback_summary(state, plan, reason, arm)

          accepted when accepted == :ok or elem(accepted, 0) == :started ->
            timer =
              Process.send_after(self(), {:compaction_timeout, ref}, @compaction_window_ms)

            pid = if accepted != :ok, do: elem(accepted, 1)

            %{
              state
              | compaction: %{ref: ref, pid: pid, plan: plan, timer: timer, arm: arm}
            }
        end
    end
  end

  defp compact(state, _arm), do: state

  # Below what the provider's prompt holds of a transcript, and what the
  # usage-anchored context window allows, so that the oldest messages are
  # summarised before a request would leave them out.
  defp compact_limit(state) do
    Compaction.limit(
      provider: state.provider,
      provider_name: Provider.name(state.provider),
      tools: state.tools,
      mode: state.mode,
      records: Enum.reverse(state.records)
    )
  end

  # A lost summary is replaced by a deterministic digest of the same source; it
  # is never silently dropped.
  defp compacted(state, plan, {:ok, %{text: text} = response}, arm)
       when is_binary(text) and text != "" do
    usage =
      Provider.usage_record(response, byte_size(plan.prompt), byte_size(text))
      |> Map.put("bytes", byte_size(plan.prompt))
      |> put_provider(Provider.name(state.provider))
      |> put_usage_model(state.model)

    text = SecretVault.protect(state.secret_vault, text)
    summary = Compaction.record(plan, text)

    supervision =
      CompactionSupervision.entry(Enum.reverse(state.records), plan, summary, :model, arm: arm)

    case record(state, [summary, supervision, Map.put(usage, "off_turn", true)]) do
      {:ok, state} ->
        finish_compaction(state)

      {{:error, reason}, state} ->
        Logger.warning("agent #{state.id}: summary not stored: #{describe(reason)}")
        state
    end
  end

  defp compacted(state, plan, _result, arm), do: fallback_summary(state, plan, :unavailable, arm)

  defp fallback_summary(state, plan, _reason, arm) do
    entry = Compaction.fallback(plan, Enum.reverse(state.records), branch: state.branch)

    supervision =
      CompactionSupervision.entry(Enum.reverse(state.records), plan, entry, :fallback, arm: arm)

    case record(state, [entry, supervision]) do
      {:ok, state} ->
        finish_compaction(state)

      {{:error, reason}, state} ->
        Logger.warning("agent #{state.id}: digest summary not stored: #{describe(reason)}")
        %{state | compact_floor: grown(plan)}
    end
  end

  # One request holds only part of a long history: the rest follows now, or at
  # the end of the turn that is running. A recovery retries the turn from here.
  defp finish_compaction(state) do
    state = %{state | compact_floor: 0}
    state = refine_gate(state)

    case state.turn do
      %{recover: arm} when arm != nil ->
        state = %{state | turn: %{state.turn | recover: nil}}
        if state.turn.cancelled, do: state, else: push(state, :reask)

      %{} ->
        state

      nil ->
        compact(state)
    end
  end

  defp grown(plan), do: plan.bytes + div(plan.limit, 4)

  # The refine gate (A-06) judges the compaction that just landed.
  # Allow and ask verdicts are journalled beside the supervision
  # record; an allow executes at once. A denial is the common case
  # and is not recorded. A gate that cannot be journalled never
  # blocks the turn.
  defp refine_gate(state) do
    decision = RefineGate.decide(Enum.reverse(state.records))

    entries =
      case decision.verdict do
        :allow ->
          case RefineGate.Executor.entries(decision) do
            {:ok, executed} -> [RefineGate.gate_entry(decision) | executed]
            {:error, _reason} -> [RefineGate.gate_entry(decision)]
          end

        :ask ->
          [RefineGate.gate_entry(decision)]

        :deny ->
          []
      end

    case entries do
      [] ->
        state

      _entries ->
        case record(state, entries) do
          {:ok, state} -> state
          {{:error, _reason}, state} -> state
        end
    end
  end

  defp model_replied(state, response) do
    case Compaction.response_arm(response) do
      arm when arm in [:empty_reply, :refusal] -> recover_reply(state, response, arm)
      _other -> model_replied_ok(state, response)
    end
  end

  defp model_replied_ok(state, response) do
    text =
      if is_binary(response.text),
        do:
          response.text
          |> Frame.cap_input()
          |> then(&SecretVault.protect(state.secret_vault, &1)),
        else: ""

    state = end_model_span(state, "ok")

    # A call that was only asked about holds its id too.
    used =
      for record <- state.records,
          id <- call_ids(record),
          into: MapSet.new(),
          do: id

    {calls, _used} =
      response.calls
      |> Enum.with_index(1)
      |> Enum.map_reduce(used, fn {call, at}, used ->
        id = unique_id(Frame.name(call.id, "call-#{at}"), state.seq, used)

        args =
          call.args
          |> Frame.cap_args()
          |> then(&SecretVault.protect(state.secret_vault, &1))

        {%{
           "id" => id,
           "name" => Frame.name(call.name, "unknown"),
           "args" => args
         }, MapSet.put(used, id)}
      end)

    stop = if response.stop in @stops, do: response.stop, else: "other"
    body = %{"stop" => stop, "calls" => calls}
    body = if text == "", do: body, else: Map.put(body, "text", text)

    body =
      case Map.get(response, :usage) do
        usage when is_map(usage) -> Map.put(body, "usage", usage)
        _ -> body
      end

    usage =
      Provider.usage_record(
        response,
        state.turn.request_bytes,
        byte_size(text) + byte_size(Jason.encode!(calls))
      )
      |> Map.put("bytes", state.turn.request_bytes)
      |> put_provider(Provider.name(state.provider))
      |> put_usage_model(state.model)

    turn = %{
      state.turn
      | reply_text: text,
        attempt: 0,
        outage_since: nil,
        capacity_since: nil,
        held_since: nil,
        redispatched: 0,
        reasks: 0,
        recoveries: 0,
        recover: nil
    }

    state = push(%{state | turn: turn}, {:persist, [usage]})

    # A reply that would end the turn: the kernel now needs what has waited, and
    # no more than it admits next, so that the rest can still be withdrawn.
    state =
      if calls == [] and text != "",
        do:
          state.queue
          |> ready()
          |> opening(false)
          |> Enum.reduce(state, &push(&2, {:feed, &1["id"]})),
        else: state

    push(state, {:event, "model.done", body})
  end

  defp put_provider(usage, nil), do: usage
  defp put_provider(usage, name), do: Map.put(usage, "provider", name)

  defp put_usage_model(usage, model) when is_binary(model) and model != "",
    do: Map.put(usage, "model", model)

  defp put_usage_model(usage, _model), do: usage

  # An empty reply or a refusal is compacted and the turn asked again. When
  # nothing can be compacted, it is asked again once; after that it is taken as
  # the model's answer.
  defp recover_reply(state, response, arm) do
    if can_recover?(state) do
      text = if is_binary(response.text), do: response.text, else: ""

      usage =
        Provider.usage_record(response, state.turn.request_bytes, byte_size(text))
        |> Map.put("bytes", state.turn.request_bytes)
        |> put_provider(Provider.name(state.provider))
        |> put_usage_model(state.model)

      turn = %{
        state.turn
        | recoveries: state.turn.recoveries + 1,
          recover: arm,
          outage_since: nil,
          capacity_since: nil
      }

      state = end_model_span(%{state | turn: turn}, "error")

      state =
        case record(state, [usage]) do
          {:ok, state} -> state
          {_error, state} -> state
        end

      state = compact(state, arm)
      recover_after_compact(state, arm, :empty_reply)
    else
      model_replied_ok(state, response)
    end
  end

  defp can_recover?(%{turn: %{cancelled: false, recoveries: recoveries}})
       when recoveries < @max_recoveries,
       do: true

  defp can_recover?(_state), do: false

  # Once compaction is in flight the retry happens when its summary lands. If
  # no summary can be started, an empty/refusal arm is asked again once; an
  # overflow has no smaller request to make.
  defp recover_after_compact(state, arm, reason) do
    cond do
      state.compaction != nil ->
        state

      true ->
        case state.turn do
          %{recover: ^arm} ->
            state = %{state | turn: %{state.turn | recover: nil}}

            if arm == :overflow,
              do: provider_failed(state, describe(reason)),
              else: push(state, :reask)

          _other ->
            state
        end
    end
  end

  defp recover_failure(state, reason, arm) do
    state = state |> end_model_span("error") |> spend_dispatch(reason)

    if can_recover?(state) do
      turn = %{
        state.turn
        | recoveries: state.turn.recoveries + 1,
          recover: arm,
          outage_since: nil,
          capacity_since: nil
      }

      state = compact(%{state | turn: turn}, arm)
      recover_after_compact(state, arm, reason)
    else
      provider_failed(state, describe(reason))
    end
  end

  defp call_ids(%{"kind" => "assistant", "calls" => calls}), do: Enum.map(calls, & &1["id"])
  defp call_ids(%{"kind" => "approval", "id" => id}), do: [id]
  defp call_ids(_record), do: []

  defp turn_usage(records, turn) do
    for %{"kind" => "usage", "turn" => ^turn} = used <- records,
        not Map.get(used, "off_turn", false),
        reduce: @no_tokens do
      total -> Usage.add(total, used)
    end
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

  # A failure of the provider the session has moved from counts against nothing:
  # the new one is asked.
  defp model_failed(%{turn: %{model_provider: asked}, provider: provider} = state, reason)
       when asked != nil and asked != provider do
    state |> end_model_span("error") |> spend_dispatch(reason) |> push(:reask)
  end

  defp model_failed(state, {:capacity, refusal}) do
    {message, floor} =
      case refusal do
        %{message: message} = map -> {message, Map.get(map, :retry_after_ms) || 0}
        message -> {message, 0}
      end

    # The provider answered: an outage seen before this is over.
    state = put_in(state.turn.outage_since, nil) |> end_model_span("capacity")
    now = monotonic()
    since = state.turn.capacity_since || now
    opts = retry_opts(state)
    # Added to the floor, not replaced by it: held sessions still spread out.
    wait = floor + Retry.delay(state.turn.attempt, opts)
    longest = Application.get_env(:cosmo_host, :agent_capacity_max_ms, @capacity_max_ms)
    reason = "provider capacity: " <> Frame.cap_input(to_string(message))

    if Retry.within_attempts?(state.turn.attempt, opts) and now - since + wait <= longest,
      do: park(put_in(state.turn.capacity_since, since), reason, wait),
      else: provider_failed(state, reason)
  end

  # The provider answered, but not as asked: it is told so and asked again. The
  # recorded usage counts the spend and settles the dispatch that was answered.
  defp model_failed(%{turn: %{reasks: reasks}} = state, :unparseable_reply)
       when reasks < @max_reasks do
    state = end_model_span(state, "error")

    usage =
      Provider.usage_record(%{}, state.turn.request_bytes, 0)
      |> put_provider(Provider.name(state.provider))
      |> put_usage_model(state.model)

    turn = %{state.turn | reasks: reasks + 1, outage_since: nil, capacity_since: nil}

    %{state | turn: turn}
    |> push({:persist, [usage]})
    |> push(:reask)
  end

  # Overflow/empty/refusal route to compaction. Quota parks durably. Only
  # transient classes go through the bounded retry policy; permanent failures
  # end the turn without a retry (the idempotent re-dispatch of a failed
  # dispatch stays, as the bridge's dispatch may simply have been lost).
  defp model_failed(state, reason) do
    case Compaction.failure_arm(reason) do
      arm when arm != nil ->
        recover_failure(state, reason, arm)

      _other ->
        case Failure.classify(reason) do
          %{kind: :quota} = failure ->
            quota_parked(state, reason, failure)

          %{retryable?: true} = failure ->
            transient_failed(state, reason, failure)

          _permanent ->
            permanent_failed(state, reason)
        end
    end
  end

  defp transient_failed(state, reason, failure) do
    state = state |> end_model_span("error") |> spend_dispatch(reason)
    now = monotonic()
    since = state.turn.outage_since || now
    longest = Application.get_env(:cosmo_host, :agent_outage_max_ms, @outage_max_ms)
    opts = retry_opts(state, failure.retry_after_ms)
    wait = Retry.delay(state.turn.attempt, opts)

    cond do
      not Retry.within_attempts?(state.turn.attempt, opts) ->
        provider_failed(state, describe(reason))

      now - since + wait <= longest ->
        state = %{state | turn: %{state.turn | outage_since: since}}
        park(state, "provider unavailable: " <> describe(reason), wait)

      true ->
        provider_failed(state, describe(reason))
    end
  end

  defp permanent_failed(state, reason) do
    state = state |> end_model_span("error") |> spend_dispatch(reason)
    wait = Retry.delay(state.turn.attempt, retry_opts(state))

    cond do
      redispatch?(state, reason) ->
        state = update_in(state.turn.redispatched, &(&1 + 1))
        park(state, "provider dispatch failed: " <> describe(reason), wait)

      true ->
        provider_failed(state, describe(reason))
    end
  end

  defp quota_parked(state, reason, failure) do
    state = state |> end_model_span("error") |> spend_dispatch(reason)
    now_os = System.os_time(:millisecond)
    reset_ms = quota_reset_ms(failure, now_os)
    reset_iso = iso_ms(reset_ms)
    text = "provider quota: " <> describe(reason)

    case ensure_quota_record(state, text, reset_ms, reset_iso) do
      {:ok, state} ->
        state = hold_quota(state, text, reset_ms, reset_iso)

        case ensure_quota_wake(state.id, reset_ms) do
          :ok ->
            state

          {:error, err} ->
            Logger.warning("agent #{state.id}: quota wake not scheduled: #{describe(err)}")
            state
        end

      {{:error, err}, state} ->
        Logger.warning("agent #{state.id}: quota park not recorded: #{describe(err)}")
        provider_failed(state, text <> " (park not recorded)")
    end
  end

  defp ensure_quota_record(state, text, _reset_ms, reset_iso) do
    if quota_parked_for?(state, state.turn.n) do
      {:ok, state}
    else
      entry = %{
        "kind" => "quota_park",
        "turn" => state.turn.n,
        "reset_at" => reset_iso,
        "reason" => text
      }

      record(state, [entry])
    end
  end

  defp quota_parked_for?(%{turn: %{quota_parked: parked}}, _turn) when is_map(parked), do: true

  defp quota_parked_for?(%{quota_park: %{"turn" => parked_turn}}, turn),
    do: parked_turn == turn

  defp quota_parked_for?(_state, _turn), do: false

  defp hold_quota(state, text, reset_ms, reset_iso) do
    case state.turn.quota_parked do
      parked when is_map(parked) ->
        state

      _other ->
        on_node(state, :hold, [text])
        notify(state, "held", %{"reason" => text, "reset_at" => reset_iso})
        emit(state.id, :held, text)
        park = %{"turn" => state.turn.n, "reset_at" => reset_iso, "reason" => text}

        turn = %{
          state.turn
          | quota_parked: park,
            quota_reset_at_ms: reset_ms,
            held_reason: text,
            held_since: state.turn.held_since || now()
        }

        %{state | turn: turn}
    end
  end

  defp restore_quota_park(state, entry) do
    reset_iso =
      if is_binary(entry["reset_at"]),
        do: entry["reset_at"],
        else: iso_ms(System.os_time(:millisecond) + quota_default_ms())

    reset_ms = parse_iso_ms(reset_iso) || System.os_time(:millisecond)
    reason = entry["reason"] || "provider quota"
    park = %{"turn" => entry["turn"] || state.turn.n, "reset_at" => reset_iso, "reason" => reason}
    on_node(state, :hold, [reason])

    turn = %{
      state.turn
      | quota_parked: park,
        quota_reset_at_ms: reset_ms,
        held_reason: reason,
        held_since: entry["at"] || now()
    }

    state = %{state | turn: turn}

    case ensure_quota_wake(state.id, reset_ms) do
      :ok ->
        state

      {:error, err} ->
        Logger.warning("agent #{state.id}: quota wake not restored: #{describe(err)}")
        state
    end
  end

  defp resume_quota(state) do
    n = state.turn.n
    entry = %{"kind" => "quota_resume", "turn" => n}

    case record(state, [entry]) do
      {:ok, state} ->
        turn = %{
          state.turn
          | quota_parked: nil,
            quota_reset_at_ms: nil,
            held_reason: nil,
            held_since: nil,
            capacity_held: false,
            outage_since: nil,
            capacity_since: nil,
            attempt: 0,
            redispatched: 0,
            reasks: 0
        }

        state = %{state | turn: turn}
        on_node(state, :resume, [])

        if state.turn.kernel == nil do
          records = state.records |> Enum.reverse() |> Enum.filter(&(&1["turn"] == n))
          {:ok, resume_turn(state, records)}
        else
          {:ok, push(state, :reask)}
        end

      {{:error, reason}, _state} ->
        {:error, reason}
    end
  end

  defp active_quota_park(records, turn) do
    Enum.reduce(records, nil, fn
      %{"kind" => "quota_park", "turn" => ^turn} = entry, _acc -> entry
      %{"kind" => "quota_resume", "turn" => ^turn}, _acc -> nil
      %{"kind" => "turn_end", "turn" => ^turn}, _acc -> nil
      _record, acc -> acc
    end)
  end

  defp quota_reset_ms(failure, now_os) do
    target =
      cond do
        is_integer(failure.reset_at) -> failure.reset_at
        is_integer(failure.retry_after_ms) -> now_os + failure.retry_after_ms
        true -> now_os + quota_default_ms()
      end

    max_ms = Application.get_env(:cosmo_host, :agent_quota_max_park_ms, @quota_max_ms)
    target |> max(now_os) |> min(now_os + max_ms)
  end

  defp quota_default_ms,
    do: Application.get_env(:cosmo_host, :agent_quota_default_park_ms, @quota_default_ms)

  defp ensure_quota_wake(session_id, reset_ms) do
    at = DateTime.from_unix!(reset_ms, :millisecond)

    case Scheduler.wake(session_id, at, tag: @quota_tag) do
      {:ok, _schedule} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp iso_ms(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp parse_iso_ms(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, datetime, _offset} -> DateTime.to_unix(datetime, :millisecond)
      _other -> nil
    end
  end

  defp parse_iso_ms(ms) when is_integer(ms), do: ms
  defp parse_iso_ms(_other), do: nil

  defp retry_opts(state, retry_after_ms \\ nil) do
    {base_fallback, max_fallback} = state.backoff

    opts = [
      base_ms: Application.get_env(:cosmo_host, :agent_retry_base_ms, base_fallback),
      max_ms: Application.get_env(:cosmo_host, :agent_retry_max_ms, max_fallback),
      max_attempts:
        Application.get_env(:cosmo_host, :agent_retry_max_attempts, @retry_max_attempts),
      jitter: Application.get_env(:cosmo_host, :agent_retry_jitter, 0.5)
    ]

    if is_integer(retry_after_ms),
      do: Keyword.put(opts, :retry_after_ms, retry_after_ms),
      else: opts
  end

  defp provider_failed(state, message) do
    emit(state.id, :provider_failed, message)
    state = %{state | turn: %{state.turn | error: message}}
    push(state, {:event, "model.error", %{"message" => message}})
  end

  # These say the dispatch that was made is over, so it must not be asked for
  # again. A submit whose answer was lost, or a waiter that died, is not one.
  defp spend_dispatch(state, reason)
       when reason in [:timeout, :unavailable, :no_reply_text],
       do: dispatch_spent(state, reason)

  defp spend_dispatch(state, {:dispatch_failed, _, _} = reason),
    do: dispatch_spent(state, reason)

  defp spend_dispatch(state, {:webhook_unconfigured, _} = reason),
    do: dispatch_spent(state, reason)

  defp spend_dispatch(state, {:quota, _} = reason), do: dispatch_spent(state, reason)
  defp spend_dispatch(state, {:rate_limit, _} = reason), do: dispatch_spent(state, reason)
  defp spend_dispatch(state, {:overloaded, _} = reason), do: dispatch_spent(state, reason)
  defp spend_dispatch(state, {:stream_drop, _} = reason), do: dispatch_spent(state, reason)

  defp spend_dispatch(state, reason)
       when reason in [:quota, :rate_limit, :overloaded, :stream_drop],
       do: dispatch_spent(state, reason)

  defp spend_dispatch(state, reason) do
    if Compaction.failure_arm(reason) != nil,
      do: dispatch_spent(state, reason),
      else: state
  end

  defp dispatch_spent(state, reason),
    do: push(state, {:persist, [%{"kind" => "dispatch_failed", "reason" => describe(reason)}]})

  defp redispatch?(%{turn: %{redispatched: 0}}, {:dispatch_failed, _id, status}),
    do: String.downcase(to_string(status)) != "cancelled"

  defp redispatch?(_state, _reason), do: false

  defp park(state, reason, wait) do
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
        emit(state.id, :held, reason)
        %{state | turn: %{state.turn | capacity_held: true}}
      end

    n = state.turn.n
    timer = Process.send_after(self(), {:capacity_retry, n}, wait)

    turn = %{
      state.turn
      | capacity_timer: timer,
        attempt: attempt + 1,
        held_reason: reason,
        held_since: state.turn.held_since || now()
    }

    %{state | turn: turn}
  end

  defp stop_capacity_hold(%{turn: %{capacity_timer: nil, quota_parked: nil}} = state), do: state

  defp stop_capacity_hold(state) do
    if state.turn.capacity_timer, do: Process.cancel_timer(state.turn.capacity_timer)
    on_node(state, :resume, [])

    turn = %{
      state.turn
      | capacity_timer: nil,
        capacity_held: false,
        held_reason: nil,
        quota_parked: nil,
        quota_reset_at_ms: nil
    }

    %{state | turn: turn}
  end

  # ------------------------------------------------------------------
  # Tools

  # What the verifier is told about a call, fixed before it runs.
  defp verified_call(state, id, name, args) do
    asked = Enum.find(state.records, &match?(%{"kind" => "approval", "id" => ^id}, &1))

    answered =
      Enum.find(state.records, fn
        %{"kind" => kind, "id" => ^id} -> kind in ["approval", "approval_answer"]
        _ -> false
      end)

    vault = state.secret_vault
    args = args |> ToolPlanner.strip_intent() |> then(&SecretVault.restore(vault, &1))

    decided =
      (asked && asked["args"]) || state.turn.decided[id] || replied_args(state, id)

    decided =
      if is_map(decided), do: ToolPlanner.strip_intent(decided), else: args

    decided = SecretVault.restore(vault, decided)

    %{
      id: id,
      name: name,
      args: args,
      # What the operator saw, else what the guards passed, else what the model asked.
      decided: decided,
      approved: match?(%{"kind" => "approval_answer", "approved" => true}, answered),
      tool: Tools.lookup(state.turn.tools, name),
      intent: state.turn.intents[id],
      # One mode for the whole call: the gate and the result check agree.
      mode: Verifier.mode()
    }
  end

  defp replied_args(state, id) do
    Enum.find_value(state.records, fn
      %{"kind" => "assistant", "calls" => calls} ->
        Enum.find_value(calls, &(&1["id"] == id && &1["args"]))

      _ ->
        nil
    end)
  end

  defp launch_call(state, %{"id" => id, "name" => name, "args" => args}) do
    digest = ToolPlanner.digest(name || "", args, planner_context(state))
    context = planner_context(state)

    cond do
      reason = state.turn.intent_errors[id] ->
        content = "not executed: invalid intent (#{intent_error(reason)})"

        queue_outcome_only(state, id, %{
          ok: false,
          content: content,
          verdict: nil,
          intent: nil,
          clear: []
        })

      EffectFence.pending_digest?(state.records, digest, context) ->
        content =
          "not executed: effect fence — an earlier #{name} call with the same canonical arguments " <>
            "ended with an unknown outcome (digest #{digest}); approve the fence or read the same path first"

        queue_outcome_only(state, id, %{
          ok: false,
          content: content,
          verdict: nil,
          intent: state.turn.intents[id],
          clear: []
        })

      true ->
        call = verified_call(state, id, name, args)

        case gate(call) do
          :ok -> start_call(state, id, call)
          {:refused, verdict} -> refuse_call(state, call, verdict)
        end
    end
  end

  defp gate(call) do
    with :enforce <- call.mode,
         %{verdict: :failed} = verdict <-
           Verifier.tool_gate(
             call.tool,
             Map.take(call, [:name, :approved]),
             call.decided,
             call.args
           ) do
      {:refused, verdict}
    else
      _ -> :ok
    end
  end

  defp refuse_call(state, %{id: id} = call, verdict) do
    content = "verification failed (#{verdict.reason}): nothing was run"

    queue_outcome_only(state, id, %{
      ok: false,
      content: content,
      verdict: verdict,
      intent: call.intent,
      clear: []
    })
  end

  defp start_call(state, id, %{name: name, args: args} = call) do
    context = %{
      session_id: state.id,
      call_id: id,
      turn: state.turn.n,
      principal: state.owner,
      kind: state.kind,
      depth: state.depth,
      tools: state.tools,
      budgets: state.budgets,
      hooks: state.hooks,
      journal: state.journal,
      provider: state.provider,
      workspace: state.workspace,
      keep_alive_children: state.keep_alive_children,
      child_pool_size: state.child_pool_size,
      child_pool_ttl_ms: state.child_pool_ttl_ms,
      family_tools: state.family_tools
    }

    context =
      if name in @edit_tools,
        do: Map.put(context, :shown, Shown.versions(state.records)),
        else: context

    span = span_start(:tool, Map.put(span_meta(state, state.turn.n), :name, name))

    task =
      Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, Tools, :run, [
        Tools.lookup(state.tools, name),
        args,
        context,
        self()
      ])

    running = %{id: id, pid: task.pid, span: span, call: call}
    tasks = Map.put(state.turn.tasks, task.ref, running)
    %{state | turn: %{state.turn | tasks: tasks}}
  end

  defp finish_call(state, %{id: id, call: call}, ok, output) do
    # The host keeps text only: invalid UTF-8 is replaced before anything is verified or cut.
    output = String.replace_invalid(output)

    # Secrets are masked before anything is verified or cut. A carried skill file
    # is reviewed repository content, checked byte for byte against the manifest.
    output =
      if match?(%{verify: "skill"}, call.tool), do: output, else: Redact.scrub(output)

    # The verifier's delivery relation is the cap prefix plus its marker. The
    # model sees the shaped head/tail preview, kept within the same cap.
    delivered = Frame.cap_result(output)
    mode = call.mode
    verdict = if mode != :off, do: verify_call(call, ok, output, delivered)

    content =
      if match?(%{verify: "skill"}, call.tool) do
        delivered
      else
        ToolResult.shape(output,
          cap: min(ToolResult.cap(), Frame.result_cap()),
          session_id: state.id,
          call_id: id,
          workspace: state.workspace || Workspace.root()
        )
      end

    content = SecretVault.protect(state.secret_vault, content)

    clear = readback_clears(state, call, ok)
    intent = call[:intent] || state.turn.intents[id]

    case verdict do
      %{verdict: :failed, reason: reason} when mode == :enforce ->
        content = "verification failed (#{reason}): the call ran and may have had effects"
        content = SecretVault.protect(state.secret_vault, content)

        queue_outcome_data(state, id, %{
          ok: false,
          content: content,
          verdict: verdict,
          intent: intent,
          clear: []
        })

      _ ->
        {ok, content, extra} = after_tool_result(state, id, call, ok, content)

        data =
          %{
            ok: ok,
            content: content,
            verdict: verdict,
            intent: intent,
            clear: clear
          }
          |> Map.merge(extra)

        queue_outcome_data(state, id, data)
    end
  end

  # The session-side `after_tool` hook: guards rewrite result fields in order
  # and observers are notified; policy refusals never reach here.
  defp after_tool_result(state, id, call, ok, content) do
    initial_status = if ok, do: "ok", else: "failed"

    result = %{
      id: id,
      name: call.name,
      args: call.args,
      ok: ok,
      content: content,
      status: initial_status
    }

    rewritten = Hooks.after_tool(state.hooks, result, context(state), state.observers)

    content =
      case rewritten[:content] do
        new when is_binary(new) and new != content ->
          SecretVault.protect(state.secret_vault, Redact.scrub(new))

        _other ->
          content
      end

    ok =
      case rewritten[:ok] do
        value when is_boolean(value) -> value
        _other -> ok
      end

    extra =
      %{}
      |> put_when(:status, rewritten[:status], rewritten[:status] != initial_status)
      |> put_when(:why, rewritten[:why], is_binary(rewritten[:why]))

    {ok, content, extra}
  end

  defp put_when(map, key, value, true) when not is_nil(value), do: Map.put(map, key, value)
  defp put_when(map, _key, _value, _condition), do: map

  defp verify_call(call, ok, output, delivered) do
    facts = %{name: call.name, approved: call.approved, ok: ok}
    verdict = Verifier.tool_call(call.tool, facts, call.decided, call.args, output, delivered)

    case call.tool do
      %{verify: "skill"} when ok -> worst(verdict, verify_skill(call.args, output, delivered))
      _ -> verdict
    end
  end

  defp verify_skill(args, output, delivered) do
    verdict =
      case CosmoHost.Skills.carried(args["id"]) do
        {:ok, entry, file} -> Verifier.skill_call(entry, file, output, delivered)
        {:error, _} -> %{verdict: :failed, reason: "unresolved", sha256: nil}
      end

    if verdict.verdict == :failed,
      do: %{verdict | reason: "skill_" <> verdict.reason},
      else: verdict
  end

  defp worst(tool, skill),
    do: if(rank(skill.verdict) > rank(tool.verdict), do: skill, else: tool)

  defp rank(:verified), do: 0
  defp rank(:truncated), do: 1
  defp rank(:failed), do: 2

  # The outcome is buffered until earlier call ids of the batch have theirs,
  # then persisted before the kernel hears of it, in call order.
  defp queue_outcome_only(state, id, data) do
    vault = state.secret_vault

    data =
      data
      |> Map.update(:content, "", &SecretVault.protect(vault, &1))
      |> Map.update(:verdict, nil, fn verdict ->
        if verdict, do: SecretVault.protect(vault, verdict), else: verdict
      end)
      |> Map.update(:intent, nil, &SecretVault.protect(vault, &1))

    %{
      state
      | turn: %{state.turn | pending_outcomes: Map.put(state.turn.pending_outcomes, id, data)}
    }
  end

  defp queue_outcome_data(state, id, data) do
    state |> queue_outcome_only(id, data) |> emit_ready_and_launch()
  end

  defp emit_ready_and_launch(state) do
    {state, actions} = take_ready_outcomes(state)
    actions = actions ++ next_launch_actions(state)
    if actions == [], do: state, else: push_front(state, actions)
  end

  defp finish_launch(state), do: emit_ready_and_launch(state)

  defp take_ready_outcomes(%{turn: %{call_order: []}} = state), do: {state, []}

  defp take_ready_outcomes(state) do
    [id | rest] = state.turn.call_order

    case Map.pop(state.turn.pending_outcomes, id) do
      {nil, _pending} ->
        {state, []}

      {data, pending} ->
        state = %{
          state
          | turn: %{
              state.turn
              | call_order: rest,
                pending_outcomes: pending,
                active_segment: List.delete(state.turn.active_segment, id)
            }
        }

        actions = outcome_actions(id, data)
        {state, more} = take_ready_outcomes(state)
        {state, actions ++ more}
    end
  end

  defp next_launch_actions(%{turn: %{cancelled: false, active_segment: [], segments: [_ | _]}}),
    do: [:launch_next]

  defp next_launch_actions(_state), do: []

  defp flush_pending_outcomes(%{turn: %{pending_outcomes: pending}} = state)
       when map_size(pending) == 0,
       do: {state, []}

  defp flush_pending_outcomes(state) do
    pending = state.turn.pending_outcomes

    order =
      state.turn.call_order ++
        (pending |> Map.keys() |> Enum.reject(&(&1 in state.turn.call_order)))

    actions =
      Enum.flat_map(order, fn id ->
        case Map.fetch(pending, id) do
          {:ok, data} -> outcome_actions(id, data)
          :error -> []
        end
      end)

    {%{state | turn: %{state.turn | pending_outcomes: %{}}}, actions}
  end

  defp outcome_actions(id, data) do
    intent = data[:intent]
    verdict = data[:verdict]
    ok = data[:ok]
    content = data[:content]

    outcome = %{"kind" => "outcome", "id" => id, "ok" => ok, "content" => content}
    outcome = if verdict, do: Map.put(outcome, "verify", Verifier.record(verdict)), else: outcome
    outcome = if is_binary(intent), do: Map.put(outcome, "intent", intent), else: outcome

    status =
      cond do
        is_binary(data[:status]) -> data[:status]
        ok == true -> "ok"
        true -> "failed"
      end

    outcome =
      Map.put(outcome, "status", status)
      |> then(&if(is_binary(data[:why]), do: Map.put(&1, "why", data[:why]), else: &1))

    clears = Map.get(data, :clear) || []

    [
      {:persist, [outcome | clears]},
      {:event, "tool.result", %{"id" => id, "ok" => ok, "content" => content}}
    ]
  end

  defp readback_clears(state, call, ok) when ok == true do
    info = %{
      name: call.name,
      args: call.args,
      ok: true,
      class: call.tool && call.tool.class
    }

    EffectFence.readback_clears(state.records, info, planner_context(state))
  end

  defp readback_clears(_state, _call, _ok), do: []

  defp normalize_calls(calls, state) do
    Enum.map_reduce(calls, state, fn
      %{"id" => id} = call, acc ->
        raw_args = Map.get(call, "args")
        acc = remember_intent(acc, id, raw_args)
        {Map.put(call, "args", ToolPlanner.strip_intent(raw_args)), acc}

      call, acc ->
        {call, acc}
    end)
  end

  defp remember_intent(state, id, raw_args) do
    case ToolPlanner.intent(raw_args) do
      {:ok, nil} ->
        state

      {:ok, intent} ->
        turn = state.turn

        %{
          state
          | turn: %{
              turn
              | intents: Map.put(turn.intents, id, intent),
                intent_errors: Map.delete(turn.intent_errors, id)
            }
        }

      {:error, reason} ->
        turn = state.turn

        %{
          state
          | turn: %{
              turn
              | intent_errors: Map.put(turn.intent_errors, id, reason),
                intents: Map.delete(turn.intents, id)
            }
        }
    end
  end

  defp intent_error(:not_string), do: "intent must be a string"

  defp intent_error(:too_long),
    do: "intent must be at most #{ToolPlanner.max_intent_bytes()} bytes"

  defp intent_error(other), do: to_string(other)

  defp planner_context(%{turn: %{tools: [_ | _] = tools}} = state) do
    %{tools: tools, workspace: planner_workspace(state)}
  end

  defp planner_context(state), do: %{tools: state.tools, workspace: planner_workspace(state)}

  defp planner_workspace(state), do: state.workspace || Workspace.root() || "/"

  defp approve_fence_call(state, digest, via) do
    pending =
      state.records
      |> EffectFence.pending(planner_context(state))
      |> Enum.find(&(&1.digest == digest))

    case pending do
      nil ->
        {:reply, {:error, :unknown_fence}, state}

      fence ->
        entry = EffectFence.clear_entry(digest, via, fence.id)

        case record(state, [entry]) do
          {:ok, state} -> {:reply, :ok, state}
          {error, state} -> {:reply, error, state}
        end
    end
  end

  defp stop_task(ref, %{pid: pid}) do
    _ = Task.Supervisor.terminate_child(CosmoHost.Agent.TaskSupervisor, pid)
    Process.demonitor(ref, [:flush])
  end

  defp stop_tasks(state) do
    Enum.each(state.turn.tasks, fn {ref, task} ->
      stop_task(ref, task)
      span_stop(task.span, %{ok: false, outcome: "cancelled"})
    end)

    %{state | turn: %{state.turn | tasks: %{}}}
  end

  # The provider task (if any) is not in `tasks`; without this a cancelled turn
  # keeps its in-flight slot and polls until the window ends. It is asked, not
  # killed, so that it can cancel its dispatch first.
  defp stop_model_task(state) do
    state = end_model_span(state, "cancelled")

    if state.turn.model_pid, do: send(state.turn.model_pid, :agent_cancel)

    clear_model_wait(state)
  end

  # ------------------------------------------------------------------
  # Tracing

  defp span_meta(state, turn),
    do: %{trace_id: "#{state.id}/#{turn}", session_id: state.id, turn: turn}

  # Spans that end in another message, in the shape of `:telemetry.span/3`.
  defp span_start(event, meta) do
    started = System.monotonic_time()

    :telemetry.execute(
      [:cosmo, :agent, event, :start],
      %{system_time: System.system_time(), monotonic_time: started},
      meta
    )

    {event, started, meta}
  end

  defp span_stop(nil, _extra), do: :ok

  defp span_stop({event, started, meta}, extra) do
    now = System.monotonic_time()

    :telemetry.execute(
      [:cosmo, :agent, event, :stop],
      %{duration: now - started, monotonic_time: now},
      Map.merge(meta, extra)
    )
  end

  defp end_model_span(state, outcome) do
    span_stop(state.turn.model_span, %{outcome: outcome})
    %{state | turn: %{state.turn | model_span: nil}}
  end

  defp append(state, entries) do
    meta = Map.put(span_meta(state, state.turn_no), :name, List.first(entries)["kind"])

    :telemetry.span([:cosmo, :agent, :journal], meta, fn ->
      result = state.journal.append(state.id, entries)
      outcome = if result == :ok, do: "ok", else: "error"
      {result, Map.put(meta, :outcome, outcome)}
    end)
  end

  # Writes made while answering a call, outside the action queue.
  # `divert?: true` is A-09 diversion for the caller's own input (submit): a
  # retry re-stamps the same seq and reconcile dedupes on equivalence. Other
  # call-time writes are not diverted: the caller is told the write failed,
  # and the seq is unchanged on error, so a later write would re-stamp the
  # same seq and a rescued copy would conflict with it at the next load.
  defp record(state, entries, opts \\ []) do
    {stamped, next} = stamp(state, entries)

    case append(state, stamped) do
      :ok ->
        {:ok, commit(next, stamped)}

      {:error, _} = error ->
        if opts[:divert?], do: SessionRescue.divert(state.id, stamped)
        {error, state}
    end
  end

  defp reply_recorded(state, %{"kind" => kind} = entry) do
    case record(state, [entry]) do
      {:ok, state} ->
        notify(state, kind, %{})
        {:reply, :ok, state}

      {error, state} ->
        {:reply, error, state}
    end
  end

  # ------------------------------------------------------------------
  # The turn node

  defp gate_next(%{turn: %{gated: false, pending: [call | _]}} = state) do
    args = call["args"] |> Redact.deep() |> Jason.encode!() |> String.slice(0, 500)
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
    {attempt, since} =
      case state.stall do
        nil ->
          Logger.warning("agent #{state.id}: held, #{reason}")
          on_node(state, :hold, [reason])
          notify(state, "held", %{"reason" => reason})
          emit(state.id, :stalled, reason)
          {0, now()}

        %{attempt: attempt, since: since} ->
          {attempt + 1, since}
      end

    Process.send_after(self(), :retry, delay(state, attempt))
    state = push_front(state, [action])
    %{state | stall: %{attempt: attempt, waiting: true, reason: reason, since: since}}
  end

  defp recovered(%{stall: nil} = state), do: state

  defp recovered(state) do
    on_node(state, :resume, [])
    %{state | stall: nil}
  end

  # Jittered over the upper half, so that held sessions do not retry together.
  defp delay(%{backoff: {first, longest}}, attempt) do
    ceiling = min(first * Integer.pow(2, min(attempt, 20)), longest)
    half = div(ceiling, 2)
    ceiling - half + :rand.uniform(half + 1) - 1
  end

  # ------------------------------------------------------------------
  # State

  defp new_turn(session_id, n, node_id) do
    %{
      n: n,
      node_id: node_id,
      run_id: "#{session_id}/#{n}",
      kernel: nil,
      core_losses: 0,
      seq: 0,
      sent: MapSet.new(),
      calls: 0,
      # Model replies the turn had before this kernel.
      spent: 0,
      model_ref: nil,
      model_pid: nil,
      model_mon: nil,
      model_timer: nil,
      model_provider: nil,
      capacity_held: false,
      reply_text: "",
      nudge: false,
      capacity_timer: nil,
      attempt: 0,
      pending: [],
      gated: false,
      tasks: %{},
      cancelled: false,
      error: nil,
      span: nil,
      model_span: nil,
      effort: nil,
      request_bytes: 0,
      outage_since: nil,
      capacity_since: nil,
      # Failed dispatches asked again since the last reply.
      redispatched: 0,
      # Optional intent metadata and validation errors by call id.
      intents: %{},
      intent_errors: %{},
      # Ordered dispatch: ids awaiting outcome emission, buffered outcomes,
      # remaining planner segments and the currently launched segment.
      call_order: [],
      pending_outcomes: %{},
      segments: [],
      active_segment: [],
      # Unreadable replies asked again since the last reply that was read.
      reasks: 0,
      held_reason: nil,
      held_since: nil,
      # The arguments each call was decided on, by id.
      decided: %{},
      # The calls whose arguments a guard rewrote.
      rewritten: MapSet.new(),
      denials: %{},
      reasons: %{},
      denials_streak: 0,
      denial_counted: MapSet.new(),
      denial_tripped: false,
      # The tools as the operator's rules have them this turn.
      tools: [],
      # Set while a restart puts waiting calls to the kernel again.
      replay: nil,
      recorded: false,
      asked: MapSet.new(),
      refused: MapSet.new(),
      # Replayed calls whose arguments the journal no longer holds.
      redacted: MapSet.new(),
      # Compaction recoveries (overflow, empty reply, refusal) in this turn.
      recoveries: 0,
      recover: nil,
      # Set while the provider quota exhausted the turn's window.
      quota_parked: nil,
      quota_reset_at_ms: nil
    }
  end

  # Recovery for a turn whose turn_end was persisted but whose close_turn
  # never ran: land or hold its node instead of leaving it active.
  defp land_or_hold(state, n, node_id, turn_records, ended) do
    turn_state = %{state | turn: new_turn(state.id, n, node_id)}

    if ended["completed"] do
      on_node(turn_state, :land, [public(turn_records)])
    else
      on_node(turn_state, :hold, [ended["reason"] || "interrupted"])
    end

    state
  end

  defp stamp(state, entries) do
    entries = SecretVault.protect(state.secret_vault, entries)

    Enum.map_reduce(entries, state, fn
      %{"seq" => seq} = entry, acc when is_integer(seq) ->
        {tag_branch(entry, acc), %{acc | seq: max(acc.seq, seq + 1)}}

      entry, acc ->
        stamped =
          entry
          |> Map.merge(%{"seq" => acc.seq, "at" => now(), "turn" => acc.turn_no})
          |> tag_branch(acc)

        {stamped, %{acc | seq: acc.seq + 1}}
    end)
  end

  # The branches described from a session's records (newest first).
  defp branch_list(records) do
    records = Enum.reverse(records)

    for branch <- Journal.branch_defs(records) do
      seen = Journal.records_on(records, branch["branch"])
      head = seen |> Enum.map(&(&1["seq"] || 0)) |> Enum.max(fn -> 0 end)

      branch
      |> Map.put("records", length(seen))
      |> Map.put("head_seq", head)
    end
  end

  defp branch_entry(records, branch, opts, current) do
    records = Enum.reverse(records)
    parent = opts[:parent] || current || Journal.default_branch()
    from = opts[:from_seq]
    known = Journal.branch_defs(records)

    cond do
      not Journal.branch_id?(branch) ->
        {:error, :invalid_branch}

      not Journal.branch_id?(parent) ->
        {:error, :invalid_parent}

      Enum.any?(known, &(&1["branch"] == branch)) ->
        {:error, :branch_exists}

      not Enum.any?(known, &(&1["branch"] == parent)) ->
        {:error, :unknown_branch}

      from != nil and (not is_integer(from) or from < 0) ->
        {:error, :invalid_seq}

      true ->
        parent_records = Journal.records_on(records, parent)

        from =
          case from do
            nil -> parent_records |> Enum.map(&(&1["seq"] || 0)) |> Enum.max(fn -> 0 end)
            value -> value
          end

        {:ok,
         %{
           "kind" => "branch",
           "branch" => branch,
           "parent" => parent,
           "from_seq" => from
         }}
    end
  end

  # The default branch is implicit, so flat journals stay exactly as they were.
  defp tag_branch(entry, %{branch: branch}) do
    if branch == Journal.default_branch() or Map.has_key?(entry, "branch") do
      entry
    else
      Map.put(entry, "branch", branch)
    end
  end

  defp commit(state, entries) do
    Enum.reduce(entries, state, fn %{"kind" => kind} = entry, acc ->
      if kind in @public, do: broadcast(acc, entry)
      apply_entry(%{acc | records: [entry | acc.records]}, entry)
    end)
  end

  defp apply_entry(state, %{"kind" => "queued"} = entry),
    do: %{state | queue: state.queue ++ [queue_item(entry)]}

  defp apply_entry(state, %{"kind" => kind} = record)
       when kind in ["input_updated", "input_reordered", "input_promoted", "requeued"] do
    %{state | queue: InputQueue.apply_record(state.queue, record)}
  end

  defp apply_entry(state, %{"kind" => "inbox"} = notice) do
    notice = Inbox.from_record(notice)

    if Enum.any?(state.inbox, &(&1["id"] == notice["id"])),
      do: state,
      else: %{state | inbox: state.inbox ++ [notice]}
  end

  defp apply_entry(state, %{"kind" => "inbox_ack"} = ack) do
    ids =
      cond do
        is_list(ack["ids"]) -> ack["ids"]
        is_binary(ack["id"]) -> [ack["id"]]
        true -> []
      end

    %{state | inbox: Enum.reject(state.inbox, &(&1["id"] in ids))}
  end

  defp apply_entry(state, %{"kind" => "prepared", "id" => id, "content" => content}) do
    queue =
      Enum.map(state.queue, fn
        %{"id" => ^id} = item -> %{item | "content" => content, "prepare" => false}
        item -> item
      end)

    %{state | queue: queue, prep: nil}
  end

  defp apply_entry(state, %{"kind" => "input", "id" => id}),
    do: %{state | queue: Enum.reject(state.queue, &(&1["id"] == id))}

  defp apply_entry(state, %{"kind" => "withdrawn", "id" => id}),
    do: %{state | queue: Enum.reject(state.queue, &(&1["id"] == id))}

  defp apply_entry(state, %{"kind" => "assistant"}), do: %{state | outcomes: %{}}

  defp apply_entry(state, %{"kind" => "outcome", "id" => id} = outcome),
    do: %{state | outcomes: Map.put(state.outcomes, id, outcome)}

  defp apply_entry(state, entry), do: apply_meta(state, entry)

  # What a running and a stopped session both report.
  defp apply_meta(facts, %{"kind" => "mode", "mode" => mode}), do: %{facts | mode: mode}
  defp apply_meta(facts, %{"kind" => "plan", "items" => items}), do: %{facts | plan: items}

  defp apply_meta(facts, %{"kind" => "question"} = entry),
    do: %{
      facts
      | questions: facts.questions ++ [Map.take(entry, ["id", "question", "choices"])]
    }

  defp apply_meta(facts, %{"kind" => "answer", "id" => id}),
    do: %{facts | questions: Enum.reject(facts.questions, &(&1["id"] == id))}

  defp apply_meta(facts, %{"kind" => "usage"} = used) do
    facts = %{facts | usage: Usage.add(facts.usage, used)}

    case used["model"] do
      model when is_binary(model) and model != "" ->
        models =
          Map.update(
            Map.get(facts, :usage_models) || %{},
            model,
            Usage.add(Usage.empty(), used),
            &Usage.add(&1, used)
          )

        %{facts | usage_models: models}

      _other ->
        facts
    end
  end

  defp apply_meta(facts, %{"kind" => "turn_start"} = start),
    do: %{facts | effort: start["effort"], quota_park: nil}

  defp apply_meta(facts, %{"kind" => "quota_park"} = entry),
    do: %{facts | quota_park: entry}

  defp apply_meta(facts, %{"kind" => "quota_resume"}),
    do: %{facts | quota_park: nil}

  defp apply_meta(facts, %{"kind" => "turn_end"}), do: %{facts | quota_park: nil}
  defp apply_meta(facts, %{"kind" => "cancel"}), do: %{facts | quota_park: nil}

  defp apply_meta(facts, %{"kind" => "session", "links" => links}),
    do: %{facts | links: add_links(facts.links, links)}

  defp apply_meta(facts, %{"kind" => "link", "link" => link}),
    do: %{facts | links: add_links(facts.links, [link])}

  defp apply_meta(facts, %{"kind" => "halted"}), do: %{facts | halted: true}
  defp apply_meta(facts, %{"kind" => "resumed"}), do: %{facts | halted: false}

  defp apply_meta(facts, %{"kind" => "provider", "provider" => name}),
    do: %{facts | moved_to: name}

  defp apply_meta(facts, %{
         "kind" => "memory_snapshot",
         "digest" => digest,
         "text" => text
       })
       when is_binary(digest) and is_binary(text),
       do: %{facts | memory_snapshot: text, memory_digest: digest}

  defp apply_meta(facts, _entry), do: facts

  defp add_links(links, more), do: Enum.uniq_by(links ++ more, &CosmoHost.Agent.link_key/1)

  # `original` is what was asked, before a plan is appended to `content`.
  defp queue_item(entry), do: InputQueue.item(entry)

  defp status(state) do
    turn = state.turn

    name =
      cond do
        state.stall != nil -> "held"
        turn != nil and turn.capacity_timer != nil -> "held"
        turn != nil and turn.quota_parked != nil -> "held"
        turn != nil and turn.pending != [] -> "awaiting_approval"
        turn != nil -> "running"
        state.halted -> "halted"
        state.prep != nil -> "planning"
        state.queue != [] -> "held"
        true -> "idle"
      end

    ended = Enum.find(state.records, &(&1["kind"] == "turn_end"))
    held = held(state, name, ended)

    %{
      "id" => state.id,
      "title" => state.title,
      "owner" => state.owner,
      "kind" => state.kind,
      "depth" => state.depth,
      "parent" => state.parent,
      "provider" => Provider.name(state.provider),
      "state" => name,
      "turn" => state.turn_no,
      "pending_approvals" => if(turn, do: shown_approvals(turn.pending), else: []),
      "queued" => length(state.queue),
      "inbox_pending" => length(state.inbox),
      "last_reason" => state.last_reason,
      "node_id" => state.node_id,
      "mode" => state.mode,
      "plan" => Redact.deep(state.plan),
      "questions" => shown_questions(state.questions),
      "effort" => state.effort,
      "workspace" => state.workspace || Workspace.root(),
      "usage" => %{
        # Newest first: nothing older than the turn's first record counts.
        "turn" =>
          state.records
          |> Enum.take_while(&(&1["turn"] >= state.turn_no))
          |> turn_usage(state.turn_no),
        "session" => state.usage,
        "models" => state.usage_models
      },
      "halted" => state.halted,
      "links" => state.links,
      "pending_fences" => EffectFence.pending_digests(state.records),
      "quota_park" => quota_view(turn, state.quota_park),
      "stall" => held,
      "held_reason" => held && held["reason"],
      "held_since" => held && held["since"],
      "last_error" => last_error(ended),
      "consecutive_denials" => if(turn, do: Map.get(turn, :denials_streak, 0), else: 0),
      "denial_breaker_threshold" => state.denial_breaker,
      "hard_stopped" =>
        (turn != nil and Map.get(turn, :denial_tripped, false)) or
          state.last_reason == "denial_breaker",
      "updated_at" => List.first(state.records)["at"],
      "planning" => state.prep != nil
    }
  end

  # Why nothing moves, and since when.
  defp held(%{stall: %{reason: reason, since: since}}, _name, _ended),
    do: %{"reason" => reason, "since" => since}

  defp held(%{turn: %{held_reason: reason, held_since: since}}, _name, _ended)
       when reason != nil,
       do: %{"reason" => reason, "since" => since}

  # Inputs left waiting by a turn that was refused start with the next submit.
  defp held(%{turn: nil}, "held", %{"at" => at} = ended),
    do: %{
      "reason" => "queued input waiting: the last turn ended " <> ended["reason"],
      "since" => at
    }

  defp held(%{turn: %{model_pid: pid}}, _name, _ended) when pid != nil do
    case Slots.queued(pid) do
      nil -> nil
      at -> %{"reason" => "waiting for a model slot: position #{at} in line", "since" => nil}
    end
  end

  defp held(_state, _name, _ended), do: nil

  defp new_id(prefix),
    do: prefix <> (:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower))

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
    entry =
      entry
      |> Redact.deep()
      |> then(&SecretVault.protect(state.secret_vault, &1))

    Phoenix.PubSub.broadcast(
      CosmoHost.PubSub,
      "agent:" <> state.id,
      {:agent_event, state.id, entry}
    )
  end

  # Every ended turn, for the processes that act between turns.
  defp announce(state, turn, reason, completed) do
    if completed, do: emit(state.id, :completed, reason)

    summary = %{
      "turn" => turn,
      "reason" => reason,
      "completed" => completed,
      "kind" => state.kind,
      "depth" => state.depth,
      "parent" => state.parent,
      "provider" => Provider.name(state.provider)
    }

    Phoenix.PubSub.broadcast(CosmoHost.PubSub, "agent:turns", {:agent_turn, state.id, summary})
  end

  @impl true
  def terminate(_reason, {:loading, id, _opts}) do
    ChildPool.cleanup_async(id)
    :ok
  end

  def terminate(_reason, %{id: id}) do
    ChildPool.cleanup_async(id)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  defp now, do: DateTime.to_iso8601(DateTime.utc_now())

  defp describe(reason), do: inspect(reason, limit: 20, printable_limit: 500)
end
