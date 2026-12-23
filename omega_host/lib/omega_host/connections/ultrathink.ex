defmodule OmegaHost.Connections.Ultrathink do
  @moduledoc """
  The Ultrathink connection (Wave 4): the Ultrathink MCP server,
  reached exactly as the `custom.ultrathink` connector reaches it —
  on the host itself, a curl to the loopback endpoint
  (`https://127.0.0.1:8795/mcp`) presenting the connector key in the
  `x-connector-key` header and the `edge` mutual-TLS identity. The
  key is read from `/etc/ultrathink/ultrathink.env` **inside the
  shell pipeline** (via passwordless `sudo -n`, the helper's own
  adaptation for the estate's `administrator` SSH user) and piped into
  curl's stdin as a header (`-H @-`). It never enters this process and
  is never an argument of any process, so neither sudo's log nor the
  process list can record it.
  The admitted scope is the connector's 9 planning-loop tools;
  Wave 4's live read is `ultrathink_sessions`; Wave 5 adds `call_tool/2` for the kept Ultrathink reads over the same surface.
  """

  alias OmegaHost.Connections
  alias OmegaHost.Connections.Exec

  @env_file "/etc/ultrathink/ultrathink.env"
  @url "https://127.0.0.1:8795/mcp"
  @tls_flags "--cacert /etc/ultrathink/tls/ca.pem" <>
               " --cert /etc/ultrathink/tls/edge/cert.pem" <>
               " --key /etc/ultrathink/tls/edge/key.pem"

  # $1 is the env file, $2 the URL, $3 the body file. Values arrive as
  # positional parameters, so the shell never parses them as code.
  # The last assignment wins, as it does for the service that loads the
  # file; a missing or unreadable key stops here, before any request.
  @request_script """
  key_line() { sudo -n grep '^ULTRATHINK_CONNECTOR_KEY=' "$1" | tail -n 1; }
  key_line "$1" | grep -q '=.' || {
    echo "no Ultrathink connector key readable in $1"
    exit 3
  }
  key_line "$1" |
    sed 's/^[^=]*=/x-connector-key: /' |
    sudo -n curl -s -m 90 #{@tls_flags} -X POST "$2" \
      -H 'Content-Type: application/json' \
      -H 'Accept: application/json, text/event-stream' \
      -H @- -d @"$3"
  """

  @doc """
  The live read: recent Ultrathink sessions. `{:ok, summary}` with
  the session count, per-status counts and the newest session ids, or
  `{:error, reason}`.
  """
  def read do
    payload =
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "ultrathink_sessions", arguments: %{}}
      })

    case post(payload) do
      {:ok, out} -> parse_sessions(out)
      {:error, e} -> {:error, "ultrathink_sessions exec exit #{e.exit}: #{e.output}"}
    end
  end

  @doc """
  Call any of the connector's 9 admitted planning-loop tools by name
  (Wave 5 — the kept Ultrathink reads ride this). Same surface, same
  key discipline as `read/0`: the key is extracted inside the shell
  pipeline and never enters this process. Returns `{:ok, summary}`
  where the summary is the result's structured content when the
  server provides it, else a truncated text form — the server's own
  answer, labelled with the tool that produced it.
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

  # One request to the MCP endpoint, in the helper's shape. The JSON-RPC
  # body (no secrets) rides a temp file because curl's stdin carries the
  # key: `sed` rewrites the env-file line into a header line and pipes it
  # straight to `-H @-`. Never move the key into an argument or a shell
  # variable that is expanded into one.
  defp post(payload) do
    path =
      Path.join(
        System.tmp_dir!(),
        "omega-connections-ultrathink-#{System.unique_integer([:positive])}.json"
      )

    env_file = Connections.cfg(:ultrathink_env_file, @env_file)
    url = Connections.cfg(:ultrathink_url, @url)

    File.write!(path, payload)

    try do
      Exec.shell(@request_script, [env_file, url, path], 120)
    after
      File.rm(path)
    end
  end

  @doc "Parse a generic tools/call response (pure). Prefers structured content."
  def parse_call(name, body) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc) do
      summarise_call(name, rpc)
    end
  end

  defp summarise_call(name, %{
         "result" => %{"structuredContent" => %{"error" => error} = structured}
       }) do
    {:error,
     "#{name}: tool error #{inspect(error)} — #{inspect(structured["errors"] || structured["detail"] || "")}"}
  end

  defp summarise_call(name, %{"result" => %{"structuredContent" => structured}})
       when is_map(structured) do
    {:ok, Map.put(structured, "tool", name)}
  end

  defp summarise_call(name, %{
         "result" => %{"content" => [%{"type" => "text", "text" => text} | _]}
       }) do
    {:ok, %{"tool" => name, "text" => String.slice(text, 0, 1000)}}
  end

  defp summarise_call(name, _other), do: {:error, "#{name}: unexpected result shape"}

  @doc """
  Parse the `ultrathink_sessions` MCP response (plain JSON or
  SSE-framed; pure, fixture-tested). Prefers the structured content;
  falls back to the text form's stated count.
  """
  def parse_sessions(body) do
    with {:ok, rpc} <- decode_rpc(body),
         :ok <- check_rpc_error(rpc) do
      summarise(rpc)
    end
  end

  defp summarise(%{"result" => %{"structuredContent" => %{"sessions" => sessions}}})
       when is_list(sessions) do
    by_status = Enum.frequencies_by(sessions, & &1["status"])

    {:ok,
     %{
       "tool" => "ultrathink_sessions",
       "sessions" => length(sessions),
       "by_status" => by_status,
       "recent_ids" => sessions |> Enum.take(5) |> Enum.map(& &1["sessionId"])
     }}
  end

  defp summarise(%{"result" => %{"content" => [%{"type" => "text", "text" => text} | _]}}) do
    case Regex.run(~r/Recent sessions, newest first \((\d+)\)/, text) do
      [_, count] ->
        {:ok,
         %{
           "tool" => "ultrathink_sessions",
           "sessions" => String.to_integer(count),
           "by_status" => %{},
           "recent_ids" => []
         }}

      _ ->
        {:error, "ultrathink_sessions: unexpected text result"}
    end
  end

  defp summarise(_other), do: {:error, "ultrathink_sessions: unexpected result shape"}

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
      {:error, "ultrathink_sessions: no decodable JSON-RPC in response"},
      fn text ->
        case Jason.decode(text) do
          {:ok, decoded} -> {:ok, decoded}
          {:error, _} -> nil
        end
      end
    )
  end

  defp check_rpc_error(%{"error" => error}),
    do: {:error, "ultrathink_sessions: MCP error #{inspect(error)}"}

  defp check_rpc_error(_rpc), do: :ok
end
