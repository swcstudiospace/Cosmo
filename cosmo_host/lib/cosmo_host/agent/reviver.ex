defmodule CosmoHost.Agent.Reviver do
  @moduledoc """
  Sessions are temporary, so one that crashes takes nothing with it. This
  process brings it back from its journal after a delay that doubles from 250 ms
  to 30 s. After five failures in a row that span at least
  `:agent_give_up_after_ms` (2 min) the session is given up, which is recorded in
  its journal (`CosmoHost.Agent.Warden`): a short fault shared by many sessions
  gives none of them up. A session that ran for 30 s, or ended cleanly, starts
  the count again. A revival that fails before a process starts, as while the
  journal is unavailable, is tried again without being counted, unless it would
  be refused again (`permanent?/1`). Taking up sessions at boot is
  `CosmoHost.Agent.Recovery`'s work.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Redact, Session, Warden}
  alias CosmoHost.Telemetry

  @attempts 5
  @stable_ms 30_000
  @give_up_after_ms 120_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Watch the calling session process, keeping the options that revive it."
  @spec watch(String.t(), keyword()) :: :ok
  def watch(session_id, opts) do
    opts =
      opts
      |> Keyword.take([:provider, :journal, :graph, :tools, :backoff_ms, :hooks, :preparation])
      |> case do
        opts ->
          case Keyword.get(opts, :tools) do
            nil ->
              opts

            tools ->
              if match?({:ok, _}, CosmoHost.Agent.Tools.validate(tools)),
                do: opts,
                else: Keyword.delete(opts, :tools)
          end
      end

    # Synchronous, so the monitor is in place before the session can crash
    # unwatched; a reviver restart is covered by the boot rescan.
    GenServer.call(__MODULE__, {:watch, session_id, self(), opts})
  catch
    :exit, _ -> :ok
  end

  @doc """
  Forget the failures counted against a session, and any give-up still to be
  written. A reviver that does not answer in `:agent_forget_ms` (5 s) may yet
  write one: `{:error, :reviver_busy}`.
  """
  @spec forget(String.t()) :: :ok | {:error, :reviver_busy}
  def forget(session_id) do
    timeout = Application.get_env(:cosmo_host, :agent_forget_ms, 5_000)
    GenServer.call(__MODULE__, {:forget, session_id}, timeout)
  catch
    :exit, {:timeout, _} -> {:error, :reviver_busy}
    # A reviver that is not up holds nothing against the session.
    :exit, _ -> :ok
  end

  @doc "Whether a revival refused for this reason would be refused again."
  @spec permanent?(term()) :: boolean()
  def permanent?({:invalid_tool, _}), do: true

  def permanent?(reason),
    do:
      reason in [
        :gave_up,
        :not_found,
        :invalid_provider,
        :invalid_tools,
        :duplicate_tool_name
      ]

  @doc "Whether a journal leaves work behind."
  @spec unfinished?([map()]) :: boolean()
  def unfinished?(records) do
    started = for %{"kind" => "turn_start", "turn" => n} <- records, into: MapSet.new(), do: n
    ended = for %{"kind" => "turn_end", "turn" => n} <- records, into: MapSet.new(), do: n

    not MapSet.subset?(started, ended) or queued(records) != []
  end

  @doc "The `queued` records neither admitted to a turn nor withdrawn."
  @spec queued([map()]) :: [map()]
  def queued(records) do
    gone =
      for %{"kind" => kind, "id" => id} <- records,
          kind in ["input", "withdrawn"],
          into: MapSet.new(),
          do: id

    for %{"kind" => "queued", "id" => id} = record <- records,
        not MapSet.member?(gone, id),
        do: record
  end

  @doc "The number of the last started turn when it has no end, of records oldest first."
  @spec open_turn([map()]) :: non_neg_integer() | nil
  def open_turn(records) do
    case records |> Enum.filter(&(&1["kind"] == "turn_start")) |> List.last() do
      %{"turn" => n} ->
        if not Enum.any?(records, &(&1["kind"] == "turn_end" and &1["turn"] == n)), do: n

      nil ->
        nil
    end
  end

  @doc "The background jobs a journal says were started and did not end."
  @spec open_jobs([map()]) :: [String.t()]
  def open_jobs(records) do
    ended = for %{"kind" => "job_end", "id" => id} <- records, into: MapSet.new(), do: id

    for %{"kind" => "job_start", "id" => id} <- records,
        not MapSet.member?(ended, id),
        do: id
  end

  @impl true
  def init(_opts) do
    state = %{
      watched: %{},
      # Per session: failures in a row, when the first of them was, the timer of
      # the next revival, and uncounted retries of revivals that started nothing.
      crashes: %{},
      since: %{},
      pending: %{},
      retries: %{},
      unrecorded: %{},
      backoff: Application.get_env(:cosmo_host, :agent_revive_ms, {250, 30_000})
    }

    {:ok, state, {:continue, :live}}
  end

  @impl true
  def handle_continue(:live, state), do: {:noreply, live_sessions(state)}

  @impl true
  def handle_call({:watch, id, pid, opts}, _from, state) do
    {:reply, :ok, watch_session(state, id, pid, opts)}
  end

  def handle_call({:forget, id}, _from, state) do
    {:reply, :ok, state |> drop_give_up(id) |> clear(id)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    {session, watched} = Map.pop(state.watched, ref)
    state = %{state | watched: watched}

    case session do
      {id, _pid, opts} ->
        if clean?(reason) do
          {:noreply, clear(state, id)}
        else
          reason = describe(reason)
          Session.emit(id, :revive_failed, reason)
          {:noreply, failed(state, id, opts, reason)}
        end

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:revive, id, opts}, state) do
    # Spawned: Session.init synchronously watches, which would deadlock against
    # this process if it waited for the start itself.
    reviver = self()
    spawn(fn -> revive(id, opts, reviver) end)

    {:noreply,
     %{
       state
       | pending: Map.delete(state.pending, id),
         retries: Map.put_new(state.retries, id, 0)
     }}
  end

  def handle_info({:revive_failed, id, opts, reason}, state) do
    # Forgotten since, or the death of the process it started is counted already.
    if not is_map_key(state.retries, id) or is_map_key(state.pending, id) do
      {:noreply, state}
    else
      Session.emit(id, :revive_failed, describe(reason))

      cond do
        permanent?(reason) ->
          {:noreply, clear(state, id)}

        reason == :corrupt_journal ->
          {:noreply, failed(state, id, opts, describe(reason))}

        true ->
          {tried, retries} = Map.get_and_update!(state.retries, id, &{&1, &1 + 1})
          {:noreply, schedule(%{state | retries: retries}, id, opts, delay(state, tried))}
      end
    end
  end

  def handle_info({:give_up, id, journal, failures, reason}, state) do
    # A call may have started it in the meantime: then it is not given up.
    state = drop_give_up(state, id)

    if Agent.whereis(id) == nil,
      do: {:noreply, give_up(state, id, journal, failures, reason)},
      else: {:noreply, state}
  end

  def handle_info({:stable, id, pid}, state) do
    if Process.alive?(pid),
      do: {:noreply, clear(state, id)},
      else: {:noreply, state}
  end

  defp watch_session(state, id, pid, opts) do
    state =
      Enum.reduce(state.watched, state, fn {ref, {_id, watched_pid, _opts}}, acc ->
        if watched_pid == pid do
          Process.demonitor(ref, [:flush])
          %{acc | watched: Map.delete(acc.watched, ref)}
        else
          acc
        end
      end)

    ref = Process.monitor(pid)
    stable = Application.get_env(:cosmo_host, :agent_stable_ms, @stable_ms)
    Process.send_after(self(), {:stable, id, pid}, stable)
    put_in(state.watched[ref], {id, pid, opts})
  end

  # A reviver restart loses its watched map; rescan the registry so live
  # sessions are monitored again (with default revive opts).
  defp live_sessions(state) do
    try do
      CosmoHost.Agent.Registry
      |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
      |> Enum.reduce(state, fn {id, pid}, acc -> watch_session(acc, id, pid, []) end)
    rescue
      _ -> state
    end
  end

  defp describe(reason),
    do: reason |> inspect(limit: 20, printable_limit: 500) |> Redact.scrub()

  defp failed(state, id, opts, reason) do
    now = System.monotonic_time(:millisecond)
    crashes = Map.get(state.crashes, id, 0) + 1
    since = Map.get(state.since, id, now)
    state = put_in(state.crashes[id], crashes)
    state = put_in(state.since[id], since)
    window = Application.get_env(:cosmo_host, :agent_give_up_after_ms, @give_up_after_ms)

    if crashes < @attempts or now - since < window do
      schedule(state, id, opts, delay(state, crashes - 1))
    else
      Logger.error("agent #{id}: failed #{crashes} times in a row, given up")
      Session.emit(id, :gave_up, reason)
      journal = Keyword.get_lazy(opts, :journal, &Journal.default/0)
      give_up(state |> drop_give_up(id) |> clear(id), id, journal, 0, reason)
    end
  end

  # One revival is waited for at a time.
  defp schedule(state, id, opts, delay) do
    cancel(state.pending[id])
    put_in(state.pending[id], Process.send_after(self(), {:revive, id, opts}, delay))
  end

  defp clear(state, id) do
    {timer, pending} = Map.pop(state.pending, id)
    cancel(timer)

    %{
      state
      | pending: pending,
        crashes: Map.delete(state.crashes, id),
        since: Map.delete(state.since, id),
        retries: Map.delete(state.retries, id)
    }
  end

  defp cancel(nil), do: :ok
  defp cancel(timer), do: Process.cancel_timer(timer)

  # A record still to be written is not written once the operator revived.
  defp drop_give_up(state, id) do
    {timer, unrecorded} = Map.pop(state.unrecorded, id)
    cancel(timer)
    %{state | unrecorded: unrecorded}
  end

  # Written here, before a start that waits in `watch` reads the journal. A write
  # that fails is tried until it holds: the session does not run meanwhile.
  defp give_up(state, id, journal, failures, cause) do
    case Warden.record(journal, id, "gave_up", %{"reason" => cause}) do
      :ok ->
        Telemetry.record_later("agent.gave_up", "recorded", cause, "agent/" <> id)
        state

      # Nothing that could be written to, and nothing that could run.
      {:error, reason} when reason in [:corrupt_journal, :not_found] ->
        Logger.error("agent #{id}: giving up is not recorded: #{inspect(reason)}")
        detail = "journal not written: #{inspect(reason)}"
        Telemetry.record_later("agent.gave_up", "unrecorded", detail, "agent/" <> id)
        state

      {:error, reason} ->
        Logger.warning("agent #{id}: giving up is not recorded yet: #{inspect(reason)}")
        message = {:give_up, id, journal, failures + 1, cause}
        timer = Process.send_after(self(), message, delay(state, failures))
        put_in(state.unrecorded[id], timer)
    end
  end

  defp delay(%{backoff: {first, longest}}, failures),
    do: min(first * Integer.pow(2, min(failures, 16)), longest)

  defp revive(id, opts, reviver) do
    case Agent.revive(id, opts) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        Logger.warning("agent #{id}: not revived: #{inspect(reason)}")
        send(reviver, {:revive_failed, id, opts, reason})
    end
  end

  defp clean?(:normal), do: true
  defp clean?(:shutdown), do: true
  # Also the start of a session that was given up, which is refused.
  defp clean?({:shutdown, _}), do: true
  defp clean?(_), do: false
end
