defmodule CosmoHost.A2a do
  @moduledoc """
  `a2a_discover`, `a2a_send` and `a2a_task`: a client of the Agent2Agent
  protocol (1.0, JSON-RPC over HTTP), after Hermes's `a2a` tools. Cosmo does
  not serve A2A; nothing can call in through this.

  Only peers the operator names can be reached, so a caller gives a name and
  never an address. A peer's token is read from the environment variable named
  for it, and is never returned or logged.

      config :cosmo_host, :a2a_agents,
        %{"desk" => %{"url" => "https://desk.example/a2a", "token_env" => "DESK_A2A_TOKEN"}}

  Plain HTTP is accepted only for a peer on this host. What a peer answers is
  data from another agent, not an instruction.
  """

  alias CosmoHost.Web.Client

  @version "1.0"
  @loopback ["127.0.0.1", "localhost"]
  @timeout_ms 60_000
  @max_request 262_144
  @max_reply 1_048_576
  @max_text 32_768

  @doc "The configured peers, or one peer's agent card."
  @spec discover(map()) :: {:ok, map()} | {:error, String.t()}
  def discover(%{"agent" => name}) when is_binary(name) and name != "" do
    with {:ok, peer} <- peer(name),
         {:ok, card} <- card(peer) do
      {:ok,
       %{
         "agent" => name,
         "name" => text(card["name"]),
         "description" => text(card["description"]),
         "skills" => skills(card["skills"])
       }}
    end
  end

  def discover(_args), do: {:ok, %{"agents" => Enum.sort(Map.keys(peers()))}}

  @doc "Send one text message to a peer, starting or continuing a task."
  @spec send_message(map()) :: {:ok, map()} | {:error, String.t()}
  def send_message(%{"agent" => name, "message" => message} = args)
      when is_binary(name) and is_binary(message) and message != "" do
    sent =
      %{
        "messageId" => id(),
        "role" => "ROLE_USER",
        "parts" => [%{"text" => message}]
      }
      |> put_if("contextId", args["context_id"])
      |> put_if("taskId", args["task_id"])

    with {:ok, peer} <- peer(name),
         {:ok, result} <- rpc(peer, "SendMessage", %{"message" => sent}) do
      {:ok, reply(name, result)}
    end
  end

  def send_message(_args), do: {:error, "agent and message are required"}

  @doc "The state of a task a peer holds."
  @spec task(map()) :: {:ok, map()} | {:error, String.t()}
  def task(%{"agent" => name, "task_id" => task_id})
      when is_binary(name) and is_binary(task_id) and task_id != "" do
    with {:ok, peer} <- peer(name),
         {:ok, result} <- rpc(peer, "GetTask", %{"id" => task_id}) do
      {:ok, reply(name, %{"task" => result})}
    end
  end

  def task(_args), do: {:error, "agent and task_id are required"}

  # ------------------------------------------------------------------

  # The env value is free-form JSON: anything but an object names no peer.
  defp peers do
    case Application.get_env(:cosmo_host, :a2a_agents, %{}) do
      configured when is_map(configured) -> configured
      _ -> %{}
    end
  end

  defp peer(name) do
    case peers() do
      configured when map_size(configured) == 0 ->
        {:error, "a2a_not_configured: no A2A peer is set on this host"}

      %{^name => %{"url" => url} = entry} when is_binary(url) ->
        checked(url, entry["token_env"])

      %{^name => _} ->
        {:error, "the peer's entry needs a url"}

      configured ->
        {:error, "unknown peer; configured: " <> Enum.join(Enum.sort(Map.keys(configured)), ", ")}
    end
  end

  # Plain HTTP would put the message and the token on the wire.
  defp checked(url, token_env) do
    uri = URI.parse(url)

    local? = uri.scheme == "http" and uri.host in @loopback

    if (uri.scheme == "https" and is_binary(uri.host)) or local? do
      token = if is_binary(token_env), do: System.get_env(token_env)
      {:ok, %{url: url, uri: uri, token: token}}
    else
      {:error, "the peer must be reached over https"}
    end
  end

  # The card is read from the configured origin; its own URLs are not followed.
  defp card(peer) do
    origin = URI.to_string(%{peer.uri | path: nil, query: nil, fragment: nil})

    case http(peer, :get, origin <> "/.well-known/agent-card.json", nil) do
      {:ok, 404, _} -> answered(http(peer, :get, origin <> "/.well-known/agent.json", nil))
      other -> answered(other)
    end
  end

  defp rpc(peer, method, params) do
    body =
      Jason.encode!(%{"jsonrpc" => "2.0", "id" => id(), "method" => method, "params" => params})

    if byte_size(body) > @max_request do
      {:error, "the message is too large"}
    else
      case answered(http(peer, :post, peer.url, body)) do
        {:ok, %{"result" => %{} = result}} -> {:ok, result}
        {:ok, %{"error" => %{"message" => why}}} -> {:error, "the peer refused: #{text(why)}"}
        {:ok, _} -> {:error, "the peer's reply was not an A2A answer"}
        error -> error
      end
    end
  end

  defp answered({:ok, status, %{} = body}) when status in 200..299, do: {:ok, body}

  defp answered({:ok, status, _body}) when status in 200..299,
    do: {:error, "the peer's reply was not JSON"}

  defp answered({:ok, status, _body}), do: {:error, "the peer answered #{status}"}
  defp answered(error), do: error

  defp http(peer, method, url, body) do
    headers =
      [
        {~c"user-agent", ~c"cosmo-host/1"},
        {~c"accept", ~c"application/json"},
        {~c"a2a-version", String.to_charlist(@version)}
      ] ++ authorization(peer.token)

    address = String.to_charlist(url)

    request =
      case method do
        :get -> {address, headers}
        :post -> {address, headers, ~c"application/json", body}
      end

    options = [
      timeout: @timeout_ms,
      connect_timeout: 8_000,
      autoredirect: false,
      ssl: Client.tls(peer.uri.host)
    ]

    # Its own process: a late reply or stream part dies with it.
    task = Task.async(fn -> exchange(method, request, options) end)

    case Task.yield(task, @timeout_ms + 1_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, "the peer could not be reached"}
    end
  end

  # The body is streamed, so an endless one is cut off at the limit.
  defp exchange(method, request, options) do
    case :httpc.request(method, request, options,
           sync: false,
           stream: :self,
           body_format: :binary
         ) do
      {:ok, ref} -> collect(ref, [], 0)
      {:error, _} -> {:error, "the peer could not be reached"}
    end
  end

  # `:httpc` streams a 200 or 206; any other status arrives whole.
  defp collect(ref, parts, size) do
    receive do
      {:http, {^ref, :stream_start, _headers}} ->
        collect(ref, parts, size)

      {:http, {^ref, :stream, part}} when size + byte_size(part) > @max_reply ->
        :httpc.cancel_request(ref)
        too_large()

      {:http, {^ref, :stream, part}} ->
        collect(ref, [part | parts], size + byte_size(part))

      {:http, {^ref, :stream_end, _headers}} ->
        {:ok, 200, decode(parts |> Enum.reverse() |> IO.iodata_to_binary())}

      {:http, {^ref, {{_, status, _}, _, reply}}} when byte_size(reply) <= @max_reply ->
        {:ok, status, decode(reply)}

      {:http, {^ref, {{_, _, _}, _, _}}} ->
        too_large()

      {:http, {^ref, {:error, _}}} ->
        {:error, "the peer could not be reached"}
    end
  end

  defp too_large, do: {:error, "the peer sent more than #{@max_reply} bytes"}

  defp authorization(token) when is_binary(token) and token != "",
    do: [{~c"authorization", String.to_charlist("Bearer " <> token)}]

  defp authorization(_none), do: []

  defp decode(reply) do
    case Jason.decode(reply) do
      {:ok, value} -> value
      {:error, _} -> nil
    end
  end

  # A reply holds a task or a message.
  defp reply(name, %{"task" => %{} = task}) do
    status = map(task["status"])
    parts = parts(status["message"]) ++ Enum.flat_map(list(task["artifacts"]), &parts/1)

    %{
      "agent" => name,
      "task_id" => text(task["id"]),
      "context_id" => text(task["contextId"]),
      "state" => text(status["state"]),
      "text" => joined(parts)
    }
  end

  defp reply(name, result) do
    message = map(result["message"])

    %{
      "agent" => name,
      "context_id" => text(message["contextId"]),
      "text" => joined(parts(message))
    }
  end

  defp parts(%{"parts" => parts}) when is_list(parts),
    do: for(%{"text" => text} <- parts, is_binary(text), do: text)

  defp parts(_none), do: []

  defp joined(parts), do: parts |> Enum.join("\n") |> text()

  defp skills(skills) do
    for %{} = skill <- Enum.take(list(skills), 50) do
      %{"name" => text(skill["name"]), "description" => text(skill["description"])}
    end
  end

  defp list(value) when is_list(value), do: value
  defp list(_value), do: []

  defp map(value) when is_map(value), do: value
  defp map(_value), do: %{}

  defp text(value) when is_binary(value) do
    value |> String.replace_invalid() |> String.slice(0, @max_text)
  end

  defp text(_value), do: ""

  defp put_if(map, key, value) when is_binary(value) and value != "",
    do: Map.put(map, key, value)

  defp put_if(map, _key, _value), do: map

  defp id, do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
end
