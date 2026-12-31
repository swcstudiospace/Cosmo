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

  pipeline :operator_api do
    plug :accepts, ["json"]
    plug CosmoHostWeb.Plugs.OperatorAuth
  end

  # Operator token, any Accept header: scrapers ask for text formats.
  pipeline :operator_scrape do
    plug CosmoHostWeb.Plugs.OperatorAuth
  end

  pipeline :operator_browser do
    plug CosmoHostWeb.Plugs.OperatorAuth, mode: :browser
  end

  pipeline :connector_api do
    plug :accepts, ["json"]
    plug CosmoHostWeb.Plugs.ConnectorAuth
  end

  # Tracker webhooks: signed by the sender, no bearer token. The only paths an
  # ingress may forward (docs/deployment.md).
  pipeline :github_hook do
    plug CosmoHostWeb.Plugs.WebhookAuth, :github
  end

  pipeline :plane_hook do
    plug CosmoHostWeb.Plugs.WebhookAuth, :plane
  end

  scope "/hooks", CosmoHostWeb do
    pipe_through :github_hook

    post "/github", HookController, :github
  end

  scope "/hooks", CosmoHostWeb do
    pipe_through :plane_hook

    post "/plane", HookController, :plane
  end

  scope "/", CosmoHostWeb do
    pipe_through :api

    get "/health", HealthController, :index
    get "/ready", OpsController, :ready
  end

  scope "/", CosmoHostWeb do
    pipe_through :operator_scrape

    get "/metrics", OpsController, :metrics

    # Live tool output (SSE) and its replay: any Accept header, since SSE
    # clients ask for text/event-stream while the operator token is checked
    # the same way as the JSON surface.
    get "/agent/sessions/:id/tool_calls/:call_id/stream", AgentController, :tool_stream
    get "/agent/sessions/:id/tool_calls/:call_id/chunks", AgentController, :tool_stream_replay
  end

  # Everything else on the JSON surface is operator-only (bearer token).
  scope "/", CosmoHostWeb do
    pipe_through :operator_api

    # The continuum surface (Wave 3): receipts, scenario driving,
    # on-demand reconciliation, node reads and the held/gated board.
    post "/continuum/seed-receipt", ContinuumController, :seed_receipt
    post "/continuum/drive", ContinuumController, :drive
    post "/continuum/reconcile", ContinuumController, :reconcile
    get "/continuum/node", ContinuumController, :node
    get "/continuum/board", ContinuumController, :board

    # The operator's reply on a board task's thread.
    post "/board/tasks/:id/replies", BoardController, :reply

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
    # The work orders in flight, and the operator's cancel of one.
    get "/dispatches", HarnessController, :dispatches
    post "/dispatches/:id/cancel", HarnessController, :cancel_dispatch

    get "/connections", ConnectionController, :index
    post "/connections/probe", ConnectionController, :probe
    post "/connections/kill", ConnectionController, :kill

    # The agent engine (`CosmoHost.Agent`): sessions, their
    # transcripts, input, approval answers and cancel.
    post "/agent/sessions", AgentController, :create
    get "/agent/sessions", AgentController, :index
    get "/agent/sessions/:id", AgentController, :show
    get "/agent/sessions/:id/transcript", AgentController, :transcript
    get "/agent/approvals", AgentController, :approvals
    get "/agent/attention", AgentController, :attention
    post "/agent/sessions/revive", AgentController, :revive_all
    post "/agent/sessions/:id/repair", AgentController, :repair
    post "/agent/sessions/:id/links", AgentController, :add_link
    post "/agent/sessions/:id/retry", AgentController, :retry
    post "/agent/sessions/:id/halt", AgentController, :halt_session
    post "/agent/sessions/:id/resume", AgentController, :resume
    post "/agent/sessions/:id/input", AgentController, :input
    delete "/agent/sessions/:id/inputs/:input_id", AgentController, :withdraw
    post "/agent/sessions/:id/provider", AgentController, :provider
    post "/agent/sessions/:id/approvals/:call_id", AgentController, :approval
    post "/agent/sessions/:id/cancel", AgentController, :cancel
    post "/agent/sessions/:id/revive", AgentController, :revive
    post "/agent/sessions/:id/mode", AgentController, :mode
    post "/agent/sessions/:id/questions/:qid", AgentController, :question
    get "/agent/sessions/:id/trace", TraceController, :show

    # Its schedules and standing goals.
    get "/agent/schedules", AgentScheduleController, :index
    post "/agent/schedules", AgentScheduleController, :create
    delete "/agent/schedules/:id", AgentScheduleController, :delete
    post "/agent/schedules/:id/pause", AgentScheduleController, :pause
    post "/agent/schedules/:id/resume", AgentScheduleController, :resume
    put "/agent/sessions/:id/goal", AgentScheduleController, :set_goal
    get "/agent/sessions/:id/goal", AgentScheduleController, :show_goal
    delete "/agent/sessions/:id/goal", AgentScheduleController, :clear_goal
  end

  scope "/connector", CosmoHostWeb do
    pipe_through :connector_api

    # The connector surface (repoint serving leg): the kept tools and
    # the board's write and mirror routes, behind the bearer-token plug.
    # Loopback only. The board routes are each a 403 without their grant.
    get "/tools", ConnectorController, :tools
    post "/tools/run", ConnectorController, :run_tool

    post "/board/tasks", BoardController, :create_task
    post "/board/tasks/:id/waves", BoardController, :add_wave
    post "/board/waves/:id/status", BoardController, :wave_status
    post "/board/tasks/:id/updates", BoardController, :log_update
    post "/board/tasks/:id/calls", BoardController, :start_call
    post "/board/tasks/:id/calls/:call_id/complete", BoardController, :complete_call
    post "/board/tasks/:id/calls/:call_id/heartbeat", BoardController, :heartbeat
    post "/board/mirror", BoardController, :mirror
  end

  scope "/", CosmoHostWeb do
    pipe_through [:browser, :operator_browser]

    # The console face (Wave 6): LiveViews over the host's own
    # surfaces — continuum, connections, harness, agents, telemetry.
    # The Agent Tasks Space remains the programme's record; this face
    # is the product surface and is wired to nothing outside the
    # host.
    live_session :console,
      layout: {CosmoHostWeb.Layouts, :console},
      on_mount: {CosmoHostWeb.Plugs.OperatorAuth, :require_operator} do
      live "/console", ContinuumLive
      live "/console/connections", ConnectionsLive
      live "/console/harness", HarnessLive
      live "/console/agents", AgentLive
      live "/console/approvals", ApprovalsLive
      live "/console/telemetry", TelemetryLive
      live "/console/board", BoardLive
      live "/console/board/:id", BoardDetailLive
    end

    live_session :chat,
      layout: {CosmoHostWeb.ChatLayouts, :chat},
      on_mount: {CosmoHostWeb.Plugs.OperatorAuth, :require_operator} do
      live "/console/chat", ChatLive, :new
      live "/console/chat/plugins", ChatLive, :plugins
      live "/console/chat/automations", ChatLive, :automations
      live "/console/chat/tasks", ChatLive, :tasks
      live "/console/chat/tasks/:task_id", ChatLive, :task
      live "/console/chat/:id", ChatLive, :show
    end
  end

  scope "/", CosmoHostWeb do
    pipe_through :browser

    get "/", PageController, :home
  end
end
