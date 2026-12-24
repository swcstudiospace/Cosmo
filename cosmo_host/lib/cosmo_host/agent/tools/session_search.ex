defmodule CosmoHost.Agent.Tools.SessionSearch do
  @moduledoc """
  The `session_search` tool: plain-text search over what every journalled
  session was told, answered and summarised.
  """

  alias CosmoHost.Agent.{Journal, Tools}

  @default_limit 10
  @max_limit 20
  # Extra hits asked for, to make up for those of the caller's own turn.
  @own_turn_margin 40
  @before 80
  @after_match 160

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: "session_search",
        class: "read",
        decision: "allow",
        interruptible: true,
        ends_turn: false,
        required: ["query"],
        description:
          "Search the inputs, replies and summaries of all agent sessions, newest first. " <>
            "The query is matched as plain text, ignoring case.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string"},
            "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => @max_limit}
          },
          "required" => ["query"]
        },
        timeout_ms: 60_000,
        run: &run/2
      }
    ]
  end

  defp run(%{"query" => query} = args, context) when is_binary(query) and query != "" do
    limit = limit(args["limit"])

    case Journal.default().search(query, limit + @own_turn_margin) do
      {:ok, hits} ->
        needle = String.downcase(query)

        results =
          hits
          |> Stream.reject(&own_turn?(&1, context))
          |> Stream.map(&result(&1, needle))
          |> Enum.take(limit)

        {:ok, Jason.encode!(results)}

      {:error, reason} ->
        {:error, "search failed: #{inspect(reason, limit: 20, printable_limit: 500)}"}
    end
  end

  defp run(_args, _context), do: {:error, "query must be a non-empty string"}

  defp limit(limit) when is_integer(limit), do: limit |> max(1) |> min(@max_limit)
  defp limit(_limit), do: @default_limit

  defp own_turn?(hit, context),
    do: hit["session_id"] == context.session_id and hit["turn"] == context.turn

  defp result(%{"text" => text} = hit, needle) do
    hit
    |> Map.take(["session_id", "turn", "kind"])
    |> Map.put("snippet", snippet(text, needle))
  end

  defp snippet(text, needle) do
    [head | _] = text |> String.downcase() |> String.split(needle, parts: 2)
    start = max(String.length(head) - @before, 0)
    String.slice(text, start, @before + min(String.length(needle), @after_match) + @after_match)
  end
end
