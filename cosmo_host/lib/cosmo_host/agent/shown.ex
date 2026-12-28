# Origin: wanda
defmodule CosmoHost.Agent.Shown do
  @moduledoc """
  The lines of workspace files a model has been shown, read from the session's
  journal. Nothing is kept beside it, so an edit is accepted or refused the same
  after a restart, and what a summary has replaced no longer counts as shown.

  Only the results of `workspace_read` show lines, and only those that came
  before the reply that makes a call: a model cannot have read what it asked for
  in the same breath.
  """

  @typedoc "A file, by its path under the root, at the content with this sha256."
  @type version :: {String.t(), String.t()}

  @typedoc """
  The runs of lines shown of each version that was read: sorted, apart, counted
  from 0 and leaving their end out, as the kernel's edit check takes them.
  """
  @type t :: %{optional(version()) => [{non_neg_integer(), non_neg_integer()}]}

  # The header `CosmoHost.Agent.Workspace.read/4` writes. Its paths hold no
  # newline, so none can pose as the lines behind it.
  @header ~r/\Apath: ([^\n]*)\nsha256: ([0-9a-f]{64})\n(?:lines (\d+)-(\d+) of \d+|empty file|no whole line of \d+ shown)\n/

  @doc "What the model knew when it made its last reply. `records` are newest first."
  @spec versions([map()]) :: t()
  def versions(records) do
    through =
      Enum.find_value(records, -1, fn
        %{"kind" => "summary", "through" => through} -> through
        _ -> nil
      end)

    records
    |> Enum.drop_while(&(&1["kind"] != "assistant"))
    |> Enum.drop(1)
    |> Enum.reduce(%{}, fn
      %{"kind" => "tool_result", "name" => "workspace_read", "status" => "ok", "seq" => seq} =
          result,
      shown
      when seq > through ->
        add(result["content"], shown)

      _record, shown ->
        shown
    end)
  end

  defp add(content, shown) do
    case Regex.run(@header, content, capture: :all_but_first) do
      [path, hash | lines] ->
        Map.update(shown, {path, hash}, run(lines), &merge(run(lines) ++ &1))

      nil ->
        shown
    end
  end

  # A read of an empty file, or of a line too long to show, shows no line.
  defp run([first, last]), do: [{String.to_integer(first) - 1, String.to_integer(last)}]
  defp run([]), do: []

  # Runs that neither overlap nor touch, in order.
  defp merge(runs) do
    runs
    |> Enum.sort()
    |> Enum.reduce([], fn
      {first, last}, [{from, to} | done] when first <= to -> [{from, max(to, last)} | done]
      next, done -> [next | done]
    end)
    |> Enum.reverse()
  end
end
