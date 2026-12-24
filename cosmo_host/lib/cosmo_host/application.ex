defmodule CosmoHost.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    if Application.get_env(:cosmo_host, :boot_check, true), do: CosmoHost.BootCheck.run()

    children = [
      CosmoHostWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:cosmo_host, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: CosmoHost.PubSub},
      # Supervised worker under continuous load — the W2 supervision proof
      # kills this process and watches the supervisor raise it.
      CosmoHost.LoadWorker,
      # The continuum (Wave 3): one process per node under a dynamic
      # supervisor, the JetStream flow connection, and the reconciler
      # that proves ledger == flow == machine history.
      {Registry, keys: :unique, name: CosmoHost.Continuum.Registry},
      {DynamicSupervisor, name: CosmoHost.Continuum.NodeSupervisor, strategy: :one_for_one},
      CosmoHost.Continuum.Flow,
      CosmoHost.Continuum.Reconciler,
      # The five connections (Wave 4): one supervised client process
      # per estate system, reaching its existing surface at its
      # admitted scope.
      {Registry, keys: :unique, name: CosmoHost.Connections.Registry},
      CosmoHost.Connections.Supervisor,
      # The dispatch-wait surface (Wave 5): supervised waits on
      # bridge dispatches, surfaced as continuum events.
      CosmoHost.DispatchWait,
      # The Learning Continuum (Learning programme Wave 3): the
      # supervised episode registry — episode open/close are host
      # operations with receipts, over the telemetry join.
      CosmoHost.Learning.Episodes,
      # Start to serve requests, typically the last entry
      CosmoHostWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: CosmoHost.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CosmoHostWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
