defmodule CosmoHost.Metrics do
  @moduledoc """
  The host's metrics in the Prometheus text format. Turns, tool calls, model
  requests and session events are counted from the agent engine's telemetry
  events since this process started; the rest is read at scrape time. The
  sessions that need someone take a listing of every session, so they are
  counted here, not in the scrape, which waits a short time for them and else
  reports the last count.
  """

  use GenServer

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.{Agent, Board, Dispatch, Readiness}

  @table __MODULE__
  @counted [:turn, :tool, :model]
  @session_event [:cosmo_host, :agent, :session]
  @events [@session_event] ++
            for(kind <- @counted, phase <- [:stop, :exception], do: [:cosmo, :agent, kind, phase])
  # The kinds `Agent.attention/0` gives a session that needs someone.
  @attention ~w(given_up held waiting_approval waiting_question provider_failed turn_failed needs_user
                unreadable)
  @attention_wait_ms 2_000
  @counters [
    {:turn, "cosmo_agent_turns_total", "reason", "Agent turns ended, by reason."},
    {:tool, "cosmo_agent_tool_calls_total", "outcome", "Agent tool calls, by outcome."},
    {:model, "cosmo_agent_model_requests_total", "outcome", "Agent model requests, by outcome."},
    {:session, "cosmo_agent_session_events_total", "event", "Agent session events, by event."}
  ]

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    :ets.new(@table, [:named_table, :public, write_concurrency: true])
    # A handler left by a killed predecessor is replaced.
    _ = :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, nil)
    # Turn ends arrive as telemetry, not over PubSub: a subscriber dies with
    # PubSub, and this process is a child of the application supervisor.
    # `cache` keeps idle stopped sessions from being loaded again; `dropped`
    # are those whose turn ended while a count was running.
    {:ok, %{task: nil, waiters: [], cache: %{}, dropped: []}}
  end

  @impl true
  def handle_call(:attention, from, state) do
    task = state.task || start_count(state.cache)
    {:noreply, %{state | task: task, waiters: [from | state.waiters]}}
  end

  @impl true
  def handle_cast({:turn_ended, id}, state) do
    dropped = if state.task, do: [id | state.dropped], else: []
    {:noreply, %{state | cache: Map.delete(state.cache, id), dropped: dropped}}
  end

  @impl true
  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    cache =
      case result do
        {counts, cache} ->
          :ets.insert(@table, {:attention, counts})
          Map.drop(cache, state.dropped)

        # The engine cannot say: no samples.
        nil ->
          :ets.delete(@table, :attention)
          state.cache
      end

    Enum.each(state.waiters, &GenServer.reply(&1, :ok))
    {:noreply, %{state | task: nil, waiters: [], cache: cache, dropped: []}}
  end

  defp start_count(cache) do
    Task.async(fn ->
      try do
        count_attention(cache)
      rescue
        _ -> nil
      catch
        _, _ -> nil
      end
    end)
  end

  # A held session whose process died is not counted as held: the reviver
  # resumes it or gives it up.
  defp count_attention(cache) do
    # A stopped session that waits can still change without a turn (given up,
    # cancelled), so only the idle ones are kept.
    idle = Map.filter(cache, fn {_id, status} -> status["state"] == "idle" end)
    {statuses, cache, _listing_error} = Agent.list_cached(idle)

    counts =
      statuses
      |> Agent.attention()
      |> Enum.reject(&(to_string(&1.kind) == "held" and Agent.whereis(&1.id) == nil))
      |> Enum.frequencies_by(&to_string(&1.kind))

    {counts, cache}
  end

  @doc false
  def handle_event(@session_event, _measurements, %{event: event, session: id}, _config) do
    # A crash or a give-up changes a stopped session without ending a turn.
    GenServer.cast(__MODULE__, {:turn_ended, id})
    count({:session, label(event)})
  end

  def handle_event([:cosmo, :agent, kind, phase], _measurements, metadata, _config) do
    with :turn <- kind, %{session_id: id} <- metadata do
      GenServer.cast(__MODULE__, {:turn_ended, id})
    end

    count({kind, label(value(kind, phase, metadata))})
  end

  defp count(key), do: :ets.update_counter(@table, key, 1, {key, 0})

  @doc "Every metric, in the Prometheus text exposition format."
  @spec render() :: iodata()
  def render do
    counts = @table |> :ets.tab2list() |> Enum.sort()
    mirror = mirror_stamp()

    [
      gauge("cosmo_agent_sessions_running", "Agent session processes running.", sessions()),
      attention(),
      for {kind, name, label, help} <- @counters do
        [
          header(name, help, "counter"),
          for {{^kind, value}, count} <- counts do
            [name, "{", label, "=\"", value, "\"} ", Integer.to_string(count), "\n"]
          end
        ]
      end,
      gauge(
        "cosmo_dispatch_in_flight",
        "Dispatched work orders not yet finished; absent when the ledger cannot say.",
        dispatch_in_flight()
      ),
      gauge(
        "cosmo_board_mirror_age_seconds",
        "Age of the mirrored board export; absent unless the Space is canonical and one is stored.",
        mirror_age(mirror)
      ),
      gauge(
        "cosmo_board_mirror_incomplete",
        "1 while a board import has started and not finished; absent as the age is.",
        mirror && if(mirror.incomplete, do: 1, else: 0)
      ),
      gauge("cosmo_beam_memory_bytes", "Memory allocated by the BEAM.", :erlang.memory(:total)),
      gauge("cosmo_beam_processes", "Processes on the BEAM.", :erlang.system_info(:process_count))
    ]
  end

  defp value(_kind, :exception, _metadata), do: "exception"
  defp value(:turn, :stop, metadata), do: metadata[:reason] || metadata[:outcome]
  defp value(:model, :stop, metadata), do: metadata[:outcome]

  defp value(:tool, :stop, metadata) do
    case metadata do
      %{outcome: outcome} when outcome != nil -> outcome
      %{ok: true} -> "ok"
      %{ok: false} -> "error"
      _ -> nil
    end
  end

  # Only short plain words become label values: no escaping, bounded series.
  defp label(nil), do: "unknown"

  defp label(value) when is_atom(value) and not is_boolean(value),
    do: label(Atom.to_string(value))

  defp label(value) when is_binary(value),
    do: if(Regex.match?(~r/\A[\w.:-]{1,64}\z/, value), do: value, else: "other")

  defp label(_value), do: "other"

  defp header(name, help, type),
    do: ["# HELP ", name, " ", help, "\n# TYPE ", name, " ", type, "\n"]

  defp gauge(name, help, nil), do: header(name, help, "gauge")

  defp gauge(name, help, value),
    do: [header(name, help, "gauge"), name, " ", Integer.to_string(value), "\n"]

  defp sessions do
    if Process.whereis(CosmoHost.Agent.Registry),
      do: Registry.count(CosmoHost.Agent.Registry),
      else: 0
  end

  # No samples until a count has succeeded.
  defp attention do
    name = "cosmo_agent_sessions_attention"

    try do
      GenServer.call(__MODULE__, :attention, @attention_wait_ms)
    catch
      # Still counting: the last count stands.
      :exit, _ -> :ok
    end

    [
      header(name, "Agent sessions that need someone, by kind.", "gauge"),
      case :ets.lookup(@table, :attention) do
        [] ->
          []

        [{:attention, counts}] ->
          for kind <- @attention do
            [name, "{kind=\"", kind, "\"} ", Integer.to_string(Map.get(counts, kind, 0)), "\n"]
          end
      end
    ]
  end

  # Nil when the host owns the board, nothing was mirrored or the ledger
  # cannot say.
  defp mirror_stamp do
    with :space <- Board.canonical(),
         {:ok, stamp} <- Readiness.bounded(&Board.mirror_stamp/0, nil) do
      stamp
    else
      _ -> nil
    end
  end

  # An export without a stamp is aged from its import.
  defp mirror_age(%{exported_at: exported_at, mirrored_at: mirrored_at}) do
    with iso when is_binary(iso) <- exported_at || mirrored_at,
         {:ok, at, _offset} <- DateTime.from_iso8601(iso) do
      max(0, DateTime.diff(DateTime.utc_now(), at))
    else
      _ -> nil
    end
  end

  defp mirror_age(nil), do: nil

  defp dispatch_in_flight do
    if Ledger.enabled?(), do: Readiness.bounded(&count_in_flight/0, nil)
  end

  defp count_in_flight do
    states = Enum.map_join(Dispatch.in_flight_states(), ",", &"'#{&1}'")

    case Ledger.query("SELECT count() FROM dispatches WHERE status IN (#{states})") do
      {:ok, [[n] | _]} when is_integer(n) -> n
      {:ok, [[n] | _]} when is_binary(n) -> String.to_integer(n)
      _ -> nil
    end
  end
end
