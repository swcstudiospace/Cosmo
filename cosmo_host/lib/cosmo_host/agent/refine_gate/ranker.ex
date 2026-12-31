defmodule CosmoHost.Agent.RefineGate.Ranker do
  @moduledoc """
  The ranker of the post-compaction refine gate (A-06): orders the
  planner's candidates by score — benefit minus cost, on the prompt's
  byte measure — highest first, and stamps each with its `"rank"` and
  `"score"`. Ties keep the planner's order, so ranking is
  deterministic for a given journal. Ranked candidates are
  JSON-shaped maps, ready to be carried in a journal record.

  The candidate set of one compaction is a handful of entries, so the
  scoring is a sort, not a bulk computation; no kernel scoring surface
  is involved at this scale.
  """

  alias CosmoHost.Agent.RefineGate.Planner

  @doc "The candidates ranked best first, each with `\"score\"` and `\"rank\"`."
  @spec rank([Planner.candidate()]) :: [map()]
  def rank(candidates) do
    candidates
    |> Enum.map(fn candidate ->
      %{
        "action" => Atom.to_string(candidate.action),
        "reason" => candidate.reason,
        "benefit" => candidate.benefit,
        "cost" => candidate.cost,
        "detail" => candidate.detail,
        "score" => candidate.benefit - candidate.cost
      }
    end)
    |> Enum.with_index()
    |> Enum.sort_by(fn {candidate, index} -> {-candidate["score"], index} end)
    |> Enum.with_index(1)
    |> Enum.map(fn {{candidate, _index}, rank} -> Map.put(candidate, "rank", rank) end)
  end

  @doc "The top-ranked candidate, or `nil` when there are none."
  @spec top([map()]) :: map() | nil
  def top(ranked), do: List.first(ranked)
end
