defmodule OmegaHost.Learning.ContentPolicy do
  @moduledoc """
  The lesson-content discipline (design §3.1/§4.1, census P-ES-6),
  applied to Teachable Moment lessons and Learnt Lesson bodies
  alike: a lesson is a reusable trigger → action → outcome, stated
  as factual clauses — never a placeholder, never a bare title.
  Pure code: the same checks run in the unit suite (ledger
  disabled) and at live mint time.
  """

  @fields ["trigger", "action", "outcome"]
  @min_clause 24
  @placeholders ["tbd", "todo", "placeholder", "lorem ipsum", "xxx", "fixme"]

  @doc """
  Check one lesson body (`%{"trigger" => _, "action" => _,
  "outcome" => _}`). Returns `:ok` or `{:error, reasons}` with one
  reason per failed clause, so a refused mint names what to fix.
  """
  def check_body(body) when is_map(body) do
    reasons =
      Enum.flat_map(@fields, fn field ->
        check_clause(field, Map.get(body, field))
      end)

    case reasons do
      [] -> :ok
      _ -> {:error, reasons}
    end
  end

  def check_body(_other), do: {:error, ["body must be a map with trigger/action/outcome"]}

  defp check_clause(field, value) when is_binary(value) do
    text = String.trim(value)
    down = String.downcase(text)

    []
    |> add_if(
      String.length(text) < @min_clause,
      "#{field}: too short to state a fact (min #{@min_clause} chars)"
    )
    |> add_if(
      not String.contains?(text, " "),
      "#{field}: a title, not a factual clause (no space)"
    )
    |> add_if(
      Enum.any?(@placeholders, &String.contains?(down, &1)),
      "#{field}: contains placeholder text"
    )
  end

  defp check_clause(field, _value), do: ["#{field}: missing or not a string"]

  defp add_if(list, true, reason), do: [reason | list]
  defp add_if(list, false, _reason), do: list
end
