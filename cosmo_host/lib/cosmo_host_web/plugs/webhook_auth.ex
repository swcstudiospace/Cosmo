defmodule CosmoHostWeb.Plugs.WebhookAuth do
  @moduledoc """
  Signature gate for the tracker webhooks (`/hooks/github`, `/hooks/plane`):
  an HMAC-SHA256 of the raw body, keyed by a secret in a file on the host
  (`~/.omega-host/github-webhook-secret`, `plane-webhook-secret`; mode 600),
  read at call time. Without the file the route does not exist (404); a wrong
  or missing signature is a 401.

  `read_body/2` is the body reader of `Plug.Parsers`: it keeps the raw bytes of
  `/hooks/*` requests, up to 1 MB, for the signature.
  """

  import Plug.Conn

  alias CosmoHostWeb.Plugs.OperatorAuth

  @behaviour Plug

  @max_bytes 1_000_000

  @doc false
  def read_body(%Plug.Conn{path_info: ["hooks" | _]} = conn, opts) do
    case Plug.Conn.read_body(conn, Keyword.put(opts, :length, @max_bytes)) do
      {:ok, body, conn} -> {:ok, body, put_private(conn, :raw_body, body)}
      other -> other
    end
  end

  def read_body(conn, opts), do: Plug.Conn.read_body(conn, opts)

  @impl true
  def init(provider) when provider in [:github, :plane], do: provider

  @impl true
  def call(conn, provider) do
    case secret(provider) do
      nil -> refuse(conn, 404, "webhook not configured")
      secret -> verify(conn, provider, secret)
    end
  end

  defp verify(conn, provider, secret) do
    with %{raw_body: body} <- conn.private,
         [presented] <- get_req_header(conn, header(provider)),
         true <- Plug.Crypto.secure_compare(presented, signature(provider, secret, body)) do
      conn
    else
      _ -> refuse(conn, 401, "unauthorized")
    end
  end

  defp header(:github), do: "x-hub-signature-256"
  defp header(:plane), do: "x-plane-signature"

  defp signature(provider, secret, body) do
    hex = :crypto.mac(:hmac, :sha256, secret, body) |> Base.encode16(case: :lower)
    if provider == :github, do: "sha256=" <> hex, else: hex
  end

  defp secret(provider) do
    :cosmo_host
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:"#{provider}_secret_path", "~/.omega-host/#{provider}-webhook-secret")
    |> Path.expand()
    |> OperatorAuth.read_token("#{provider} webhook secret")
  end

  defp refuse(conn, status, error) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{ok: false, error: error}))
    |> halt()
  end
end
