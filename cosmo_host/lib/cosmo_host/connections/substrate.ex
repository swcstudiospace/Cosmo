defmodule CosmoHost.Connections.Substrate do
  @moduledoc """
  The Substrate connection (Wave 4): the agent-substrate MCP server,
  reached exactly as the `custom.substrate` connector reaches it — a
  JSON-RPC `tools/call` POST to the server's loopback endpoint on the
  host (`127.0.0.1:7410/mcp`). This wave's live read is
  `planning_status`, which sits in the connector's anonymous read set,
  so no token is presented (the connector's authenticated set exists
  for its writes; none is exercised here).
  """

  alias CosmoHost.Connections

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
