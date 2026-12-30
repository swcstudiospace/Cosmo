defmodule CosmoHost.ContinuumSupervisor do
  @moduledoc """
  Keeps the continuum tree (`Registry`, `NodeSupervisor`, `Flow`,
  `Reconciler`; `rest_for_one`) isolated from the rest of the host.

  A crash loop exhausts the tree's restart intensity and ends the
  tree. This process then starts it again after a backoff, so the
  failure never counts against the application supervisor and cannot
  take down the Endpoint or the connections.
  """

  use GenServer, shutdown: :infinity

  require Logger

  @min_backoff_ms 1_000
  @max_backoff_ms 30_000
  @stable_ms 60_000

  @doc "Start the keeper and, under it, the continuum tree."
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    Process.flag(:trap_exit, true)
    {:ok, start_tree(%{tree: nil, backoff_ms: @min_backoff_ms, started_at: 0})}
  end

  @impl true
  # A deliberate stop stays stopped. A tree that gave up exits `:shutdown`.
  def handle_info({:EXIT, pid, :normal}, %{tree: pid} = state),
    do: {:noreply, %{state | tree: nil}}

  def handle_info({:EXIT, pid, reason}, %{tree: pid} = state) do
    stable? = System.monotonic_time(:millisecond) - state.started_at > @stable_ms
    backoff_ms = if stable?, do: @min_backoff_ms, else: state.backoff_ms

    Logger.error("continuum tree stopped (#{inspect(reason)}); restarting in #{backoff_ms}ms")
    Process.send_after(self(), :start, backoff_ms)

    {:noreply, %{state | tree: nil, backoff_ms: min(backoff_ms * 2, @max_backoff_ms)}}
  end

  def handle_info(:start, %{tree: nil} = state), do: {:noreply, start_tree(state)}
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{tree: tree}) do
    if tree, do: Supervisor.stop(tree, :shutdown)
  end

  defp start_tree(state) do
    children = [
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

    opts = [strategy: :rest_for_one, name: CosmoHost.Continuum.Supervisor]

    case Supervisor.start_link(children, opts) do
      {:ok, tree} ->
        %{state | tree: tree, started_at: System.monotonic_time(:millisecond)}

      {:error, reason} ->
        Logger.error("continuum tree failed to start: #{inspect(reason)}")
        Process.send_after(self(), :start, state.backoff_ms)
        %{state | backoff_ms: min(state.backoff_ms * 2, @max_backoff_ms)}
    end
  end
end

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
      # The continuum (Wave 3): one process per node under a dynamic
      # supervisor, the JetStream flow connection, and the reconciler
      # that proves ledger == flow == machine history. Its own tree, so
      # its failures stay its own.
      CosmoHost.ContinuumSupervisor,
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
      # The agent engine: one supervised process per agent session.
      CosmoHost.Agent.Supervisor,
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
