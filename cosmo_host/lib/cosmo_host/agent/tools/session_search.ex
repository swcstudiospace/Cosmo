defmodule CosmoHost.Agent.Tools.SessionSearch do
  @moduledoc """
  The `session_search` tool: ranked full-text search over what every journalled
  session was told, answered and summarised, backed by
  `CosmoHost.Agent.SessionIndex` (rebuilt from the journal on demand).
  """

  alias CosmoHost.Agent.{Journal, SessionIndex, Tools}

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
          "Ranked full-text search of the inputs, replies and summaries of all agent " <>
            "sessions, newest first on equal rank. Supports paging with `offset`/`cursor` " <>
            "and `branch` selection.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "query" => %{"type" => "string"},
            "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => @max_limit},
            "offset" => %{"type" => "integer", "minimum" => 0},
            "cursor" => %{"type" => "string"},
            "branch" => %{
              "type" => "string",
              "description" => "Branch to search, or `all` for every branch"
            }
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

    with {:ok, offset} <- offset(args),
         {:ok, branch} <- branch(args["branch"]) do
      opts =
        [
          limit: limit + @own_turn_margin + offset,
          offset: 0,
          branch: branch
        ]

      case SessionIndex.query(Journal.default(), query, opts) do
        {:ok, hits} ->
          needle = String.downcase(query)

          results =
            hits
            |> Stream.reject(&own_turn?(&1, context))
            |> Stream.drop(offset)
            |> Stream.take(limit)
            |> Enum.map(&result(&1, needle))

          {:ok, Jason.encode!(results)}

        {:error, reason} ->
          {:error, "search failed: #{inspect(reason, limit: 20, printable_limit: 500)}"}
      end
    end
  end

  defp run(_args, _context), do: {:error, "query must be a non-empty string"}

  defp limit(limit) when is_integer(limit), do: limit |> max(1) |> min(@max_limit)
  defp limit(_limit), do: @default_limit

  defp offset(%{"cursor" => "offset:" <> number} = args) do
    parsed =
      case Integer.parse(number) do
        {value, ""} when value >= 0 -> {:ok, value}
        _other -> {:error, "cursor is not valid"}
      end

    case parsed do
      {:ok, value} ->
        if args["offset"] in [nil, value],
          do: {:ok, value},
          else: {:error, "give offset or cursor, not both"}

      error ->
        error
    end
  end

  defp offset(%{"cursor" => _other}), do: {:error, "cursor is not valid"}

  defp offset(args) do
    case args["offset"] do
      nil -> {:ok, 0}
      value when is_integer(value) and value >= 0 -> {:ok, value}
      _other -> {:error, "offset must be an integer from 0"}
    end
  end

  defp branch(nil), do: {:ok, nil}
  defp branch("all"), do: {:ok, :all}

  defp branch(branch) when is_binary(branch) do
    if Journal.branch_id?(branch), do: {:ok, branch}, else: {:error, "branch is not valid"}
  end

  defp branch(_other), do: {:error, "branch must be a string"}

  defp own_turn?(hit, context),
    do: hit["session_id"] == context.session_id and hit["turn"] == context.turn

  defp result(%{"text" => text} = hit, needle) do
    hit
    |> Map.take(["session_id", "turn", "kind", "branch", "score"])
    |> Map.put("snippet", hit["snippet"] || snippet(text, needle))
  end

  defp snippet(text, needle) do
    [head | _] = text |> String.downcase() |> String.split(needle, parts: 2)
    start = max(String.length(head) - @before, 0)
    String.slice(text, start, @before + min(String.length(needle), @after_match) + @after_match)
  end
end
