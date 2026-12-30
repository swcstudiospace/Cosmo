defmodule CosmoHost.Anchor.Rpc do
  @moduledoc """
  Default JSON-RPC transport for `CosmoHost.Anchor`: one JSON-RPC 2.0 POST
  per call over `:httpc` to the endpoint in the call options (or the anchor's
  configured `rpc_url`). The response's `result` is returned unwrapped; a
  JSON-RPC error returns `{:error, {:rpc_error, code, message}}`.
  """

  @behaviour CosmoHost.Anchor

  @default_timeout_ms 20_000

  @impl true
  def call(method, params, opts \\ []) do
    url = Keyword.get(opts, :rpc_url) || CosmoHost.Anchor.rpc_url()
    timeout = Keyword.get(opts, :timeout_ms, @default_timeout_ms)

    payload =
      Jason.encode!(%{
        "jsonrpc" => "2.0",
        "id" => System.unique_integer([:positive]),
        "method" => method,
        "params" => params
      })

    request = {String.to_charlist(url), headers(), ~c"application/json", payload}

    http_opts = [
      timeout: timeout,
      connect_timeout: min(timeout, 10_000),
      autoredirect: false,
      ssl: ssl_options()
    ]

    case :httpc.request(:post, request, http_opts, body_format: :binary) do
      {:ok, {{_version, status, _reason}, _headers, body}} when status in 200..299 ->
        decode(body)

      {:ok, {{_version, status, _reason}, _headers, body}} ->
        {:error, {:http_status, status, body}}

      {:error, reason} ->
        {:error, {:http_error, reason}}
    end
  end

  defp headers do
    [{~c"content-type", ~c"application/json"}, {~c"accept", ~c"application/json"}]
  end

  defp ssl_options do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 3,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, %{"error" => error}} when is_map(error) ->
        {:error, {:rpc_error, Map.get(error, "code"), Map.get(error, "message")}}

      {:ok, %{"result" => result}} ->
        {:ok, result}

      {:ok, other} ->
        {:error, {:invalid_rpc_response, other}}

      {:error, reason} ->
        {:error, {:invalid_json, reason}}
    end
  end
end
