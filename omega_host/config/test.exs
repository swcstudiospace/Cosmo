import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :omega_host, OmegaHostWeb.Endpoint,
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
config :omega_host, OmegaHost.Continuum.Ledger, enabled: false
config :omega_host, :data_mesh_allow_test_seams, true
# F-5: fixed test-only proof secret (app-env only, no ephemeral Agent).
config :omega_host, :data_mesh_certifier_secret, "data-mesh-test-certifier-secret"
config :omega_host, OmegaHost.Continuum.Flow, enabled: false
config :omega_host, OmegaHost.Continuum.Reconciler, enabled: false

# The connection clients shell out to the live estate: disabled in
# the unit suite (their parsers and supervision are tested against
# stubs; the live reads are this wave's receipts).
config :omega_host, OmegaHost.Connections, enabled: false
