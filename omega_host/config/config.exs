# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :omega_host,
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :omega_host, OmegaHostWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: OmegaHostWeb.ErrorHTML, json: OmegaHostWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: OmegaHost.PubSub,
  live_view: [signing_salt: "Hl4N/YAA"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"

# OmegaHost.Native: build the Rust NIF in release mode (ADR-001 §2 —
# the dirty-scheduler proof must not be slowed by a debug build).
config :omega_host, OmegaHost.Native, mode: :release

# Continuum (Wave 3): the Texas plane bindings. Secrets are read from
# files at call time; only paths and endpoints live in config.
config :omega_host, OmegaHost.Continuum.Ledger,
  url: "http://127.0.0.1:18000",
  user: "omega_prime",
  database: "kanbanos_bridge",
  role: "omega_plane",
  password_path: "~/.omega-bridge/databend-omega.pass"

config :omega_host, OmegaHost.Continuum.Flow,
  host: "127.0.0.1",
  port: 4422,
  token_path: "~/.omega-bridge/nats-plane.token"

config :omega_host, OmegaHost.Continuum.Reconciler, interval_ms: 300_000

# The five connections (Wave 4): each system is reached on the estate
# host the way its own connector reaches it — the estate repos' own
# scripts/CLI, and the loopback MCP endpoints. Paths and endpoints
# only; the one credential in play (Ultrathink's connector key) is
# read on the host inside the transport's shell pipeline and never
# enters this config or the VM's memory.
config :omega_host, OmegaHost.Connections,
  enabled: true,
  core_repo: "~/src/repos/gsd-pstack",
  swarm_repo: "~/src/repos/agent-swarm",
  realm_repo: "~/src/repos/agent-realm",
  substrate_url: "http://127.0.0.1:7410/mcp",
  ultrathink_url: "https://127.0.0.1:8795/mcp"

# The connector surface (repoint serving leg): the bearer token lives
# in a file on the host (mode 600, generated on the host, never
# printed); only its path lives in config. Absent file = no surface.
# No default principal (F-60): the operator must explicitly
# configure `principal:` or per-token `token_principals:` (a map
# from token string to principal); absent both, dispatch refuses.
config :omega_host, OmegaHost.ConnectorSurface,
  token_path: "~/.omega-host/connector-token"
