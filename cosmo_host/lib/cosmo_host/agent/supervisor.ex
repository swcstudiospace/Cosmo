defmodule CosmoHost.Agent.Supervisor do
  @moduledoc """
  The agent engine's tree: the session registry, the task supervisor of
  providers and tools, the in-memory journal and graph, and one `:transient`
  session process per live session.
  """

  use Supervisor

  @spec start_link(term()) :: Supervisor.on_start()
  def start_link(arg), do: Supervisor.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    children = [
      {Registry, keys: :unique, name: CosmoHost.Agent.Registry},
      {Task.Supervisor, name: CosmoHost.Agent.TaskSupervisor},
      CosmoHost.Agent.Journal.Memory,
      CosmoHost.Agent.Graph.Memory,
      {DynamicSupervisor,
       name: CosmoHost.Agent.SessionSupervisor,
       strategy: :one_for_one,
       max_restarts: 20,
       max_seconds: 10},
      CosmoHost.Agent.Reviver
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
