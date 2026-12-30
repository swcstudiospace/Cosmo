defmodule CosmoHost.SessionProvider do
  @moduledoc """
  Host side of the Session Provider seam (ADR-001 §3).

  Muse is the default session underneath; a work order may also name
  `:grokbot` (or `"grokbot"`) to route through the Grok Bot Session
  Provider alongside Muse. This module holds **no** model provider: no
  provider API credentials, no host CLI, no local model server. It asks
  for an agent turn through the estate's session surface (`POST /dispatch`,
  async store-and-forward) and polls the same surface until the dispatch
  completes. Bridge tokens are read from mode-0600 files at call time;
  their values are never logged or returned.

  Configuration (read at call time, env-overridable):

    * Muse (default, unchanged):
      * `OMEGA_BRIDGE_URL` — default `http://127.0.0.1:18743`
      * `OMEGA_BRIDGE_TOKEN_PATH` — default `~/.omega-bridge/bridge-token`
    * Grok Bot (`provider: :grokbot`):
      * `GROKBOT_BRIDGE_URL` — default `http://127.0.0.1:18744`
      * `GROKBOT_BRIDGE_TOKEN_PATH` — default `~/.omega-host/grokbot-provider/bridge-token`
  """

  alias CosmoHost.DispatchWait
  alias CosmoHostWeb.Plugs.OperatorAuth

  @type provider_name :: :muse | :grokbot

  @default_muse_url "http://127.0.0.1:18743"
  @default_grokbot_url "http://127.0.0.1:18744"
  @poll_interval_ms 5_000
  @http_timeout_ms 30_000

  @doc """
  Resolve a caller-supplied provider identifier into `:muse` or `:grokbot`.
  `nil` defaults to `:muse`.
  """
  @spec resolve_provider(term()) :: {:ok, provider_name()} | {:error, {:unknown_provider, term()}}
  def resolve_provider(nil), do: {:ok, :muse}
  def resolve_provider(:muse), do: {:ok, :muse}
  def resolve_provider("muse"), do: {:ok, :muse}
  def resolve_provider("muse-session-provider"), do: {:ok, :muse}
  def resolve_provider(:grokbot), do: {:ok, :grokbot}
  def resolve_provider("grokbot"), do: {:ok, :grokbot}
  def resolve_provider("grok-bot"), do: {:ok, :grokbot}
  def resolve_provider("grokbot-session-provider"), do: {:ok, :grokbot}
  def resolve_provider(other), do: {:error, {:unknown_provider, other}}

  @doc """
  Request one hello-world agent turn and wait for the completed dispatch.

  Options: `:timeout_ms`, `:provider` (`:muse` default, or `:grokbot`),
  `:correlation_id`, `:idempotency_key`.

  Returns `{:ok, %{dispatch_id: ..., status: ..., reply: ..., events: ...}}`
  or `{:error, reason}`.
  """
  def hello(prompt, opts \\ []) do
    timeout = Keyword.get(opts, :timeout_ms, 600_000)

    with {:ok, provider} <- resolve_provider(Keyword.get(opts, :provider)),
         url = base_url(provider),
         {:ok, token} <- fetch_token(provider),
         body =
           dispatch_body(provider, prompt,
             tier: Keyword.get(opts, :tier, "ember"),
             reason:
               Keyword.get(
                 opts,
                 :reason,
                 "Omega Prime rewrite W2 — Session Provider hello proof"
               ),
             title: Keyword.get(opts, :title, "omega-host W2 hello proof"),
             correlation_id: Keyword.get(opts, :correlation_id),
             idempotency_key: Keyword.get(opts, :idempotency_key)
           ),
         {:ok, dispatch_id} <- create_dispatch(url, token, body) do
      await_completion(url, token, dispatch_id, timeout)
    end
  end

  @doc """
  Submit one dispatch through the bridge surface and return its id
  (Wave 5: the dispatch-wait surface submits through this same seam
  — no second bridge client, no new route). Options: `provider`
  (`:muse` default, or `:grokbot`), `tier`, `reason`, `title`,
  `correlation_id`, `idempotency_key`.
  """
  def submit(prompt, opts \\ []) do
    with {:ok, provider} <- resolve_provider(Keyword.get(opts, :provider)),
         url = base_url(provider),
         {:ok, token} <- fetch_token(provider) do
      body =
        dispatch_body(provider, prompt,
          tier: Keyword.get(opts, :tier, "ember"),
          reason: Keyword.get(opts, :reason, "Omega Prime rewrite — dispatch-wait"),
          title: Keyword.get(opts, :title, "omega-host dispatch-wait"),
          correlation_id: Keyword.get(opts, :correlation_id),
          idempotency_key: Keyword.get(opts, :idempotency_key)
        )

      create_dispatch(url, token, body)
    end
  end

  @doc "Fetch one dispatch's current meta from the bridge surface."
  def fetch(dispatch_id, opts \\ []) do
    with {:ok, provider} <- resolve_provider(Keyword.get(opts, :provider)),
         {:ok, token} <- fetch_token(provider) do
      case http(:get, base_url(provider) <> "/dispatch/" <> dispatch_id, token, nil) do
        {:ok, 200, meta} -> {:ok, meta}
        {:ok, status, resp} -> {:error, {:status_http, status, resp}}
        {:error, reason} -> {:error, {:status_transport, reason}}
      end
    end
  end

  @doc """
  Ask the bridge to cancel a dispatch. Options: `provider`, `reason`,
  `timeout_ms` (default 30 s). A bridge
  that refuses (the dispatch is over or unknown) has nothing left to cancel.
  """
  def cancel(dispatch_id, opts \\ []) do
    with {:ok, provider} <- resolve_provider(Keyword.get(opts, :provider)),
         {:ok, token} <- fetch_token(provider) do
      url = base_url(provider) <> "/dispatch/" <> dispatch_id <> "/cancel"
      reason = Keyword.get(opts, :reason, "cancelled by the host")

      timeout = Keyword.get(opts, :timeout_ms, @http_timeout_ms)

      case http(:post, url, token, Jason.encode!(%{"reason" => reason}), timeout) do
        {:ok, _status, _resp} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp dispatch_body(:muse, prompt, opts) do
    %{
      "contract_version" => "1.0.0",
      "plugin_id" => "muse-session-provider",
      "correlation_id" => opts[:correlation_id] || "corr-omega-host-" <> unique(),
      "idempotency_key" => opts[:idempotency_key] || "idem-omega-host-" <> unique(),
      "caller" => %{"harness" => "omega-host-phoenix"},
      "tool" => "session.dispatch",
      "arguments" => %{
        "prompt" => prompt,
        "tier" => opts[:tier],
        "reason" => opts[:reason],
        "title" => opts[:title]
      }
    }
  end

  defp dispatch_body(:grokbot, prompt, opts) do
    %{
      "contract_version" => "1.0.0",
      "provider" => "grokbot",
      "plugin_id" => "grokbot-session-provider",
      "correlation_id" => opts[:correlation_id] || "corr-omega-host-" <> unique(),
      "idempotency_key" => opts[:idempotency_key] || "idem-omega-host-" <> unique(),
      "caller" => %{"harness" => "omega-host-phoenix"},
      "tool" => "session.dispatch",
      "arguments" => %{
        "prompt" => prompt,
        "tier" => opts[:tier],
        "reason" => opts[:reason],
        "title" => opts[:title]
      }
    }
  end

  defp create_dispatch(url, token, body) do
    case http(:post, url <> "/dispatch", token, Jason.encode!(body)) do
      {:ok, status, resp} when status in 200..299 ->
        case resp do
          %{"dispatch_id" => id} -> {:ok, id}
          %{"id" => id} -> {:ok, id}
          other -> {:error, {:unexpected_create_response, other}}
        end

      {:ok, status, resp} ->
        {:error, {:create_failed, status, resp}}

      {:error, reason} ->
        {:error, {:create_transport, reason}}
    end
  end

  defp await_completion(url, token, dispatch_id, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll(url, token, dispatch_id, deadline)
  end

  defp poll(url, token, dispatch_id, deadline) do
    case http(:get, url <> "/dispatch/" <> dispatch_id, token, nil) do
      {:ok, 200, %{"status" => status} = meta} ->
        case DispatchWait.classify(meta) do
          :completed ->
            events = fetch_events(url, token, dispatch_id)

            {:ok,
             %{
               dispatch_id: dispatch_id,
               status: status,
               meta: meta,
               events: events,
               reply: extract_reply(meta, events)
             }}

          :failed ->
            {:error, {:dispatch_terminal, dispatch_id, status}}

          _ ->
            continue_poll(url, token, dispatch_id, deadline)
        end

      {:ok, 200, _other} ->
        continue_poll(url, token, dispatch_id, deadline)

      {:ok, status, resp} ->
        {:error, {:status_http, status, resp}}

      {:error, reason} ->
        {:error, {:status_transport, reason}}
    end
  end

  defp continue_poll(url, token, dispatch_id, deadline) do
    if System.monotonic_time(:millisecond) > deadline do
      {:error, {:timeout_waiting_for_completion, dispatch_id}}
    else
      Process.sleep(@poll_interval_ms)
      poll(url, token, dispatch_id, deadline)
    end
  end

  @doc "The dispatch's events from the bridge surface (after=0, limit 500)."
  def fetch_events(dispatch_id, opts \\ []) do
    with {:ok, provider} <- resolve_provider(Keyword.get(opts, :provider)),
         {:ok, token} <- fetch_token(provider) do
      fetch_events(base_url(provider), token, dispatch_id)
    else
      _ -> []
    end
  end

  defp fetch_events(url, token, dispatch_id) do
    case http(:get, url <> "/dispatch/" <> dispatch_id <> "/events?after=0&limit=500", token, nil) do
      {:ok, 200, %{"events" => events}} -> events
      {:ok, 200, other} -> other
      _ -> []
    end
  end

  # The model's reply text: prefer an explicit result on the dispatch meta;
  # otherwise take the text of the last event that carries one.
  @doc "The model's reply text from a dispatch meta + events (W2 extraction, unchanged)."
  def extract_reply(meta, events) do
    result_text =
      case meta do
        %{"result" => %{"text" => t}} -> t
        %{"result" => %{"reply" => t}} -> t
        %{"result" => t} when is_binary(t) -> t
        _ -> nil
      end

    event_text =
      events
      |> List.wrap()
      |> Enum.filter(&is_map/1)
      |> Enum.map(fn e ->
        e["text"] || get_in(e, ["payload", "text"]) || get_in(e, ["result", "text"]) ||
          get_in(e, ["message", "text"])
      end)
      |> Enum.reject(&is_nil/1)
      |> List.last()

    result_text || event_text
  end

  defp http(method, url, token, body, timeout \\ @http_timeout_ms) do
    :inets.start()
    headers = [{~c"authorization", "Bearer " <> token}]
    request = build_request(method, url, headers, body)

    case :httpc.request(method, request, [timeout: timeout], body_format: :binary) do
      {:ok, {{_v, status, _phrase}, resp_headers, resp_body}} ->
        decoded =
          case Jason.decode(resp_body) do
            {:ok, json} -> json
            _ -> %{"raw" => resp_body}
          end

        {:ok, status, retry_after(decoded, status, resp_headers)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A refusal's `Retry-After` header, in seconds, goes on in its body.
  defp retry_after(body, status, headers) when status not in 200..299 and is_map(body) do
    with {_name, value} <- List.keyfind(headers, ~c"retry-after", 0),
         {seconds, ""} <- Integer.parse(List.to_string(value)) do
      Map.put(body, "retry_after", seconds)
    else
      _ -> body
    end
  end

  defp retry_after(body, _status, _headers), do: body

  defp build_request(:get, url, headers, _body) do
    {String.to_charlist(url), headers}
  end

  defp build_request(:post, url, headers, body) do
    {String.to_charlist(url), headers, ~c"application/json", body}
  end

  @doc "Base URL for the named provider (`:muse` or `:grokbot`)."
  @spec base_url(provider_name()) :: String.t()
  def base_url(:muse), do: System.get_env("OMEGA_BRIDGE_URL") || @default_muse_url
  def base_url(:grokbot), do: System.get_env("GROKBOT_BRIDGE_URL") || @default_grokbot_url

  @doc "Where the bridge token is read from (defaults to Muse)."
  @spec token_path() :: Path.t()
  def token_path, do: token_path(:muse)

  @doc "Where the bridge token is read from for the named provider."
  @spec token_path(provider_name()) :: Path.t()
  def token_path(:muse),
    do: Path.expand(System.get_env("OMEGA_BRIDGE_TOKEN_PATH") || "~/.omega-bridge/bridge-token")

  def token_path(:grokbot) do
    Path.expand(
      System.get_env("GROKBOT_BRIDGE_TOKEN_PATH") ||
        "~/.omega-host/grokbot-provider/bridge-token"
    )
  end

  defp fetch_token(provider) do
    path = token_path(provider)
    label = if provider == :muse, do: "Muse bridge token", else: "Grok Bot bridge token"

    case OperatorAuth.read_token(path, label) do
      token when is_binary(token) -> {:ok, token}
      nil -> {:error, {:token_unreadable, path}}
    end
  end

  defp unique, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)
end
