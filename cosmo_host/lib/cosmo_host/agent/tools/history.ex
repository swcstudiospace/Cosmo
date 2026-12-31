# Origin: wanda
defmodule CosmoHost.Agent.Tools.History do
  @moduledoc """
  The `history_search` tool: reads back, from this session's journal, what was
  left out of the model's context. See `CosmoHost.Agent.History`.
  """

  alias CosmoHost.Agent.{History, Tools}

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: "history_search",
        class: "read",
        decision: "allow",
        interruptible: true,
        ends_turn: false,
        required: [],
        description:
          "Search the whole history of this session, including what was summarised or " <>
            "omitted to fit the context window. Give one of `query`, `row` or `id`, " <>
            "or `limit`/`tail` to list a window of messages.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "query" => %{
              "type" => "string",
              "description" => "Text to find, as written, in any case"
            },
            "row" => %{"type" => "integer", "description" => "The row of the message to read"},
            "id" => %{
              "type" => "string",
              "description" => "The call or input id of the message to read"
            },
            "offset" => %{
              "type" => "integer",
              "description" =>
                "With `query` or a window, how many matches/messages to skip. With `row` or `id`, the byte to read from"
            },
            "limit" => %{
              "type" => "integer",
              "minimum" => 1,
              "maximum" => 100,
              "description" => "Maximum matches or listed messages"
            },
            "tail" => %{
              "type" => "integer",
              "minimum" => 0,
              "description" => "Only the last N messages of the history"
            },
            "cursor" => %{
              "type" => "string",
              "description" => "The `next_cursor` of a previous answer"
            }
          }
        },
        timeout_ms: 60_000,
        run: &run/2
      }
    ]
  end

  defp run(args, context) do
    with {:ok, found} <- History.run(args, context.journal, context.session_id),
         do: {:ok, Jason.encode!(found)}
  end
end
