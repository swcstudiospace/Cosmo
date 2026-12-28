defmodule CosmoHost.Connections.Substrate do
  @moduledoc """
  The Substrate connection (Wave 4): the agent-substrate MCP server,
  reached exactly as the `custom.substrate` connector reaches it — a
  JSON-RPC `tools/call` POST to the server's loopback endpoint on the
  host (`127.0.0.1:7410/mcp`). This wave's live read is
  `planning_status`, which sits in the connector's anonymous read set,
  so no token is presented (the connector's authenticated set exists
  for its writes; none is exercised here).

  Wave 2 of the tool re-port adds `call_tool/2`: the authenticated
  set, exercised for the Graph-of-Thought lease writes
  (`graph_claim` / `graph_release` / `graph_complete` /
  `graph_heartbeat`). The surface token is read from
  `/etc/substrate/substrate.env` **inside the shell pipeline** (via
  passwordless `sudo -n`, the connector helper's own discipline) and
  piped into curl's stdin as a header (`-H @-`). It never enters this
  process and is never an argument of any process. The token variable
  is `:substrate_token_var` config, defaulting to
  `SUBSTRATE_TOKEN_MUSE` — the surface the estate's Muse sessions
  claim under (the served tools are invoked by Muse sessions; each
  claim also carries the caller's own `session_id`). The env value
  is a comma-separated rotation pair; the first element is presented,
  exactly as the helper presents it.
  """

  alias CosmoHost.Connections
  alias CosmoHost.Connections.Exec

  @env_file "/etc/substrate/substrate.env"
  @url "http://127.0.0.1:7410/mcp"
  @default_token_var "SUBSTRATE_TOKEN_MUSE"

  # $1 is the env file, $2 the URL, $3 the body file, $4 the token
  # variable name (host config, never tool input). Values arrive as
  # positional parameters, so the shell never parses them as code.
  # The token is validated as a single token of visible ASCII before
  # the printf into curl, so no CR/LF can inject extra headers; the
  # rotation pair is cut to its first element in-shell.
  @request_script """
  export LC_ALL=C
  lines=$(sudo -n grep "^$4=" -- "$1") || {
    echo "no substrate surface token readable in $1"
    exit 3
  }
  nl='#{"\n"}'
  case "$lines" in
    *"$nl"*) line=${lines##*"$nl"} ;;
    *) line=$lines ;;
  esac
  key=${line#*=}
  key=${key%%,*}
  key=${key#"${key%%[![:space:]]*}"}
  key=${key%"${key##*[![:space:]]}"}
  if [ -z "$key" ]; then
    echo "no substrate surface token readable in $1"
    exit 3
  fi
  case "$key" in
    *[![:graph:]]*)
      echo "substrate surface token in $1 is not a single token of visible ASCII"
      exit 3
      ;;
  esac
  printf 'Authorization: Bearer %s\n' "$key" |
    sudo -n curl -s -m 90 -X POST \\
      -H 'Content-Type: application/json' \\
      -H 'Accept: application/json, text/event-stream' \\
      -H @- -d @"$3" -- "$2"
  """

  @doc """
  The live read: `planning_status` over MCP. `{:ok, summary}` with
  the per-checkout planning view counts, or `{:error, reason}`.
  """
  def read do
    body =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "planning_status", arguments: %{}}
      })

    headers = [
      {~c"content-type", ~c"application/json"},
      {~c"accept", ~c"application/json, text/event-stream"}
    ]

    url = Connections.cfg(:substrate_url, "http://127.0.0.1:7410/mcp")
    request = {String.to_charlist(url), headers, ~c"application/json", body}

    case :httpc.request(:post, request, [timeout: 120_000], body_format: :binary) do
      {:ok, {{_v, 200, _}, _h, resp_body}} -> parse_planning(resp_body)
      {:ok, {{_v, status, _}, _h, _b}} -> {:error, "planning_status: HTTP #{status}"}
      {:error, reason} -> {:error, "planning_status: transport #{inspect(reason)}"}
    end
  end

  @doc """
  Parse an MCP `tools/call` response body (plain JSON or SSE-framed)
  carrying `planning_status`'s text result (pure; fixture-tested).
  """
  def parse_planning(body) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc),
         {:ok, text} <- result_text(rpc),
         {:ok, planning} <- Jason.decode(text) do
      checkouts = planning["checkouts"] || []
      by_state = Enum.frequencies_by(checkouts, fn c -> get_in(c, ["view", "state"]) end)

      {:ok,
       %{
         "tool" => "planning_status",
         "state" => planning["state"],
         "code" => planning["code"],
         "checkouts" => length(checkouts),
         "checkouts_ok" => Map.get(by_state, "ok", 0),
         "checkouts_unavailable" => Map.get(by_state, "unavailable", 0)
       }}
    end
  end

  @doc """
  Call one tool on the authenticated set by name (Wave 2 of the
  tool re-port — the graph lease writes ride this). Same surface and
  token discipline as the connector helper: the token is extracted
  inside the shell pipeline and never enters this process. Returns
  `{:ok, summary}` — the result's decoded JSON when the server
  provides it — or `{:error, reason}`; a server-side `isError`
  result is an error carrying the server's own text.
  """
  def call_tool(name, arguments) when is_binary(name) and is_map(arguments) do
    payload =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: name, arguments: arguments}
      })

    case post(payload) do
      {:ok, out} -> parse_call(name, out)
      {:error, e} -> {:error, "#{name} exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc """
  Parse an authenticated `tools/call` response body (plain JSON or
  SSE-framed) into the tool result's decoded JSON (pure;
  fixture-tested). A non-JSON text result rides as `%{"text" => …}`,
  bounded; an `isError` result is `{:error, …}` with the server's
  text, bounded.
  """
  def parse_call(name, body) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc),
         {:ok, result} <- result_object(name, rpc) do
      text = result_text_value(result)

      cond do
        result["isError"] == true ->
          {:error, "#{name}: #{bound(text || "the server reported an error")}"}

        is_map(result["structuredContent"]) ->
          {:ok, result["structuredContent"]}

        is_binary(text) ->
          case Jason.decode(text) do
            {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
            _ -> {:ok, %{"text" => bound(text)}}
          end

        true ->
          {:error, "#{name}: unexpected result shape: #{inspect(Map.keys(result))}"}
      end
    end
  end

  defp result_object(_name, %{"result" => %{} = result}), do: {:ok, result}

  defp result_object(name, other),
    do: {:error, "#{name}: unexpected response shape: #{inspect(Map.keys(other))}"}

  defp result_text_value(%{"content" => [%{"type" => "text", "text" => text} | _]}), do: text
  defp result_text_value(_result), do: nil

  defp bound(text) when is_binary(text), do: String.slice(text, 0, 2_000)

  # One authenticated request, in the helper's shape. The JSON-RPC
  # body (no secrets) rides a temp file because curl's stdin carries
  # the Authorization header. Never move the token into an argument
  # of a process.
  defp post(payload) do
    env_file = Connections.cfg(:substrate_env_file, @env_file)
    url = Connections.cfg(:substrate_url, @url)
    token_var = Connections.cfg(:substrate_token_var, @default_token_var)

    if url == @url and token_var?(token_var) do
      suffix = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

      path =
        Path.join(System.tmp_dir!(), "omega-connections-substrate-#{suffix}.json")

      case write_private(path, payload) do
        :ok ->
          try do
            Exec.shell(@request_script, 120, args: [env_file, url, path, token_var])
          after
            File.rm(path)
          end

        {:error, reason} ->
          {:error,
           %{exit: -1, output: "cannot write the request body: #{:file.format_error(reason)}"}}
      end
    else
      {:error, %{exit: -1, output: "refused: non-canonical substrate URL or token var"}}
    end
  end

  # The token variable name is host config, but it is still checked
  # before it reaches the shell script as a positional parameter:
  # an env-var name is uppercase letters, digits and underscores.
  defp token_var?(var) when is_binary(var),
    do: Regex.match?(~r/\ASUBSTRATE_TOKEN_[A-Z0-9_]+\z/, var)

  defp token_var?(_other), do: false

  # Creates the file exclusively under an unguessable name and
  # restricts it while it is still empty (the Ultrathink
  # connection's discipline, same shape).
  defp write_private(path, contents) do
    case File.open(path, [:write, :exclusive]) do
      {:ok, io} ->
        result =
          with :ok <- File.chmod(path, 0o600),
               :ok <- IO.binwrite(io, contents) do
            :ok
          end

        File.close(io)

        case result do
          :ok ->
            :ok

          error ->
            File.rm(path)
            error
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The MCP servers answer either a bare JSON-RPC object or an SSE
  # stream (`event: message` + `data: <json>` lines) — the connector
  # helpers accept both, and so does this parser.
  defp decode_rpc(body) do
    candidates =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&String.starts_with?(&1, "data: "))
      |> Enum.map(&String.trim_leading(String.slice(&1, 5..-1//1)))

    texts = if candidates == [], do: [String.trim(body)], else: candidates

    Enum.find_value(
      texts,
      {:error, "planning_status: no decodable JSON-RPC in response"},
      fn text ->
        case Jason.decode(text) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> nil
        end
      end
    )
  end

  defp check_rpc_error(%{"error" => error}),
    do: {:error, "planning_status: MCP error #{inspect(error)}"}

  defp check_rpc_error(_rpc), do: :ok

  defp result_text(%{"result" => %{"content" => [%{"type" => "text", "text" => text} | _]}}),
    do: {:ok, text}

  defp result_text(other),
    do: {:error, "planning_status: unexpected result shape: #{inspect(Map.keys(other))}"}
end
