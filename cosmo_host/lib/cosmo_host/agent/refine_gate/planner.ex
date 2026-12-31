defmodule CosmoHost.Agent.RefineGate.Planner do
  @moduledoc """
  The planner of the post-compaction refine gate (A-06): given a
  session's journal, it proposes candidate refinement actions from the
  latest compaction supervision record. It proposes only — ranking is
  `CosmoHost.Agent.RefineGate.Ranker`'s, the verdict is the gate's, and
  carrying a verdict out is `CosmoHost.Agent.RefineGate.Executor`'s.

  Candidates (each `%{action, reason, benefit, cost, detail}`; benefit
  and cost are transcript bytes on the prompt's own measure):

  - `:prune_kept_tool_results` — the records kept verbatim past the
    latest summary still carry tool-result bodies that
    `Compaction.prune/2` would stub. Benefit is the exact byte saving
    of pruning them; cost is zero (deterministic, no model call, the
    journal keeps the full bodies).
  - `:resummarise` — the latest verdict is `degraded`: the range was
    covered by the deterministic digest, not the model. A model re-ask
    over the same range is the refinement. Benefit and cost are both
    the compacted range's bytes.
  - `:follow_up_summary` — the latest summary text sits at the summary
    ceiling, so it was clipped: a follow-up pass over the same range
    in smaller chunks would recover what the clip dropped. Benefit is
    the summary's size; cost is the compacted range's bytes.

  A journal with no supervision record yields no candidates.
  """

  alias CosmoHost.Agent.{Compaction, CompactionSupervision}

  # Compaction clips a summary at 8_000 bytes; a summary within this
  # distance of the ceiling is treated as clipped.
  @summary_ceiling 8_000
  @clip_distance 100

  @type candidate :: %{
          action: atom(),
          reason: String.t(),
          benefit: non_neg_integer(),
          cost: non_neg_integer(),
          detail: map()
        }

  @doc "The candidate refinements for a journal (oldest first records)."
  @spec plan([map()]) :: [candidate()]
  def plan(records) do
    case CompactionSupervision.latest(records) do
      nil -> []
      supervision -> candidates(records, supervision)
    end
  end

  defp candidates(records, supervision) do
    []
    |> add_prune(records, supervision)
    |> add_resummarise(supervision)
    |> add_follow_up(supervision)
  end

  defp add_prune(candidates, records, %{"through" => through}) do
    kept =
      Enum.filter(records, fn record ->
        is_integer(record["seq"]) and record["seq"] > through and
          record["kind"] in CompactionSupervision.history_kinds()
      end)

    # Measured exactly as execution runs it: the prune keeps the
    # latest kept turn intact (Compaction.prune_refined honours the
    # keep_turn recorded in the refinement), so a body that only the
    # latest turn holds is not a saving.
    keep_turn = Enum.reduce(kept, 0, &max(&1["turn"] || 0, &2))
    before = kept |> Compaction.messages() |> Compaction.size()
    pruned = Compaction.prune(kept, keep_turn: keep_turn)
    after_bytes = pruned |> Compaction.messages() |> Compaction.size()
    saving = before - after_bytes

    if saving > 0 and pruned != kept do
      candidate = %{
        action: :prune_kept_tool_results,
        reason:
          "kept tool results past the summary at seq #{through} hold #{saving} bytes " <>
            "that deterministic pruning would stub",
        benefit: saving,
        cost: 0,
        detail: %{"through" => through, "saving_bytes" => saving, "keep_turn" => keep_turn}
      }

      [candidate | candidates]
    else
      candidates
    end
  end

  defp add_resummarise(candidates, %{"verdict" => "degraded"} = supervision) do
    bytes = supervision["compacted"]["bytes"] || 0

    if bytes > 0 do
      resummarise_candidate(candidates, supervision, bytes)
    else
      candidates
    end
  end

  defp add_resummarise(candidates, _supervision), do: candidates

  defp resummarise_candidate(candidates, supervision, bytes) do
    candidate = %{
      action: :resummarise,
      reason:
        "the range through seq #{supervision["through"]} was covered by the fallback " <>
          "digest, not a model summary",
      benefit: bytes,
      cost: bytes,
      detail: %{"through" => supervision["through"], "compacted_bytes" => bytes}
    }

    [candidate | candidates]
  end

  defp add_follow_up(candidates, supervision) do
    summary_bytes = supervision["summary_bytes"] || 0

    if summary_bytes >= @summary_ceiling - @clip_distance do
      bytes = supervision["compacted"]["bytes"] || 0

      candidate = %{
        action: :follow_up_summary,
        reason:
          "the summary at seq #{supervision["through"]} is #{summary_bytes} bytes, at the " <>
            "summary ceiling, so it was clipped",
        benefit: summary_bytes,
        cost: bytes,
        detail: %{"through" => supervision["through"], "summary_bytes" => summary_bytes}
      }

      [candidate | candidates]
    else
      candidates
    end
  end
end
