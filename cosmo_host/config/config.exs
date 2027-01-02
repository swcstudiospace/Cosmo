# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :cosmo_host,
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :cosmo_host, CosmoHostWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: CosmoHostWeb.ErrorHTML, json: CosmoHostWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: CosmoHost.PubSub,
  live_view: [signing_salt: "Hl4N/YAA"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# CosmoHost.Native: build the Rust NIF in release mode (ADR-001 §2 —
# the dirty-scheduler proof must not be slowed by a debug build).
config :cosmo_host, CosmoHost.Native, mode: :release

# Continuum (Wave 3): the Texas plane bindings. Secrets are read from
# files at call time; only paths and endpoints live in config.
# OpenTelemetry bridge seed (GPC Wave 0, plan 3.7): spans are
# exported Texas-local only, to a loopback collector (priv/otel/
# collector.yaml) whose file exporter writes under /data. A dead
# collector degrades telemetry to receipt-only; it never blocks a
# tool call or a transition. Env overrides live in runtime.exs.
config :cosmo_host, CosmoHost.Telemetry.OtelBridge,
  enabled: true,
  transport: :http,
  endpoint: "http://127.0.0.1:4318/v1/traces",
  export_path: "/data/cosmo-telemetry/spans.jsonl",
  token_path: "~/.omega-host/otel-collector-token",
  timeout_ms: 2_000

config :cosmo_host, CosmoHost.Continuum.Ledger,
  url: "http://127.0.0.1:18000",
  user: "omega_prime",
  database: "kanbanos_bridge",
  role: "omega_plane",
  password_path: "~/.omega-bridge/databend-omega.pass"

# The turn kernel runs as an OS process over a port; the NIF takes over only
# when that process cannot be started (nil: no fallback).
config :cosmo_host,
  agent_core: CosmoHost.Agent.Core.Port,
  agent_core_fallback: CosmoHost.Agent.Core.Nif

config :cosmo_host, CosmoHost.Continuum.Flow,
  host: "127.0.0.1",
  port: 4422,
  token_path: "~/.omega-bridge/nats-plane.token"

config :cosmo_host, CosmoHost.Continuum.Reconciler, interval_ms: 300_000

# The secret scrubber NIF, release-built like CosmoHost.Native.
config :cosmo_host, CosmoHost.Agent.Redact, mode: :release

# The five connections (Wave 4): each system is reached on the estate
# host the way its own connector reaches it — the estate repos' own
# scripts/CLI, and the loopback MCP endpoints. Paths and endpoints
# only; the one credential in play (Ultrathink's connector key) is
# read on the host inside the transport's shell pipeline and never
# enters this config or the VM's memory.
config :cosmo_host, CosmoHost.Connections,
  enabled: true,
  core_repo: "~/src/repos/gsd-pstack",
  swarm_repo: "~/src/repos/agent-swarm",
  realm_repo: "~/src/repos/agent-realm",
  substrate_url: "http://127.0.0.1:7410/mcp",
  ultrathink_url: "https://127.0.0.1:8795/mcp"

# The connector surface (repoint serving leg): the bearer token lives
# in a file on the host (mode 600, generated on the host, never
# printed); only its path lives in config. Absent file = no surface.
# The token holds the read tools only; `allow_tools: [...]` (or env
# COSMO_CONNECTOR_ALLOW, see runtime.exs) opts it in to more.
config :cosmo_host, CosmoHost.ConnectorSurface, token_path: "~/.omega-host/connector-token"

# The operator surface (JSON routes and console): same discipline;
# `mix cosmo.operator_token` writes the file. Absent file = no surface.
config :cosmo_host, CosmoHost.OperatorSurface, token_path: "~/.omega-host/operator-token"

# Live output streaming of the shell and job tools (CosmoHost.Agent.ToolStream).
# Disabled by default so the live host is unchanged; COSMO_TOOL_STREAM=on turns
# it on in runtime.exs.
config :cosmo_host, :tool_stream,
  enabled: false,
  chunk_bytes: 16_384,
  max_call_bytes: 4_194_304,
  buffer_chunks: 256

# What one shell or job jail may use (CosmoHost.Agent.Jobs); false turns it off.
config :cosmo_host, :agent_job_limits,
  memory_max: "8G",
  tasks_max: 4096,
  tmpfs_bytes: 1_073_741_824,
  file_size_bytes: 4_294_967_296,
  max_running_total: 16

# Where the language servers and their toolchains live, readable in their jail.
# Never all of /data/dev: it also holds other agents' session transcripts.
config :cosmo_host,
  lsp_ro_binds:
    Enum.map(
      ~w(bin bun cargo rustup elixir elixir-ls erlang hex mix node npm-global python rattle),
      &Path.join("/data/dev", &1)
    )

# Solana devnet anchoring of the ledger window roots (CosmoHost.Anchor).
# Off unless the host opts in; submissions accept only a devnet RPC host.
# The keypair path is nil until a host sets it; the file is read at call
# time and never logged.
config :cosmo_host, CosmoHost.Anchor,
  enabled: false,
  rpc_url: "https://api.devnet.solana.com",
  keypair_path: nil,
  window_seconds: 3600,
  max_attempts: 3

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
