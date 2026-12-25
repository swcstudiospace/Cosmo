defmodule CosmoHost.Agent.Tools.Ask do
  @moduledoc """
  `ask_operator`: puts a question to the operator and ends the turn. The answer
  arrives later as an operator input.
  """

  alias CosmoHost.Agent
  alias CosmoHost.Agent.Tools

  @max_question 4_000
  @max_choices 10
  @max_choice 500

  @spec tools() :: [Tools.tool()]
  def tools do
    [
      %{
        name: "ask_operator",
        class: "read",
        decision: "allow",
        interruptible: false,
        ends_turn: true,
        required: ["question"],
        description:
          "Ask the operator one question and end the turn. The answer arrives as a new message.",
        schema: %{
          "type" => "object",
          "properties" => %{
            "question" => %{"type" => "string"},
            "choices" => %{"type" => "array", "items" => %{"type" => "string"}}
          },
          "required" => ["question"]
        },
        timeout_ms: 60_000,
        run: &run/2
      }
    ]
  end

  # A child's parent waits for its reply, not for the operator.
  defp run(_args, %{kind: "child"}),
    do: {:error, "a child session cannot ask the operator; put the question in your reply"}

  defp run(%{"question" => question} = args, context) do
    choices = args["choices"] || []

    if text?(question, @max_question) and is_list(choices) and length(choices) <= @max_choices and
         Enum.all?(choices, &text?(&1, @max_choice)) do
      case Agent.ask_question(context.session_id, question, choices) do
        {:ok, id} ->
          {:ok, "question #{id} recorded; the operator's answer arrives as a new message"}

        {:error, reason} ->
          {:error, "the question was not recorded: #{inspect(reason)}"}
      end
    else
      {:error,
       "question must be text of at most #{@max_question} bytes and choices at most " <>
         "#{@max_choices} short strings"}
    end
  end

  defp text?(value, max), do: is_binary(value) and value != "" and byte_size(value) <= max
end
