defmodule OmegaHostWeb.Plugs.ConnectorAuth do
  @moduledoc """
  Bearer-token gate for the connector surface (repoint serving leg).

  The token lives in a file on the host — `~/.omega-host/connector-token`
  by default (mode 600, generated on the host, never printed, never in
  config or code) — and is read at call time, the same discipline as the
  continuum bindings' credential files. If the file is absent or empty
  the surface does not exist (404): an unconfigured host gains no
  authenticated surface by accident. A wrong or missing token is a 401.
  The endpoint binds loopback only (config/dev.exs, config/test.exs),
  and the connector helper reaches it over the estate SSH switch with
  the token read on the host itself — the token never leaves the host.
  """

  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case expected_token() do
      nil ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(404, ~s({"ok":false,"error":"connector surface not configured"}))
        |> halt()

      expected ->
        case get_req_header(conn, "authorization") do
          ["Bearer " <> presented] ->
            if Plug.Crypto.secure_compare(presented, expected) do
              # The authenticated principal for this surface (F-33):
              # token-derived, never caller-supplied in tool args.
              assign(conn, :connector_principal, configured_principal())
            else
              unauthorized(conn)
            end

          _ ->
            unauthorized(conn)
        end
    end
  end

  defp unauthorized(conn) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(401, ~s({"ok":false,"error":"unauthorized"}))
    |> halt()
  end

  defp configured_principal do
    Application.get_env(:omega_host, OmegaHost.ConnectorSurface, [])
    |> Keyword.get(:principal, "connector")
  end

  defp expected_token do
    path =
      Application.get_env(:omega_host, OmegaHost.ConnectorSurface, [])
      |> Keyword.get(:token_path, "~/.omega-host/connector-token")

    case File.read(Path.expand(path)) do
      {:ok, contents} ->
        case String.trim(contents) do
          "" -> nil
          token -> token
        end

      {:error, _} ->
        nil
    end
  end
end
