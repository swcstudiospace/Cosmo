defmodule CosmoHost.WandaClient do
  @moduledoc """
  The in-host client for Wanda's MCP surface (COSMO-35): Cosmo on
  top, Wanda as the base (owner ruling D3, 2026-12-29 — split by
  surface; design of record W5-DESIGN.md section 2).

  The contract is the connector as it stands on Wanda's `origin/main`
  (`connector/`): a stateless Streamable HTTP MCP endpoint at
  `https://wanda.swcstudio.space/mcp`, behind the connector's own
  OAuth 2.1 authorization server (scope `wanda`). The server grants
  no client-credentials flow: its one client signs in once through
  the owner's page (authorization code + PKCE) and holds a refresh
  token (30-day TTL in the connector's config). This client therefore
  presents the client ID/secret plus that refresh token — all three
  injected through the host's env-file pattern into this module's
  config, never in code, config in git, or logs — and mints access
  tokens with the `refresh_token` grant against the server's token
  endpoint. The client presents as Cosmo-the-host, not as the owner
  and not as Muse.

  Posture is READ-FIRST: the connector is installed `--access read`,
  so this client delegates only the map's read surfaces
  (`CosmoHost.WandaClient.Delegation`). Surfaces above read are
  refused locally by name until an owner ruling raises the access.

  Failure semantics are fail-closed and ANNOUNCED. While no live
  connector answers — not configured, unauthorized, unreachable, the
  bridge down — every delegated call returns
  `{:error, {:wanda_degraded, reason, detail}}` with a named reason.
  There is no fallback: a degraded call is never silently rerouted to
  a host-native reimplementation, and no result is ever fabricated.
  When the connector goes live, this same client connects with no
  code change: it binds to the endpoint and the contract, not to
  today's state.

  Every call that enters the delegation path — success, tool refusal,
  or degradation — is recorded in Cosmo's continuum ledger via
  `CosmoHost.Continuum.Ledger.seed_receipt/5`, tool
  `wanda:<tool name>`, exactly as a native call is receipted. A
  receipt failure never masks the call's own outcome; it is reported
  in the result's `:receipt` field.

  The transport is injectable for tests through the `:transport`
  config key: a function
  `(method, url, headers, body) -> {:ok, status, body} | {:error, term}`
  with headers as `{binary, binary}` pairs. The default transport is
  `:httpc`, following the estate's existing MCP client pattern
  (`CosmoHost.Connections.Substrate`). The receipt writer is likewise
  injectable through `:receipt_writer`.
  """

  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.WandaClient.Delegation

  @default_url "https://wanda.swcstudio.space/mcp"
  @scope "wanda"
  @default_timeout_ms 120_000
  # Wanda's front cuts result text at 150_000 characters
  # (connector/src/tools.mjs MAX_TEXT); receipt detail stays short.
  @detail_limit 500

  # ------------------------------------------------------------------
  # Configuration

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  defp url, do: Keyword.get(cfg(), :url, @default_url)

  @doc "The MCP endpoint this client binds to."
  @spec endpoint() :: String.t()
  def endpoint, do: url()

  @doc "The connector access this client exercises (`\"read\"` unless raised by ruling)."
  @spec access() :: String.t()
  def access, do: Keyword.get(cfg(), :access, "read")

  @doc "Whether the OAuth material for a live call is present."
  @spec configured?() :: boolean()
  def configured? do
    present?(Keyword.get(cfg(), :client_id)) and
      present?(Keyword.get(cfg(), :client_secret)) and
      present?(Keyword.get(cfg(), :refresh_token))
  end

  defp present?(value), do: is_binary(value) and value != ""

  @doc """
  A legible local view of the binding: endpoint, posture, whether it
  is configured, and the map's shape. Purely local — no network.
  """
  @spec status() :: map()
  def status do
    %{
      endpoint: url(),
      access: access(),
      configured: configured?(),
      native_tools: Delegation.native_tools(),
      delegated_read: Delegation.delegated_read(),
      delegated_above_read: Delegation.delegated_above_read()
    }
  end

  # ------------------------------------------------------------------
  # MCP surface

  @doc """
  The MCP `initialize` handshake against the connector. Returns
  `{:ok, server_info}` or a named degradation.
  """
  @spec connect() :: {:ok, map()} | {:error, term()}
  def connect do
    params = %{
      protocolVersion: "2025-03-26",
      capabilities: %{},
      clientInfo: %{name: "cosmo-host", version: "0.1.0"}
    }

    case rpc("initialize", params) do
      {:ok, result} -> {:ok, result}
      {:error, _} = error -> error
    end
  end

  @doc """
  List the tools the connector serves (its front's tools plus what
  the bridge declares). `{:ok, [tool]}` or a named degradation.
  """
  @spec list_tools() :: {:ok, [map()]} | {:error, term()}
  def list_tools do
    case rpc("tools/list", %{}) do
      {:ok, %{"tools" => tools}} when is_list(tools) -> {:ok, tools}
      {:ok, other} -> {:error, {:wanda_degraded, :unexpected_result, inspect(Map.keys(other))}}
      {:error, _} = error -> error
    end
  end

  @doc """
  Call one delegated Wanda tool.

  Routing is the delegation map's, enforced here:

    * a Cosmo-native name returns `{:error, {:native_surface, name}}`
      — it is never delegated, never receipted as a delegated call,
      and no request leaves the host;
    * an unruled name returns `{:error, {:unruled_surface, name}}`;
    * a surface above this client's read posture returns a named
      degradation (`:above_read_posture`) and is receipted as such;
    * a read surface is called on the base and receipted with its
      outcome — `{:ok, result}`, `{:error, {:tool_refused, text}}`
      for a tool-level refusal (Wanda's `isError`), or
      `{:error, {:wanda_degraded, reason, detail}}`.

  Options: `:call_id` (the connector's idempotency id; one is minted
  when absent), `:task` (a taken task id, passed through as the
  contract defines), `:correlation` (the ledger correlation id;
  defaults to the call id).
  """
  @spec call_tool(String.t(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  def call_tool(name, arguments \\ %{}, opts \\ []) when is_binary(name) and is_map(arguments) do
    case Delegation.route(name) do
      :native ->
        {:error, {:native_surface, name}}

      :unruled ->
        {:error, {:unruled_surface, name}}

      {:delegated, :above_read} ->
        call_id = mint_call_id(opts)

        degraded =
          {:wanda_degraded, :above_read_posture,
           "#{name} is above the client's read posture; the connector's access must be raised by an owner ruling"}

        record_receipt(
          call_id,
          name,
          "degraded:above_read_posture",
          degraded_detail(degraded),
          opts
        )

        {:error, degraded}

      {:delegated, :read} ->
        do_call(name, arguments, opts)
    end
  end

  defp do_call(name, arguments, opts) do
    call_id = mint_call_id(opts)

    args =
      arguments
      |> Map.put("call_id", call_id)
      |> put_task(opts)

    outcome =
      case rpc("tools/call", %{name: name, arguments: args}) do
        {:ok, %{"content" => content, "isError" => true}} ->
          {:tool_refused, result_text(content)}

        {:ok, %{"content" => content}} ->
          {:ok, %{tool: name, text: result_text(content), content: content}}

        {:ok, other} ->
          {:wanda_degraded, :unexpected_result, inspect(Map.keys(other))}

        {:error, {:wanda_degraded, reason, detail}} ->
          {:wanda_degraded, reason, detail}
      end

    case outcome do
      {:ok, result} ->
        receipt = record_receipt(call_id, name, "ok", result.text, opts)

        {:ok,
         Map.merge(result, %{call_id: call_id, receipt_id: receipt_id(call_id), receipt: receipt})}

      {:tool_refused, text} ->
        record_receipt(call_id, name, "tool_refused", text, opts)
        {:error, {:tool_refused, text}}

      {:wanda_degraded, reason, detail} ->
        record_receipt(call_id, name, "degraded:#{reason}", detail, opts)
        {:error, {:wanda_degraded, reason, detail}}
    end
  end

  defp put_task(args, opts) do
    case Keyword.get(opts, :task) do
      task when is_binary(task) and task != "" -> Map.put(args, "task", task)
      _ -> args
    end
  end

  defp result_text(content) when is_list(content) do
    content
    |> Enum.filter(fn part -> is_map(part) and part["type"] == "text" end)
    |> Enum.map_join("\n", fn part -> part["text"] || "" end)
  end

  defp result_text(_content), do: ""

  # ------------------------------------------------------------------
  # Receipts

  defp receipt_id(call_id), do: "wanda-" <> call_id

  defp mint_call_id(opts) do
    case Keyword.get(opts, :call_id) do
      id when is_binary(id) and id != "" ->
        id

      _ ->
        "cosmo-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    end
  end

  # The receipt records the call in Cosmo's ledger like a native
  # call. Its own failure is reported, never allowed to mask the
  # call's outcome.
  defp record_receipt(call_id, name, outcome, detail, opts) do
    writer = Keyword.get(cfg(), :receipt_writer, &Ledger.seed_receipt/5)
    correlation = Keyword.get(opts, :correlation, call_id)

    case writer.(receipt_id(call_id), "wanda:" <> name, outcome, truncate(detail), correlation) do
      :ok -> :recorded
      {:error, _reason} -> :failed
      _other -> :failed
    end
  rescue
    _ -> :failed
  end

  defp degraded_detail({:wanda_degraded, reason, detail}), do: "#{reason}: #{detail}"

  defp truncate(text) when is_binary(text) do
    if byte_size(text) > @detail_limit,
      do: String.slice(text, 0, @detail_limit),
      else: text
  end

  defp truncate(other), do: inspect(other) |> truncate()

  # ------------------------------------------------------------------
  # JSON-RPC over the transport

  defp rpc(method, params) do
    with {:ok, token} <- access_token(),
         body = Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}),
         headers = [
           {"content-type", "application/json"},
           {"accept", "application/json, text/event-stream"},
           {"authorization", "Bearer " <> token}
         ],
         {:ok, status, resp_body} <- call_transport(url(), headers, body) do
      handle_rpc_response(status, resp_body, method)
    end
  end

  defp call_transport(target, headers, body) do
    case transport().(:post, target, headers, body) do
      {:ok, status, resp_body} ->
        {:ok, status, resp_body}

      {:error, reason} ->
        {:error, {:wanda_degraded, :unreachable, "mcp endpoint: #{inspect(reason)}"}}
    end
  end

  defp handle_rpc_response(200, body, method) do
    with {:ok, rpc} <- decode_rpc(body, method),
         :ok <- check_rpc_error(rpc, method) do
      case rpc do
        %{"result" => result} -> {:ok, result}
        _ -> {:error, {:wanda_degraded, :unexpected_result, "#{method}: no result member"}}
      end
    end
  end

  defp handle_rpc_response(401, _body, method),
    do: {:error, {:wanda_degraded, :unauthorized, "#{method}: HTTP 401"}}

  defp handle_rpc_response(403, _body, method),
    do: {:error, {:wanda_degraded, :unauthorized, "#{method}: HTTP 403"}}

  defp handle_rpc_response(status, _body, method),
    do: {:error, {:wanda_degraded, :http_status, "#{method}: HTTP #{status}"}}

  # The connector answers either a bare JSON-RPC object or an SSE
  # stream — the same two shapes the estate's Substrate client
  # accepts, parsed the same way.
  defp decode_rpc(body, method) do
    candidates =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&String.starts_with?(&1, "data: "))
      |> Enum.map(&String.trim_leading(String.slice(&1, 5..-1//1)))

    texts = if candidates == [], do: [String.trim(body)], else: candidates

    Enum.find_value(texts, {:error, {:wanda_degraded, :undecodable_response, method}}, fn text ->
      case Jason.decode(text) do
        {:ok, decoded} -> {:ok, decoded}
        {:error, _} -> nil
      end
    end)
  end

  defp check_rpc_error(%{"error" => error}, method),
    do: {:error, {:wanda_degraded, :rpc_error, "#{method}: #{inspect(error)}"}}

  defp check_rpc_error(_rpc, _method), do: :ok

  # ------------------------------------------------------------------
  # OAuth: the refresh grant against the connector's token endpoint

  # Access tokens are cached until shortly before their stated
  # expiry; a failed mint is never cached.
  defp access_token do
    if configured?() do
      case :persistent_term.get({__MODULE__, :access_token}, nil) do
        {token, expires_at} ->
          if System.monotonic_time(:second) < expires_at - 30 do
            {:ok, token}
          else
            mint_access_token()
          end

        nil ->
          mint_access_token()
      end
    else
      {:error,
       {:wanda_degraded, :not_configured,
        "no Wanda OAuth material in the host config (client id, client secret, refresh token)"}}
    end
  end

  defp mint_access_token do
    form =
      URI.encode_query(%{
        grant_type: "refresh_token",
        refresh_token: Keyword.fetch!(cfg(), :refresh_token),
        client_id: Keyword.fetch!(cfg(), :client_id),
        client_secret: Keyword.fetch!(cfg(), :client_secret),
        scope: @scope
      })

    headers = [{"content-type", "application/x-www-form-urlencoded"}]

    case transport().(:post, token_url(), headers, form) do
      {:ok, 200, body} ->
        case Jason.decode(body) do
          {:ok, %{"access_token" => token} = grant} ->
            ttl = grant["expires_in"] || 3600

            :persistent_term.put(
              {__MODULE__, :access_token},
              {token, System.monotonic_time(:second) + ttl}
            )

            {:ok, token}

          _ ->
            {:error,
             {:wanda_degraded, :undecodable_response,
              "token endpoint: no access_token in response"}}
        end

      {:ok, status, _body} when status in [400, 401, 403] ->
        {:error,
         {:wanda_degraded, :unauthorized,
          "token endpoint: HTTP #{status} (refresh grant refused)"}}

      {:ok, status, _body} ->
        {:error, {:wanda_degraded, :http_status, "token endpoint: HTTP #{status}"}}

      {:error, reason} ->
        {:error, {:wanda_degraded, :unreachable, "token endpoint: #{inspect(reason)}"}}
    end
  end

  # The token endpoint sits at the origin of the MCP endpoint (the
  # connector's auth router mounts it beside /mcp).
  defp token_url do
    uri = URI.parse(url())
    URI.to_string(%URI{uri | path: "/token", query: nil, fragment: nil})
  end

  # ------------------------------------------------------------------
  # Transport

  defp transport, do: Keyword.get(cfg(), :transport, &default_transport/4)

  defp default_transport(method, target, headers, body) do
    httpc_headers =
      Enum.map(headers, fn {k, v} -> {String.to_charlist(k), String.to_charlist(v)} end)

    content_type =
      headers
      |> Enum.find_value("application/json", fn
        {"content-type", v} -> v
        _ -> nil
      end)
      |> String.to_charlist()

    request = {String.to_charlist(target), httpc_headers, content_type, body}
    timeout = Keyword.get(cfg(), :request_timeout_ms, @default_timeout_ms)

    case :httpc.request(method, request, [timeout: timeout], body_format: :binary) do
      {:ok, {{_v, status, _}, _h, resp_body}} -> {:ok, status, resp_body}
      {:error, reason} -> {:error, reason}
    end
  end
end
