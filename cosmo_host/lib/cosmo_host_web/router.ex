defmodule CosmoHostWeb.Router do
  use CosmoHostWeb, :router

  # Same-origin only: the console loads no third-party scripts, styles or frames.
  @content_security_policy Enum.join(
                             [
                               "default-src 'self'",
                               "style-src 'self' 'unsafe-inline'",
                               "img-src 'self' data:",
                               "base-uri 'self'",
                               "form-action 'self'",
                               "frame-ancestors 'none'"
                             ],
                             "; "
                           )

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CosmoHostWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @content_security_policy}
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :connector_api do
    plug :accepts, ["json"]
    plug CosmoHostWeb.Plugs.ConnectorAuth
  end

  scope "/", CosmoHostWeb do
    pipe_through :api

    get "/health", HealthController, :index

    # The continuum surface (Wave 3): receipts, scenario driving,
    # on-demand reconciliation, node reads and the held/gated board.
    post "/continuum/seed-receipt", ContinuumController, :seed_receipt
    post "/continuum/drive", ContinuumController, :drive
    post "/continuum/reconcile", ContinuumController, :reconcile
    get "/continuum/node", ContinuumController, :node
    get "/continuum/board", ContinuumController, :board

    # The five connections (Wave 4): status, live probes (each
    # recorded in the continuum), and the supervision kill proof.
    # The harness surface (Wave 5): continuum operations in the
    # kernel vocabulary, the HITL relay's answer leg, the kept
    # tools, skills-as-data, Swarm workpools, the dispatch-wait.
    post "/harness/op", HarnessController, :op
    post "/harness/gate-answer", HarnessController, :gate_answer
    get "/harness/graphs", HarnessController, :graphs
    get "/harness/node", HarnessController, :node
    get "/harness/receipts", HarnessController, :receipts
    get "/harness/health", HarnessController, :health
    get "/tools", HarnessController, :tools
    post "/tools/run", HarnessController, :run_tool
    get "/skills", HarnessController, :skills
    get "/skills/*name", HarnessController, :skill
    post "/workpool/open", HarnessController, :workpool_open
    post "/workpool/claim", HarnessController, :workpool_claim
    post "/workpool/block", HarnessController, :workpool_block
    post "/workpool/release", HarnessController, :workpool_release
    post "/workpool/complete", HarnessController, :workpool_complete
    post "/dispatch-wait", HarnessController, :dispatch_wait
    get "/dispatch-wait", HarnessController, :dispatch_wait_status

    get "/connections", ConnectionController, :index
    post "/connections/probe", ConnectionController, :probe
    post "/connections/kill", ConnectionController, :kill
  end

  scope "/connector", CosmoHostWeb do
    pipe_through :connector_api

    # The connector surface (repoint serving leg): exactly the kept
    # tools, behind the bearer-token plug. Loopback only.
    get "/tools", ConnectorController, :tools
    post "/tools/run", ConnectorController, :run_tool
  end

  scope "/", CosmoHostWeb do
    pipe_through :browser

    # The console face (Wave 6): LiveViews over the host's own
    # surfaces — continuum, connections, harness, telemetry. The
    # Agent Tasks Space remains the programme's record; this face
    # is the product surface and is wired to nothing outside the
    # host.
    live_session :console, layout: {CosmoHostWeb.Layouts, :console} do
      live "/console", ContinuumLive
      live "/console/connections", ConnectionsLive
      live "/console/harness", HarnessLive
      live "/console/telemetry", TelemetryLive
    end

    get "/", PageController, :home
  end
end
