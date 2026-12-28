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
            "omitted to fit the context window. Give one of `query`, `row` or `id`.",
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
                "With `query`, how many matches to skip. With `row` or `id`, the byte to read from"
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
