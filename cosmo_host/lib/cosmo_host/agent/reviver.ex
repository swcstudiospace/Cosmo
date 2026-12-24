defmodule CosmoHost.Agent.Reviver do
  @moduledoc """
  Sessions are temporary, so one that crashes takes nothing with it. This
  process brings it back from its journal after a backoff, and at boot resumes
  the sessions that still have work: a turn without an end, or an input no turn
  has admitted. After five crashes in a row a session is left stopped; any call
  on it revives it again.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Journal

  @attempts 5
  @stable_ms 60_000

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
    backoff = Application.get_env(:cosmo_host, :agent_revive_ms, {1_000, 60_000})
    {:ok, %{watched: %{}, crashes: %{}, backoff: backoff}, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, state), do: {:noreply, state |> boot(0) |> live_sessions()}

  @impl true
  def handle_call({:watch, id, pid, opts}, _from, state) do
    {:reply, :ok, watch_session(state, id, pid, opts)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    {session, watched} = Map.pop(state.watched, ref)
    state = %{state | watched: watched}

    case session do
      {id, _pid, opts} ->
        if clean?(reason),
          do: {:noreply, state},
          else: {:noreply, schedule(state, id, opts, Map.get(state.crashes, id, 0))}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:boot, failures}, state), do: {:noreply, boot(state, failures)}

  def handle_info({:resume, id, failures}, state) do
    loaded =
      try do
        Journal.default().load(id)
      rescue
        _ -> {:error, :corrupt_journal}
      catch
        _, _ -> {:error, :corrupt_journal}
      end

    case loaded do
      {:ok, records} ->
        # Spawned: Session.init synchronously watches, which would deadlock
        # against this process if it waited for the start itself.
        # A child is left stopped: after a restart no parent waits for it.
        if unfinished?(records) and not child?(records), do: spawn(fn -> revive(id, []) end)

      {:error, reason} ->
        Logger.warning("agent #{id}: journal unavailable: #{inspect(reason)}")
        retry(state, {:resume, id, failures + 1}, failures)
    end

    {:noreply, state}
  end

  def handle_info({:revive, id, opts}, state) do
    spawn(fn -> revive(id, opts) end)
    {:noreply, state}
  end

  def handle_info({:stable, id, pid}, state) do
    if Process.alive?(pid),
      do: {:noreply, %{state | crashes: Map.delete(state.crashes, id)}},
      else: {:noreply, state}
  end

  defp child?(records),
    do: match?(%{"kind_of" => "child"}, Enum.find(records, &(&1["kind"] == "session")))

  # The ledger may come up after the host: keep asking until it answers.
  defp boot(state, failures) do
    case Journal.default().sessions() do
      {:ok, ids} ->
        Enum.each(ids, &send(self(), {:resume, &1, 0}))

      {:error, reason} ->
        Logger.warning("agent reviver: journal unavailable: #{inspect(reason)}")
        retry(state, {:boot, failures + 1}, failures)
    end

    state
  end

  defp retry(%{backoff: {first, longest}}, message, failures) do
    delay = min(first * Integer.pow(2, min(failures, 16)), longest)
    Process.send_after(self(), message, delay)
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
    Process.send_after(self(), {:stable, id, pid}, @stable_ms)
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

  defp schedule(state, id, _opts, crashes) when crashes >= @attempts do
    Logger.error("agent #{id}: crashed #{crashes + 1} times in a row, left stopped")
    state
  end

  defp schedule(%{backoff: {first, longest}} = state, id, opts, crashes) do
    delay = min(first * Integer.pow(2, crashes), longest)
    Process.send_after(self(), {:revive, id, opts}, delay)
    put_in(state.crashes[id], crashes + 1)
  end

  defp revive(id, opts) do
    case Agent.revive(id, opts) do
      {:ok, _pid} -> :ok
      {:error, reason} -> Logger.warning("agent #{id}: not revived: #{inspect(reason)}")
    end
  end

  defp clean?(:normal), do: true
  defp clean?(:shutdown), do: true
  defp clean?({:shutdown, _}), do: true
  defp clean?(_), do: false
end
