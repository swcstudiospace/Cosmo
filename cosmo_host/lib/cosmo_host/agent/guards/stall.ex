defmodule CosmoHost.Agent.Guards.Stall do
  @moduledoc """
  Denies a call that goes nowhere: the same call that already returned the same
  result twice this turn, or one that keeps up an A-B-A-B alternation with
  identical results.
  """
  @behaviour CosmoHost.Agent.Hook

  @impl true
  def before_tool(%{name: name, args: args}, %{turn_records: records}) do
    executed = executed(records)
    key = {name, args}

    cond do
      repeated?(executed, key) ->
        {:deny,
         "#{name} with the same arguments already returned the same result twice this turn; " <>
           "use that result or try something else"}

      pair = alternation(executed, key) ->
        {:deny,
         "the last four calls alternate between #{pair} with identical results; " <>
           "try something else"}

      true ->
        :cont
    end
  end

  # `{{name, args}, {status, content}}` of the calls that ran, oldest first.
  defp executed(records) do
    calls =
      for %{"kind" => "assistant", "calls" => calls} <- records,
          call <- calls,
          into: %{},
          do: {call["id"], {call["name"], call["args"]}}

    for %{"kind" => "tool_result", "id" => id, "status" => status} = result <- records,
        status in ["ok", "failed"],
        Map.has_key?(calls, id),
        do: {calls[id], {status, result["content"]}}
  end

  defp repeated?(executed, key) do
    executed
    |> Enum.filter(&match?({^key, _}, &1))
    |> Enum.frequencies()
    |> Enum.any?(fn {_entry, count} -> count >= 2 end)
  end

  defp alternation(executed, key) do
    case Enum.take(executed, -4) do
      [{a, _} = first, {b, _} = second, first, second] when a != b and key in [a, b] ->
        "#{elem(a, 0)} and #{elem(b, 0)}"

      _ ->
        nil
    end
  end
end
