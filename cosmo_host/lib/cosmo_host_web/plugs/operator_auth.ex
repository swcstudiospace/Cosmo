defmodule CosmoHostWeb.Plugs.OperatorAuth do
  @moduledoc """
  Token gate for the operator surface: the JSON routes and the console.

  The token lives in a file on the host — `~/.omega-host/operator-token`
  by default (mode 600, written by `mix cosmo.operator_token`, never
  printed, never in config or code) — and is read at call time. If the
  file is absent or empty the surface does not exist (404).

    * API mode (default): `Authorization: Bearer <token>`; success
      assigns `conn.assigns.principal = "operator"`.
    * Browser mode (`mode: :browser`): HTTP Basic with the token as the
      password (any username); success records the token's fingerprint in
      the session, and the LiveView `on_mount` hook (`:require_operator`)
      admits only a session whose fingerprint matches the current token, so
      rotating the token (or `secret_key_base`) ends console sessions.
  """

  import Plug.Conn

  require Logger

  @behaviour Plug

  @default_token_path "~/.omega-host/operator-token"

  @doc "The expanded path of the operator token file."
  @spec token_path() :: Path.t()
  def token_path do
    :cosmo_host
    |> Application.get_env(CosmoHost.OperatorSurface, [])
    |> Keyword.get(:token_path, @default_token_path)
    |> Path.expand()
  end

  @impl true
  def init(opts), do: Keyword.get(opts, :mode, :api)

  @impl true
  def call(conn, mode) do
    case expected_token() do
      nil -> not_configured(conn, mode)
      expected -> authenticate(conn, mode, expected)
    end
  end

  @doc "LiveView hook: only a session marked by the browser-mode plug mounts."
  @spec on_mount(
          :require_operator,
          map() | :not_mounted_at_router,
          map(),
          Phoenix.LiveView.Socket.t()
        ) ::
          {:cont | :halt, Phoenix.LiveView.Socket.t()}
  def on_mount(:require_operator, _params, session, socket) do
    with fingerprint when is_binary(fingerprint) <- session["operator"],
         expected when is_binary(expected) <- expected_token(),
         true <- Plug.Crypto.secure_compare(fingerprint, fingerprint(expected)) do
      {:cont, socket}
    else
      _ -> {:halt, Phoenix.LiveView.redirect(socket, to: "/")}
    end
  end

  defp authenticate(conn, :api, expected) do
    with ["Bearer " <> presented] <- get_req_header(conn, "authorization"),
         true <- Plug.Crypto.secure_compare(presented, expected) do
      assign(conn, :principal, "operator")
    else
      _ -> send_json(conn, 401, "unauthorized")
    end
  end

  defp authenticate(conn, :browser, expected) do
    with {_user, presented} <- Plug.BasicAuth.parse_basic_auth(conn),
         true <- Plug.Crypto.secure_compare(presented, expected) do
      put_session(conn, :operator, fingerprint(expected))
    else
      _ -> conn |> Plug.BasicAuth.request_basic_auth(realm: "cosmo") |> halt()
    end
  end

  defp not_configured(conn, :api), do: send_json(conn, 404, "operator surface not configured")

  defp not_configured(conn, :browser) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(404, "operator surface not configured")
    |> halt()
  end

  defp send_json(conn, status, error) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{ok: false, error: error}))
    |> halt()
  end

  # Keyed with the endpoint secret, so a cookie says nothing about the token.
  defp fingerprint(token) do
    key = CosmoHostWeb.Endpoint.config(:secret_key_base)
    :crypto.mac(:hmac, :sha256, key, token) |> Base.encode16(case: :lower)
  end

  # Only a regular file that no one else can read or replace is trusted.
  defp expected_token do
    path = token_path()

    with {:ok, %File.Stat{type: :regular, mode: mode}} <- File.lstat(path),
         {:private, true} <- {:private, Bitwise.band(mode, 0o077) == 0},
         {:ok, contents} <- File.read(path),
         token when token != "" <- String.trim(contents) do
      token
    else
      {:private, false} ->
        Logger.warning("operator token #{path} is open to other users (chmod 600); refusing it")
        nil

      _ ->
        nil
    end
  end
end
