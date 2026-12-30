defmodule CosmoHost.Agent.Supervisor do
  @moduledoc """
  The agent engine's tree: the session registry, the task supervisor of
  providers and tools, the verifier of calls, the in-memory journal, graph and store, one temporary
  session process per live session, the job runner and guests behind the file
  and shell tools, and the processes that act between turns: memory, learning,
  goals and the scheduler.
  """

  use Supervisor

  @spec start_link(term()) :: Supervisor.on_start()
  def start_link(arg), do: Supervisor.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    children = [
      {Registry, keys: :unique, name: CosmoHost.Agent.Registry},
      {Task.Supervisor, name: CosmoHost.Agent.TaskSupervisor},
      CosmoHost.Agent.Verifier,
      CosmoHost.Agent.DistroVerifier,
      CosmoHost.Agent.Journal.Memory,
      CosmoHost.Agent.Graph.Memory,
      {DynamicSupervisor,
       name: CosmoHost.Agent.SessionSupervisor,
       strategy: :one_for_one,
       max_restarts: 20,
       max_seconds: 10},
      CosmoHost.Agent.Scheduler.Store.Memory,
      CosmoHost.Agent.Memory,
      CosmoHost.Agent.Guests,
      CosmoHost.Agent.Jobs
    ]

    # These hear turn ends, so they start before the reviver resumes sessions.
    # Tests turn the learner off and start their own.
    learning =
      if Application.get_env(:cosmo_host, :agent_learning, true),
        do: [CosmoHost.Agent.Learning],
        else: []

    between_turns = [
      CosmoHost.Agent.Goals,
      CosmoHost.Agent.Reviver,
      CosmoHost.Agent.Scheduler,
      CosmoHost.Agent.Curator,
      # Nothing depends on the copying of journals to the ledger, so it is near
      # the end: its own failure restarts no session. Recovery comes after all
      # the session machinery, so that a restart of anything above takes the
      # pending sessions up again.
      CosmoHost.Agent.Journal.Audit,
      CosmoHost.Agent.Recovery,
      # The AgentOS side machine. Nothing above depends on it, so it is last:
      # its failure restarts nothing else. It opens its port on first use.
      CosmoHost.AgentOs,
      # Rivet Actors, the same way: its port opens on first use.
      CosmoHost.Actors
    ]

    Supervisor.init(children ++ learning ++ between_turns, strategy: :rest_for_one)
  end
end
