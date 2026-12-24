defmodule CosmoHost.SessionProvider do
  @moduledoc """
  Host side of the Session Provider seam (ADR-001 §3).

  Muse is the session underneath. This module holds **no** model provider:
  no provider API credentials, no host CLI, no local model server. It asks
  for an agent turn through the estate's existing session surface — the
  KanbanOS bridge (`POST /dispatch`, provider `muse-session-provider`,
  async store-and-forward) — and polls the same surface until the dispatch
  completes. The bridge token is read from a file at call time; its value
  is never logged or returned.

  Configuration (read at call time, env-overridable):

    * `OMEGA_BRIDGE_URL` — default `http://127.0.0.1:18743`
    * `OMEGA_BRIDGE_TOKEN_PATH` — default `~/.omega-bridge/bridge-token`
  """

  @default_url "http://127.0.0.1:18743"
  @poll_interval_ms 5_000

  @doc """
  Request one hello-world agent turn and wait for the completed dispatch.

  Returns `{:ok, %{dispatch_id: ..., status: ..., reply: ..., events: ...}}`
  or `{:error, reason}`.
  """
  def hello(prompt, opts \\ []) do
    timeout = Keyword.get(opts, :timeout_ms, 600_000)
    url = base_url()
    token = read_token()

    body = %{
      "contract_version" => "1.0.0",
      "plugin_id" => "muse-session-provider",
      "correlation_id" => "corr-omega-host-" <> unique(),
      "idempotency_key" => "idem-omega-host-" <> unique(),
      "caller" => %{"harness" => "omega-host-phoenix"},
      "tool" => "session.dispatch",
      "arguments" => %{
        "prompt" => prompt,
        "tier" => "ember",
        "reason" => "Omega Prime rewrite W2 — Session Provider hello proof",
        "title" => "omega-host W2 hello proof"
      }
    }

    with {:ok, dispatch_id} <- create_dispatch(url, token, body) do
      await_completion(url, token, dispatch_id, timeout)
    end
  end

  @doc """
  Submit one dispatch through the bridge surface and return its id
  (Wave 5: the dispatch-wait surface submits through this same seam
  — no second bridge client, no new route). Options: `tier`,
  `reason`, `title`.
  """
  def submit(prompt, opts \\ []) do
    url = base_url()
    token = read_token()

    body = %{
      "contract_version" => "1.0.0",
      "plugin_id" => "muse-session-provider",
      "correlation_id" => "corr-omega-host-" <> unique(),
      "idempotency_key" => "idem-omega-host-" <> unique(),
      "caller" => %{"harness" => "omega-host-phoenix"},
      "tool" => "session.dispatch",
      "arguments" => %{
        "prompt" => prompt,
        "tier" => Keyword.get(opts, :tier, "ember"),
        "reason" => Keyword.get(opts, :reason, "Omega Prime rewrite — dispatch-wait"),
        "title" => Keyword.get(opts, :title, "omega-host dispatch-wait")
      }
    }

    create_dispatch(url, token, body)
  end

  @doc "Fetch one dispatch's current meta from the bridge surface."
  def fetch(dispatch_id) do
    case http(:get, base_url() <> "/dispatch/" <> dispatch_id, read_token(), nil) do
      {:ok, 200, meta} -> {:ok, meta}
      {:ok, status, resp} -> {:error, {:status_http, status, resp}}
      {:error, reason} -> {:error, {:status_transport, reason}}
    end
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
      {:ok, 200, %{"status" => status} = meta}
      when status in ["completed", "complete", "done"] ->
        events = fetch_events(url, token, dispatch_id)

        {:ok,
         %{
           dispatch_id: dispatch_id,
           status: status,
           meta: meta,
           events: events,
           reply: extract_reply(meta, events)
         }}

      {:ok, 200, %{"status" => status}}
      when status in ["failed", "cancelled", "error"] ->
        {:error, {:dispatch_terminal, dispatch_id, status}}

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
  def fetch_events(dispatch_id) do
    fetch_events(base_url(), read_token(), dispatch_id)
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

  defp http(method, url, token, body) do
    :inets.start()
    headers = [{~c"authorization", "Bearer " <> token}]
    request = build_request(method, url, headers, body)

    case :httpc.request(method, request, [timeout: 30_000], []) do
      {:ok, {{_v, status, _phrase}, _resp_headers, resp_body}} ->
        decoded =
          case Jason.decode(resp_body |> to_string()) do
            {:ok, json} -> json
            _ -> %{"raw" => to_string(resp_body)}
          end

        {:ok, status, decoded}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build_request(:get, url, headers, _body) do
    {String.to_charlist(url), headers}
  end

  defp build_request(:post, url, headers, body) do
    {String.to_charlist(url), headers, ~c"application/json", body}
  end

  defp base_url, do: System.get_env("OMEGA_BRIDGE_URL") || @default_url

  @doc "Where the bridge token is read from."
  @spec token_path() :: Path.t()
  def token_path,
    do: Path.expand(System.get_env("OMEGA_BRIDGE_TOKEN_PATH") || "~/.omega-bridge/bridge-token")

  defp read_token, do: token_path() |> File.read!() |> String.trim()

  defp unique, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)
end
