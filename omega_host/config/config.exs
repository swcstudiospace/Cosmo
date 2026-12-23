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
