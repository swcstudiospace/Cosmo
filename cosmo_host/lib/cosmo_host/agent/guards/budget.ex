defmodule CosmoHost.Agent.Guards.Budget do
  @moduledoc """
  Stops a turn before a model request once `max_turn_tokens`,
  `max_session_tokens` or `max_turn_ms` is exceeded. An unset limit is no limit.
  """
  @behaviour CosmoHost.Agent.Hook

  @impl true
  def before_model(%{budgets: budgets, usage: usage, elapsed_ms: elapsed}) do
    [
      max_turn_tokens: total(usage["turn"]),
      max_session_tokens: total(usage["session"]),
      max_turn_ms: elapsed
    ]
    |> Enum.find_value(:cont, fn {name, used} ->
      case budgets[name] do
        limit when is_integer(limit) and used > limit ->
          {:stop, "budget exceeded: #{name} (#{used} of #{limit})"}

        _ ->
          nil
      end
    end)
  end

  defp total(%{"input" => input, "output" => output}), do: input + output
end
