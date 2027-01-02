defmodule CosmoHost.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    if Application.get_env(:cosmo_host, :boot_check, true), do: CosmoHost.BootCheck.run()
    CosmoHost.Agent.Drain.reset()

    children = [
      CosmoHostWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:cosmo_host, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: CosmoHost.PubSub},
      # The continuum (Wave 3): one process per node under a dynamic
      # supervisor, the JetStream flow connection, and the reconciler
      # that proves ledger == flow == machine history. Its own tree, so
      # its failures stay its own.
      {CosmoHost.TreeKeeper,
       name: CosmoHost.ContinuumSupervisor,
       tree_name: CosmoHost.Continuum.Supervisor,
       strategy: :rest_for_one,
       label: "continuum tree",
       children: continuum_children()},
      # The CognitiveOS runtime holder (L-19 readiness): keeps the
      # one live %Runtime{} the facade's route_transition/3 serves
      # when the seam's flag is on. The flag defaults off, so the
      # server idles until activation is gated on.
      CosmoHost.Cognitiveos.RuntimeServer,
      # The five connections (Wave 4): one supervised client process
      # per estate system, reaching its existing surface at its
      # admitted scope.
      {Registry, keys: :unique, name: CosmoHost.Connections.Registry},
      CosmoHost.Connections.Supervisor,
      # The LSP broker (Cosmo LSP B1): the ETS cache that outlives
      # any one session, the session registry, and the dynamic
      # supervisor over one GenServer per (workspace, server) pair.
      # Sessions start lazily on first use; an idle or crashed
      # server never counts against this supervisor's other
      # children beyond its own restart.
      CosmoHost.Lsp.Cache,
      {Registry, keys: :unique, name: CosmoHost.Lsp.ProcessRegistry},
      {DynamicSupervisor,
       name: CosmoHost.Lsp.ServerSupervisor, strategy: :one_for_one, max_children: 64},
      # The dispatch-wait surface (Wave 5): supervised waits on
      # bridge dispatches, surfaced as continuum events.
      CosmoHost.DispatchWait,
      # The tool-pack machinery (Cosmo tool re-port Wave 4): the
      # dynamic pack registry behind app_tools_load — mounts are
      # host-local state, restored to the built-in pack set on
      # restart.
      CosmoHost.ToolPacks,
      # The Personalised Books toolset (Books W3): the operational
      # store behind the book_* tools, mirroring into the books_*
      # ledger tables whenever the plane is enabled.
      CosmoHost.Books.Store,
      # The Storefront toolset (Storefront W3): its host-local ETS
      # ledger keeper and the Keepa token bucket (rate pacing for
      # the one external history feed; DESIGN §7/§8).
      CosmoHost.Storefront.StoreKeeper,
      CosmoHost.Connections.Keepa.TokenBucket,
      # The Learning Continuum (Learning programme Wave 3): the
      # supervised episode registry — episode open/close are host
      # operations with receipts, over the telemetry join.
      CosmoHost.Learning.Episodes,
      # The newest spans of the agent engine, for the trace read.
      CosmoHost.Tracing,
      # Counts the agent engine's telemetry for `GET /metrics`.
      CosmoHost.Metrics,
      # The one, cached, set of readiness checks behind `GET /ready`.
      CosmoHost.Readiness,
      # Periodic Solana devnet anchoring of closed ledger windows; idles
      # unless CosmoHost.Anchor.enabled?/0 is true.
      CosmoHost.Anchor.Worker,
      # GPC Wave 1 evidence-path protection (plan 3.1): the shared
      # write gate — evidence synchronous and first, telemetry-index
      # and checkpoint writes queued behind it in that shed order.
      CosmoHost.DataPlane.WriteGate,
      # The agent engine: one supervised process per agent session. Kept
      # apart for the same reason: its crash loop must leave the Endpoint up,
      # so that the operator can still act.
      {CosmoHost.TreeKeeper,
       name: CosmoHost.AgentKeeper,
       tree_name: CosmoHost.AgentTree,
       strategy: :one_for_one,
       label: "agent tree",
       children: [CosmoHost.Agent.Supervisor]},
      # Board replies to the sessions linked to their tasks. A tree of its own:
      # its crash loop stops no one else.
      {CosmoHost.TreeKeeper,
       name: CosmoHost.BoardBridgeKeeper,
       tree_name: CosmoHost.BoardBridgeTree,
       strategy: :one_for_one,
       label: "board bridge tree",
       children: [CosmoHost.Board.Bridge]},
      # Start to serve requests, typically the last entry
      CosmoHostWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: CosmoHost.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp continuum_children do
    [
      {Registry, keys: :unique, name: CosmoHost.Continuum.Registry},
      {DynamicSupervisor, name: CosmoHost.Continuum.NodeSupervisor, strategy: :one_for_one},
      CosmoHost.Continuum.Flow,
      CosmoHost.Continuum.Reconciler,
      # The lease/reaper sweep (edge-case fixes W1): lapsed leases
      # orphan their nodes and TTL-stale records are reaped, on a
      # supervised tick — no human census required.
      CosmoHost.Continuum.Sweeper,
      # The inert-layer activation (50 logic upgrades, L-15): the
      # currents worker ensures the layer's registry tables, defines
      # the host lifecycle stream and activates the host subscription
      # on boot. Fail-soft by design — a plane fault holds the pass,
      # never the tree.
      CosmoHost.EventCurrents.Activation,
      # The inert-layer activation (50 logic upgrades, L-16): the
      # mesh worker ensures the layer's registry tables and, once an
      # operator registrar token is provisioned, registers the host's
      # own first product (the continuum ledger itself). Fail-soft,
      # like the currents worker above.
      CosmoHost.DataMesh.Activation
    ]
  end

  # Stopping: running tool calls get to journal their results before the tree
  # goes down (deploy/cosmo-host.service sends SIGTERM to this process alone).
  @impl true
  def prep_stop(state) do
    CosmoHost.Agent.Drain.run()
    state
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CosmoHostWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
