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
#     PHX_SERVER=true bin/omega_host start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :omega_host, OmegaHostWeb.Endpoint, server: true
end

# Data-mesh live certification wiring (F-73): a durable certifier
# proof secret when set. No default measurer is wired as trusted:
# default_measurer/2 derives values solely from caller-supplied
# content, so the operator must configure an independent trusted
# :data_mesh_measurement_fun or certification fails closed.
if config_env() == :prod do
  # F-5: prod must configure a durable certifier proof secret —
  # fail closed at boot instead of silently minting per-boot proofs.
  # F-44: reject the repo-known test secret in prod (forgeable).
  if System.get_env("DATA_MESH_CERTIFIER_SECRET") == "data-mesh-test-certifier-secret" do
    raise "DATA_MESH_CERTIFIER_SECRET is the known test secret; configure a private durable secret for prod."
  end

  secret =
    if (secret = System.get_env("DATA_MESH_CERTIFIER_SECRET")) not in [nil, ""] do
      secret
    else
      raise """
      environment variable DATA_MESH_CERTIFIER_SECRET is missing.
      Configure a durable data-mesh certifier proof secret for prod.
      """
    end

  config :omega_host, :data_mesh_certifier_secret, secret
end

if config_env() == :dev do
  if (secret = System.get_env("DATA_MESH_CERTIFIER_SECRET")) not in [nil, ""] do
    config :omega_host, :data_mesh_certifier_secret, secret
  else
    # F-9: on an enabled dev plane every live certification fails
    # closed without a proof secret — fail loudly at boot instead
    # of silently at certification time.
    # F-8: runtime.exs runs after config/*.exs, so the app-env ledger
    # config is final here; DATA_MESH_LEDGER_ENABLED=false is an
    # explicit dev opt-out evaluated at the same final point.
    # F-53: Ledger.enabled?/0 defaults to true, so a dev boot is
    # ledger-enabled unless explicitly opted out (env "false" or
    # app-env enabled: false) — mirror that default here instead
    # of treating "never configured" as disabled; otherwise every
    # live certification fails closed silently at runtime.
    ledger_enabled =
      cond do
        System.get_env("DATA_MESH_LEDGER_ENABLED") == "false" -> false
        System.get_env("DATA_MESH_LEDGER_ENABLED") == "true" -> true
        true ->
          case Application.get_env(:omega_host, OmegaHost.Continuum.Ledger) do
            cfg when is_list(cfg) -> Keyword.get(cfg, :enabled, true) == true
            _ -> true
          end
      end

    if ledger_enabled do
      raise """
      environment variable DATA_MESH_CERTIFIER_SECRET is missing but the data-mesh ledger plane is enabled in dev.
      Live certifications would fail closed with empty proofs; configure a durable secret or disable the ledger plane.
      """
    end
  end
end

config :omega_host, OmegaHostWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :omega_host, OmegaHostWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        # Gettext translations
        ~r"priv/gettext/.*\.po$",
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/omega_host_web/router\.ex$",
        ~r"lib/omega_host_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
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

  config :omega_host, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :omega_host, OmegaHostWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :omega_host, OmegaHostWeb.Endpoint,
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
  #     config :omega_host, OmegaHostWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
