import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :cosmo_host, CosmoHostWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "z6LWF7SRMAP2UZVgb/s0guMgkResYE4TIkkGUsI+WfdcUSrYWvJr0K1tMFfFSYU/",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Continuum bindings are proven live, not in the unit suite: the test
# env runs the OTP layer with the plane clients disabled.
config :cosmo_host, CosmoHost.Continuum.Ledger, enabled: false
config :cosmo_host, CosmoHost.Continuum.Flow, enabled: false
config :cosmo_host, CosmoHost.Continuum.Reconciler, enabled: false

# The connection clients shell out to the live estate: disabled in
# the unit suite (their parsers and supervision are tested against
# stubs; the live reads are this wave's receipts).
config :cosmo_host, CosmoHost.Connections, enabled: false

# The agent engine's hold-and-retry backoff, {first, longest} in milliseconds.
config :cosmo_host, agent_backoff_ms: {5, 20}, agent_revive_ms: {5, 20}, agent_learning: false

# A writable stand-in for the operator token; tests create the file.
config :cosmo_host, CosmoHost.OperatorSurface,
  token_path: Path.join(System.tmp_dir!(), "cosmo-host-test-operator-token")
