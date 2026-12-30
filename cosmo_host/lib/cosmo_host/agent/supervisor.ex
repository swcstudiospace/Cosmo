defmodule CosmoHost.Agent.Supervisor do
  @moduledoc """
  The agent engine's tree: the session registry, the task supervisor of
  providers and tools, the verifier of calls, the in-memory journal, graph and store, one temporary
  session process per live session, the job runner and guests behind the file
  and shell tools, and the processes that act between turns: memory, learning,
  goals, the scheduler, alerts and the tracker reports.
  """

  use Supervisor

  @spec start_link(term()) :: Supervisor.on_start()
  def start_link(arg), do: Supervisor.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    children = [
      {Registry, keys: :unique, name: CosmoHost.Agent.Registry},
      # Before the tasks that wait in it.
      CosmoHost.Agent.Provider.Slots,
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

    # What acts between turns has a tree and a restart budget of its own: a
    # crash loop in it, as on one bad persisted record, restarts no session.
    between_turns =
      {CosmoHost.TreeKeeper,
       name: CosmoHost.Agent.BetweenTurnsKeeper,
       tree_name: CosmoHost.Agent.BetweenTurns,
       strategy: :one_for_one,
       label: "agent between-turns tree",
       children:
         learning ++
           [
             CosmoHost.Agent.Alerts,
             CosmoHost.Agent.Goals,
             CosmoHost.Agent.Scheduler,
             CosmoHost.Agent.Curator,
             # The AgentOS side machine. It opens its port on first use.
             CosmoHost.AgentOs,
             # Rivet Actors, the same way.
             CosmoHost.Actors,
             # Not started without a configured tracker.
             CosmoHost.Tracker.Projector
           ]}

    resuming = [
      between_turns,
      CosmoHost.Agent.Reviver,
      # Nothing depends on the copying of journals to the ledger, so it is near
      # the end: its own failure restarts no session. Recovery comes after all
      # the session machinery, so that a restart of anything above takes the
      # pending sessions up again.
      CosmoHost.Agent.Journal.Audit,
      CosmoHost.Agent.Recovery
    ]

    Supervisor.init(children ++ resuming, strategy: :rest_for_one)
  end
end
