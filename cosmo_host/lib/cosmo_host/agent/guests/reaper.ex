defmodule CosmoHost.Agent.Guests.Reaper do
  @moduledoc false
  # A child or review session runs one turn and nothing waits for it afterwards: its guest is
  # discarded when that turn ends. Any other guest is discarded by its keeper once idle; the reaper
  # gives one to every guest that has none, as after a restart of the host.

  use GenServer

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Guests.Nomad

  require Logger

  @one_shot ["child", "review"]

  def start_link(config), do: GenServer.start_link(__MODULE__, config)

  @impl true
  def init(config) do
    :ok = Agent.subscribe_turns()
    if config.idle_timeout != :infinity, do: send(self(), :sweep)
    {:ok, config}
  end

  @impl true
  def handle_info({:agent_turn, session_id, %{"kind" => kind}}, state) when kind in @one_shot do
    Task.Supervisor.start_child(CosmoHost.Agent.TaskSupervisor, fn ->
      with {:error, message} <- Guests.discard(session_id),
           do: Logger.warning("agent #{session_id}: guest not discarded: #{message}")
    end)

    {:noreply, state}
  end

  def handle_info(:sweep, config) do
    # One listing of Nomad's jobs gives each found session's jobs, so a sweep asks it once.
    with {:ok, groups} <- Nomad.live(config.nomad),
         do: Enum.each(groups, fn {key, jobs} -> Guests.keep(key, jobs) end)

    Process.send_after(self(), :sweep, max(div(config.idle_timeout, 2), 50))
    {:noreply, config}
  end

  def handle_info(_other, state), do: {:noreply, state}
end
