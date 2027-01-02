import Config

# Boot warnings about estate credential files are for real hosts.
config :cosmo_host, boot_check: false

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

# The OTel bridge is exercised against a per-process export file in
# tests; individual tests override the path/transport as needed.
config :cosmo_host, CosmoHost.Telemetry.OtelBridge,
  enabled: true,
  transport: :file,
  export_path: Path.join(System.tmp_dir!(), "cosmo-host-test-spans-#{System.pid()}.jsonl"),
  timeout_ms: 500

config :cosmo_host, :data_mesh_allow_test_seams, true
# Durable test-only certifier proof secret: production must supply
# DATA_MESH_CERTIFIER_SECRET; without a durable secret the certifier
# fails closed (self-scored, never verifier-stamped).
config :cosmo_host, :data_mesh_certifier_secret, "data-mesh-test-certifier-secret"
config :cosmo_host, CosmoHost.Continuum.Flow, enabled: false
config :cosmo_host, CosmoHost.Continuum.Reconciler, enabled: false

# The connection clients shell out to the live estate: disabled in
# the unit suite (their parsers and supervision are tested against
# stubs; the live reads are this wave's receipts).
config :cosmo_host, CosmoHost.Connections, enabled: false

# The agent engine's hold-and-retry backoff, {first, longest} in milliseconds.
config :cosmo_host,
  agent_backoff_ms: {5, 20},
  agent_revive_ms: {5, 20},
  agent_learning: false,
  agent_idle_review: false

# Between-turn records stay in memory, and a refused submit is retried at once.
config :cosmo_host,
  agent_store: CosmoHost.Agent.Scheduler.Store.Memory,
  agent_schedule_retry_ms: {5, 20}

# Sessions keep their journal in memory unless a test names the disk one, which
# never gets the live root.
config :cosmo_host,
  agent_journal: CosmoHost.Agent.Journal.Memory,
  agent_journal_dir: Path.join(System.tmp_dir!(), "cosmo-host-test-journal-#{System.pid()}"),
  agent_recover_every_ms: 0

# Chats never go to the operator's home, and no installed plugin leaks into a test.
config :cosmo_host,
  chat_dir: Path.join(System.tmp_dir!(), "cosmo-host-test-chats-#{System.pid()}"),
  chat_plugin_dirs: []

# CI has no user systemd to make scopes in, and the suite leaves jobs running
# across tests: the tests of those limits turn them on.
config :cosmo_host, :agent_job_limits, memory_max: nil, tasks_max: nil, max_running_total: nil

# The fixture language server lives in the build directory, outside any jail.
config :cosmo_host, lsp_sandbox: false

# A session that may give up does so at once.
config :cosmo_host, :agent_give_up_after_ms, 0

# The verify-before-done nudge would add a model request to scripted turns.
config :cosmo_host, agent_verify: false

# Every readiness request checks afresh: tests change what the checks read.
config :cosmo_host, readiness_ttl_ms: 0

# A writable stand-in for the operator token; tests create the file.
config :cosmo_host, CosmoHost.OperatorSurface,
  token_path: Path.join(System.tmp_dir!(), "cosmo-host-test-operator-token")
