import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/cosmo_host start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :cosmo_host, CosmoHostWeb.Endpoint, server: true
end

# Data-mesh live certification wiring (F-73): a durable certifier
# proof secret when set; when unset the certifier fails closed
# (self-scored evidence, never verifier-stamped) — there is no
# ephemeral fallback secret. No default measurer is wired as trusted:
# default_measurer/2 derives values solely from caller-supplied
# content, so the operator must configure an independent trusted
# :data_mesh_measurement_fun or certification fails closed.
if config_env() in [:dev, :prod] do
  if secret = System.get_env("DATA_MESH_CERTIFIER_SECRET") do
    config :cosmo_host, :data_mesh_certifier_secret, secret
  end
end

# Data-mesh activation wiring (50 logic upgrades, L-16): the registrar
# token that authorizes live product/contract registration, presented
# in-process by CosmoHost.DataMesh.Activation. Sourced ONLY from the
# server-side environment — never committed, never logged. While unset
# the mesh activation ensures the registry tables and holds
# registration; there is no default or fallback token.
if config_env() in [:dev, :prod] do
  if token = System.get_env("DATA_MESH_REGISTRAR_TOKEN") do
    config :cosmo_host, :data_mesh_registrar_token, token
  end
end

config :cosmo_host, CosmoHostWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# OpenTelemetry bridge seed (GPC Wave 0): operator overrides for the
# Texas-local export. COSMO_OTEL_TRANSPORT is http, file or disabled.
if config_env() != :test do
  otel = []

  otel =
    if v = System.get_env("COSMO_OTEL_ENDPOINT"), do: Keyword.put(otel, :endpoint, v), else: otel

  otel =
    if v = System.get_env("COSMO_OTEL_EXPORT_PATH"),
      do: Keyword.put(otel, :export_path, v),
      else: otel

  otel =
    case System.get_env("COSMO_OTEL_TRANSPORT") do
      "http" -> Keyword.put(otel, :transport, :http)
      "file" -> Keyword.put(otel, :transport, :file)
      "disabled" -> Keyword.put(otel, :enabled, false)
      _ -> otel
    end

  if otel != [], do: config(:cosmo_host, CosmoHost.Telemetry.OtelBridge, otel)
end

# The connector token only reads. Comma-separated tool names here opt it in to
# tools that write, execute or reach outside (e.g. "dispatch,forge_run").
if allow = System.get_env("COSMO_CONNECTOR_ALLOW") do
  tools = allow |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  config :cosmo_host, CosmoHost.ConnectorSurface, allow_tools: tools
end

# Storefront toolset boundaries (Storefront DESIGN §6/§7). The SP-API
# credential placeholder is sourced ONLY from the server-side
# environment — never committed, never passed as a tool argument,
# never logged. While any value is unset the toolset runs in paper
# mode and store_listing_submit refuses, naming Ove's W4 Decision.
# Same posture for the Keepa API key.
config :cosmo_host, CosmoHost.Connections.SpApi,
  client_id: System.get_env("SPAPI_CLIENT_ID"),
  client_secret: System.get_env("SPAPI_CLIENT_SECRET"),
  refresh_token: System.get_env("SPAPI_REFRESH_TOKEN"),
  marketplace: System.get_env("SPAPI_MARKETPLACE") || "amazon.com.au"

config :cosmo_host, CosmoHost.Connections.Keepa,
  api_key: System.get_env("KEEPA_API_KEY"),
  tokens_per_minute:
    (case Integer.parse(System.get_env("KEEPA_TOKENS_PER_MINUTE") || "") do
       {n, ""} -> n
       _ -> nil
     end)

# The directory the agent's file and shell tools work in. Unset, they are absent.
# Not read in :test, so that the suite never inherits the caller's workspace.
if config_env() != :test do
  if workspace = System.get_env("COSMO_AGENT_WORKSPACE") do
    config :cosmo_host, :agent_workspace, workspace
  end

  # Additional workspace roots the chat's project picker may choose from
  # (colon-separated absolute paths; the legacy COSMO_AGENT_WORKSPACE stays the default).
  if spaces = System.get_env("COSMO_AGENT_WORKSPACES") do
    roots =
      spaces
      |> String.split(":", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if roots != [], do: config(:cosmo_host, :agent_workspaces, roots)
  end

  # The checkout the qua_* gate and scan tools read when the server runs from a
  # release copy (deploy/cosmo-host.service). Unset, they read the server's own directory.
  if app_root = System.get_env("COSMO_APP_ROOT") do
    config :cosmo_host, :app_root, app_root
  end

  # Which board is canonical. Unset, the board's own default stands.
  case System.get_env("COSMO_BOARD_CANONICAL") do
    nil ->
      :ok

    "space" ->
      config :cosmo_host, CosmoHost.Board, canonical: :space

    "host" ->
      config :cosmo_host, CosmoHost.Board, canonical: :host

    other ->
      raise "COSMO_BOARD_CANONICAL must be \"space\" or \"host\", got: #{inspect(other)}"
  end

  # How long a stopping host waits for running tool calls (45 s unset). Keep it
  # under TimeoutStopSec (deploy/cosmo-host.service).
  if ms = System.get_env("COSMO_DRAIN_MS") do
    config :cosmo_host, :agent_drain_ms, String.to_integer(ms)
  end

  # Live shell and job output streaming (config/config.exs). Off unless named.
  if System.get_env("COSMO_TOOL_STREAM") == "on" do
    config :cosmo_host, :tool_stream,
      enabled: true,
      chunk_bytes: 16_384,
      max_call_bytes: 4_194_304,
      buffer_chunks: 256
  end

  # Event-plane override for a host whose NATS JetStream is not on loopback
  # (e.g. the Kata VM reaching the host's NATS over the tailnet).
  if nats_host = System.get_env("COSMO_NATS_HOST") do
    config :cosmo_host, CosmoHost.Continuum.Flow, host: nats_host
  end

  if nats_port = System.get_env("COSMO_NATS_PORT") do
    config :cosmo_host, CosmoHost.Continuum.Flow, port: String.to_integer(nats_port)
  end

  # Default agent provider override ("grokbot" or "muse"). The VM uses the
  # host's Grok Bot session bridge over the tailnet; config.exs defaults to Muse.
  case System.get_env("COSMO_AGENT_PROVIDER") do
    "grokbot" -> config :cosmo_host, :agent_provider, CosmoHost.Agent.Provider.GrokBot
    "muse" -> config :cosmo_host, :agent_provider, CosmoHost.Agent.Provider.Muse
    _ -> :ok
  end

  # Muse AI application connector: the KanbanOS standby relay that carries
  # session.dispatch work orders to the Muse Space session provider. When
  # set, the chat's Muse provider and the Tasks surface talk to this relay.
  if muse_space_url = System.get_env("MUSE_SPACE_URL") do
    config :cosmo_host, :muse_space_url, muse_space_url
    config :cosmo_host, :agent_muse_session, CosmoHost.MuseSpace
  end

  # Per-jail limits of the shell and job tools (config/config.exs).
  if memory = System.get_env("COSMO_JOB_MEMORY_MAX") do
    config :cosmo_host, :agent_job_limits, memory_max: memory
  end

  if tasks = System.get_env("COSMO_JOB_TASKS_MAX") do
    config :cosmo_host, :agent_job_limits, tasks_max: String.to_integer(tasks)
  end

  # Directories the language servers may work in, colon-separated. Unset, only
  # the agent workspace.
  if roots = System.get_env("COSMO_LSP_ROOTS") do
    config :cosmo_host, :lsp_roots, String.split(roots, ":", trim: true)
  end

  # The operator's rules for the agent's tools. Unset, there is no rules file.
  config :cosmo_host, :agent_rules, System.get_env("COSMO_AGENT_RULES")

  # One guest per session, opt-in: this file configures it (deploy/guests).
  if env_file = System.get_env("COSMO_GUESTS_ENV") do
    config :cosmo_host, :agent_guests, env_file: env_file
  end

  # The web_search provider, opt-in: a SearXNG instance or a Brave Search key.
  web_search =
    [
      searxng_url: System.get_env("COSMO_SEARXNG_URL"),
      brave_key: System.get_env("COSMO_BRAVE_SEARCH_KEY")
    ]
    |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)

  if web_search != [] do
    config :cosmo_host, :web_search, web_search
  end

  # The vendors and machine views of the estate tools. Each stays unconfigured
  # until its token and projects are both named.
  listed = fn name ->
    name |> System.get_env("") |> String.split(",", trim: true) |> Enum.map(&String.trim/1)
  end

  if token = System.get_env("COSMO_VERCEL_TOKEN") do
    config :cosmo_host, :vercel,
      token: token,
      projects: listed.("COSMO_VERCEL_PROJECTS"),
      team_id: System.get_env("COSMO_VERCEL_TEAM_ID")
  end

  if token = System.get_env("COSMO_RAILWAY_TOKEN") do
    projects =
      for pair <- listed.("COSMO_RAILWAY_PROJECTS"),
          [name, id] <- [String.split(pair, "=", parts: 2)],
          into: %{},
          do: {name, id}

    config :cosmo_host, :railway, token: token, projects: projects
  end

  if units = System.get_env("COSMO_ESTATE_UNITS") do
    config :cosmo_host, :estate_ops, units: String.split(units, ",", trim: true)
  end

  # Where linked sessions report their progress (CosmoHost.Tracker). A tracker
  # stays off until its settings are all named.
  if token = System.get_env("COSMO_GITHUB_TOKEN") do
    config :cosmo_host, :tracker, github: [token: token]
  end

  with token when is_binary(token) <- System.get_env("COSMO_PLANE_TOKEN"),
       workspace when is_binary(workspace) <- System.get_env("COSMO_PLANE_WORKSPACE") do
    config :cosmo_host, :tracker,
      plane: [
        token: token,
        workspace: workspace,
        api_url: System.get_env("COSMO_PLANE_URL", "https://api.plane.so")
      ]
  end

  # Who is heard on the tracker webhooks (/hooks/github, /hooks/plane), with
  # operator authority: GitHub logins and Plane user ids, comma separated.
  # Unset, nobody is.
  config :cosmo_host, :hooks,
    github_actors: listed.("COSMO_HOOK_GITHUB_ACTORS"),
    plane_actors: listed.("COSMO_HOOK_PLANE_ACTORS")

  # Where the agent's alerts are posted. Unset, none are.
  config :cosmo_host, :agent_alerts, url: System.get_env("COSMO_ALERT_WEBHOOK_URL")

  # The MCP servers mcp_call may start: a JSON object of name to argv list.
  if raw = System.get_env("COSMO_MCP_SERVERS") do
    config :cosmo_host, :mcp_servers, Jason.decode!(raw)
  end

  # The A2A peers: a JSON object of name to {"url", "token_env"}.
  if raw = System.get_env("COSMO_A2A_AGENTS") do
    config :cosmo_host, :a2a_agents, Jason.decode!(raw)
  end

  # The debug adapters dap_stop may start: a JSON object of name to argv list.
  if raw = System.get_env("COSMO_DAP_ADAPTERS") do
    config :cosmo_host, :dap_adapters, Jason.decode!(raw)
  end

  # The Wanda connector client (COSMO-35): endpoint, access posture and
  # the OAuth material the runbook's install prints once, held in the
  # Secure Vault and injected through the host's env file — never in
  # code or config in git. Unset, the client stands unconfigured and
  # every delegated call degrades by name (W5-DESIGN.md section 2).
  wanda_client =
    [
      url: System.get_env("WANDA_MCP_URL"),
      access: System.get_env("WANDA_ACCESS"),
      client_id: System.get_env("WANDA_OAUTH_CLIENT_ID"),
      client_secret: System.get_env("WANDA_OAUTH_CLIENT_SECRET"),
      refresh_token: System.get_env("WANDA_OAUTH_REFRESH_TOKEN")
    ]
    |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)

  if wanda_client != [] do
    config :cosmo_host, CosmoHost.WandaClient, wanda_client
  end
end

if config_env() == :dev do
  # No secret in the repository: SECRET_KEY_BASE, else random per boot.
  config :cosmo_host, CosmoHostWeb.Endpoint,
    secret_key_base:
      System.get_env("SECRET_KEY_BASE") || Base.encode64(:crypto.strong_rand_bytes(48))

  # Reload browser tabs when matching files change.
  config :cosmo_host, CosmoHostWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/cosmo_host_web/router\.ex$",
        ~r"lib/cosmo_host_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # config/test.exs carries a test value and dev generates one above, but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  # Loopback unless PHX_BIND names another address (e.g. 0.0.0.0 or ::).
  bind = System.get_env("PHX_BIND", "127.0.0.1")

  bind_ip =
    case :inet.parse_strict_address(String.to_charlist(bind)) do
      {:ok, ip} -> ip
      {:error, _} -> raise "PHX_BIND is not an IP address: #{inspect(bind)}"
    end

  config :cosmo_host, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  # LiveView sockets: the loopback console (or its tunnel) and the public name.
  public = if name = System.get_env("PHX_HOST"), do: ["//" <> name], else: []

  config :cosmo_host, CosmoHostWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [ip: bind_ip],
    secret_key_base: secret_key_base,
    check_origin: ["//localhost", "//127.0.0.1"] ++ public

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :cosmo_host, CosmoHostWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :cosmo_host, CosmoHostWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end

# Replaces the default origins above (dev: config/dev.exs).
if config_env() in [:dev, :prod] do
  if origins = System.get_env("PHX_CHECK_ORIGIN") do
    config :cosmo_host, CosmoHostWeb.Endpoint,
      check_origin: String.split(origins, ",", trim: true)
  end
end

# Solana devnet anchoring: COSMO_ANCHOR=on enables it, SOLANA_RPC_URL and
# SOLANA_ANCHOR_KEYPAIR override the endpoint and the keypair file path.
# Only paths and endpoints are configured here; the keypair file is read
# at call time.
anchor_overrides =
  [
    rpc_url: System.get_env("SOLANA_RPC_URL"),
    keypair_path: System.get_env("SOLANA_ANCHOR_KEYPAIR")
  ]
  |> Enum.reject(fn {_key, value} -> is_nil(value) end)

anchor_overrides =
  case System.get_env("COSMO_ANCHOR") do
    "on" -> Keyword.put(anchor_overrides, :enabled, true)
    "off" -> Keyword.put(anchor_overrides, :enabled, false)
    _ -> anchor_overrides
  end

if anchor_overrides != [] do
  anchor_cfg = Application.get_env(:cosmo_host, CosmoHost.Anchor, [])
  config :cosmo_host, CosmoHost.Anchor, Keyword.merge(anchor_cfg, anchor_overrides)
end
