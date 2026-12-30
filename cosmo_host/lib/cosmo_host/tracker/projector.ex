defmodule CosmoHost.Tracker.Projector do
  @moduledoc """
  Reports linked sessions to their trackers. It compares rather than queues:
  every minute, and shortly after a turn ends, each linked session whose state
  differs from what was last written is written again. That covers a restart,
  an outage and every state that no event announces. Without a configured
  tracker it does not start.
  """

  use GenServer

  require Logger

  alias CosmoHost.Agent
  alias CosmoHost.Tracker

  @interval_ms 60_000
  @debounce_ms 2_000

  @doc "Options: `:trackers` (default `Tracker.configured/0`), `:interval_ms`, `:name`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    trackers = Keyword.get_lazy(opts, :trackers, &Tracker.configured/0)

    if trackers == %{} do
      :ignore
    else
      interval = Keyword.get(opts, :interval_ms, @interval_ms)

      GenServer.start_link(__MODULE__, {trackers, interval},
        name: Keyword.get(opts, :name, __MODULE__)
      )
    end
  end

  @doc "Compare and write now."
  @spec reconcile(GenServer.server()) :: :ok
  def reconcile(server \\ __MODULE__), do: GenServer.call(server, :reconcile, :infinity)

  @impl true
  def init({trackers, interval}) do
    :ok = Agent.subscribe_turns()
    :ok = Agent.subscribe_writes()
    send(self(), :tick)

    {:ok, %{trackers: trackers, interval: interval, cache: %{}, written: %{}, debounce: nil}}
  end

  @impl true
  def handle_call(:reconcile, _from, state), do: {:reply, :ok, project(state)}

  @impl true
  def handle_info(:tick, state) do
    state = project(state)
    Process.send_after(self(), :tick, state.interval)
    {:noreply, state}
  end

  def handle_info({:agent_turn, id, _summary}, state), do: {:noreply, changed(state, id)}
  def handle_info({:agent_written, id}, state), do: {:noreply, changed(state, id)}

  def handle_info(:turns, state), do: {:noreply, project(%{state | debounce: nil})}

  defp changed(state, id) do
    debounce = state.debounce || Process.send_after(self(), :turns, @debounce_ms)
    %{state | cache: Map.delete(state.cache, id), debounce: debounce}
  end

  defp project(state) do
    # A stopped session that waits can still change without a turn (given up,
    # cancelled), so only the idle ones are kept.
    idle = Map.filter(state.cache, fn {_id, status} -> status["state"] == "idle" end)
    # An unreadable listing still gives the running sessions; the next pass lists again.
    {statuses, cache, _listing_error} = Agent.list_cached(idle)

    written =
      for view <- statuses, link <- view["links"] || [], reduce: %{} do
        written -> report(state, written, view, link)
      end

    %{state | cache: cache, written: written}
  end

  defp report(state, written, view, %{"system" => system, "key" => key} = link) do
    at = {view["id"], system, key}
    digest = digest(view)

    case state.trackers do
      %{^system => {tracker, config}} ->
        with false <- state.written[at] == digest,
             {:error, reason} <- tracker.upsert(link, view, config) do
          Logger.warning("tracker: #{view["id"]} not written to #{system}:#{key}: #{reason}")
          written
        else
          _written -> Map.put(written, at, digest)
        end

      %{} ->
        written
    end
  end

  defp digest(view) do
    {view["state"], view["halted"], view["last_reason"],
     Enum.map(view["pending_approvals"] || [], & &1["id"]),
     Enum.map(view["questions"] || [], & &1["id"])}
  end
end
