defmodule CosmoHost.Agent.Reviver do
  @moduledoc """
  Sessions are temporary, so one that crashes takes nothing with it. This
  process brings it back from its journal after a delay that doubles from 250 ms
  to 30 s. After five failures in a row the session is given up, which is
  recorded in its journal (`CosmoHost.Agent.Warden`). A session that ran for 30 s,
  or ended cleanly, starts the count again. Taking up sessions at boot is
  `CosmoHost.Agent.Recovery`'s work.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Agent.{Journal, Warden}

  @attempts 5
  @stable_ms 30_000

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

  @doc "Whether a journal leaves work behind."
  @spec unfinished?([map()]) :: boolean()
  def unfinished?(records) do
    started = for %{"kind" => "turn_start", "turn" => n} <- records, into: MapSet.new(), do: n
    ended = for %{"kind" => "turn_end", "turn" => n} <- records, into: MapSet.new(), do: n
    admitted = for %{"kind" => "input", "id" => id} <- records, into: MapSet.new(), do: id

    not MapSet.subset?(started, ended) or
      Enum.any?(records, fn
        %{"kind" => "queued", "id" => id} -> not MapSet.member?(admitted, id)
        _ -> false
      end)
  end

  @impl true
  def init(_opts) do
    backoff = Application.get_env(:cosmo_host, :agent_revive_ms, {250, 30_000})

    {:ok,
     %{
       watched: %{},
       crashes: %{},
       unrecorded: %{},
       give_up_refs: %{},
       tokens: :ets.new(:cosmo_reviver_give_ups, [:set, :public]),
       backoff: backoff
     }, {:continue, :live}}
  end

  @impl true
  def handle_continue(:live, state), do: {:noreply, live_sessions(state)}

  @impl true
  def handle_call({:watch, id, pid, opts}, _from, state) do
    {:reply, :ok, watch_session(state, id, pid, opts)}
  end

  def handle_call({:forget, id}, _from, state) do
    state = drop_give_up(state, id)
    {:reply, :ok, %{state | crashes: Map.delete(state.crashes, id)}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Map.pop(state.give_up_refs, ref) do
      {nil, _refs} ->
        {session, watched} = Map.pop(state.watched, ref)
        state = %{state | watched: watched}

        case session do
          {id, _pid, opts} ->
            # A clean stop leaves the failure count: only a stable run or an
            # operator revival clears it.
            if clean?(reason),
              do: {:noreply, state},
              else: {:noreply, failed(state, id, opts)}

          nil ->
            {:noreply, state}
        end

      {id, refs} ->
        state = %{state | give_up_refs: refs}
        {:noreply, give_up_failed(state, id, {:error, reason})}
    end
  end

  def handle_info({ref, result}, state) when is_reference(ref) do
    case Map.pop(state.give_up_refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {id, refs} ->
        Process.demonitor(ref, [:flush])
        {:noreply, give_up_failed(%{state | give_up_refs: refs}, id, result)}
    end
  end

  def handle_info({:revive, id, opts}, state) do
    # Spawned: Session.init synchronously watches, which would deadlock against
    # this process if it waited for the start itself.
    spawn(fn -> revive(id, opts) end)
    {:noreply, state}
  end

  def handle_info({:give_up, id, journal, failures}, state) do
    # A call may have started it in the meantime: then it is not given up.
    state = drop_give_up(state, id)

    if Agent.whereis(id) == nil,
      do: {:noreply, start_give_up(state, id, journal, failures)},
      else: {:noreply, state}
  end

  def handle_info({:stable, id, pid}, state) do
    if Process.alive?(pid),
      do: {:noreply, %{state | crashes: Map.delete(state.crashes, id)}},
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

  defp failed(state, id, opts) do
    crashes = Map.get(state.crashes, id, 0) + 1
    state = put_in(state.crashes[id], crashes)

    if crashes < @attempts do
      Process.send_after(self(), {:revive, id, opts}, delay(state, crashes - 1))
      state
    else
      Logger.error("agent #{id}: failed #{crashes} times in a row, given up")
      journal = Keyword.get_lazy(opts, :journal, &Journal.default/0)
      start_give_up(drop_give_up(state, id), id, journal, 0)
    end
  end

  # A record still to be written is not written once the operator revived.
  defp drop_give_up(state, id) do
    {entry, unrecorded} = Map.pop(state.unrecorded, id)

    if entry do
      if entry.timer, do: Process.cancel_timer(entry.timer)
      # The write checks this token under Warden's lock.
      :ets.delete(state.tokens, id)
    end

    %{state | unrecorded: unrecorded}
  end

  # Written beside this process, before a start that waits in `watch` reads the
  # journal. A write that fails is tried until it holds: the session does not
  # run meanwhile, and the Reviver stays free for other sessions.
  defp start_give_up(state, id, journal, failures) do
    token = make_ref()
    :ets.insert(state.tokens, {id, token})
    tokens = state.tokens

    %Task{ref: ref} =
      Task.Supervisor.async_nolink(CosmoHost.Agent.TaskSupervisor, fn ->
        Warden.record_if(journal, id, "gave_up", fn ->
          :ets.lookup(tokens, id) == [{id, token}]
        end)
      end)

    entry = %{journal: journal, failures: failures, token: token, timer: nil, ref: ref}

    %{
      state
      | unrecorded: Map.put(state.unrecorded, id, entry),
        give_up_refs: Map.put(state.give_up_refs, ref, id)
    }
  end

  defp give_up_failed(state, id, result) do
    case Map.get(state.unrecorded, id) do
      %{token: token, journal: journal, failures: failures} ->
        case result do
          :ok ->
            :ets.delete(state.tokens, id)
            %{state | unrecorded: Map.delete(state.unrecorded, id)}

          {:error, reason} when reason in [:corrupt_journal, :not_found] ->
            Logger.error("agent #{id}: giving up is not recorded: #{inspect(reason)}")
            :ets.delete(state.tokens, id)
            %{state | unrecorded: Map.delete(state.unrecorded, id)}

          {:error, reason} ->
            Logger.warning("agent #{id}: giving up is not recorded yet: #{inspect(reason)}")
            retry(state, id, journal, failures + 1, token)

          _other ->
            retry(state, id, journal, failures + 1, token)
        end

      nil ->
        state
    end
  end

  defp retry(state, id, journal, failures, token) do
    timer = Process.send_after(self(), {:give_up, id, journal, failures}, delay(state, failures))

    entry = %{journal: journal, failures: failures, token: token, timer: timer, ref: nil}
    %{state | unrecorded: Map.put(state.unrecorded, id, entry)}
  end

  defp delay(%{backoff: {first, longest}}, failures),
    do: min(first * Integer.pow(2, min(failures, 16)), longest)

  defp revive(id, opts) do
    case Agent.revive(id, opts) do
      {:ok, _pid} -> :ok
      {:error, reason} -> Logger.warning("agent #{id}: not revived: #{inspect(reason)}")
    end
  end

  defp clean?(:normal), do: true
  defp clean?(:shutdown), do: true
  defp clean?({:shutdown, _}), do: true
  # The start of a session that was given up is refused, which is no failure.
  defp clean?(:gave_up), do: true
  defp clean?(_), do: false
end
