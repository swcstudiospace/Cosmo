defmodule CosmoHost.Agent.RefineGate.Executor do
  @moduledoc """
  The executor of the post-compaction refine gate (A-06): carries out
  an `allow` verdict by appending a `refinement` record to the
  session's journal. Planning is the Planner's, ranking the Ranker's,
  the verdict the gate's — this module only executes.

  The one action executable at the journal level is
  `:prune_kept_tool_results`: deterministic, no model call, and its
  effect is real — `Compaction.messages/2` honours the refinement
  record by pruning the kept tool results it names when the context is
  next assembled. The full bodies stay in the journal; only their
  place in the prompt changes.

  The model-cost actions (`:resummarise`, `:follow_up_summary`) are
  never executed here: the gate's discipline gives them `ask`, and
  carrying one out is a session-level re-compaction after the operator
  answers. `execute/3` refuses them with `{:error, :requires_ask}`.
  """

  alias CosmoHost.Agent.Journal

  @doc """
  The journal entries an allowed decision executes: one `refinement`
  record for the top candidate. `{:error, :requires_ask}` for a
  model-cost action, `{:error, :not_allowed}` for a decision whose
  verdict is not `allow`.
  """
  @spec entries(map()) :: {:ok, [map()]} | {:error, term()}
  def entries(
        %{verdict: :allow, candidate: %{"action" => "prune_kept_tool_results"} = top} = decision
      ) do
    {:ok,
     [
       %{
         "kind" => "refinement",
         "action" => "prune_kept_tool_results",
         "for_through" => decision.for_through,
         "saving_bytes" => top["benefit"],
         "keep_turn" => top["detail"]["keep_turn"],
         "detail" => top["detail"]
       }
     ]}
  end

  def entries(%{verdict: :allow}), do: {:error, :requires_ask}
  def entries(%{verdict: _other}), do: {:error, :not_allowed}

  @doc """
  Execute an allowed decision against a session's journal loaded as
  `records`: appends the gate record and the refinement entries.
  Returns the refinement entries written.
  """
  @spec execute(String.t(), [map()], map(), module()) ::
          {:ok, [map()]} | {:error, term()}
  def execute(session_id, records, decision, journal \\ Journal.default()) do
    with {:ok, entries} <- entries(decision) do
      gate = CosmoHost.Agent.RefineGate.gate_entry(decision)

      case append(journal, session_id, [gate | entries], records) do
        :ok -> {:ok, entries}
        {:error, _} = error -> error
      end
    end
  end

  # The warden's append pattern, as in Checkpoints: seq continues from
  # the journal's last record; the file lease is released after an
  # out-of-session write.
  defp append(journal, session_id, entries, records) do
    first = Enum.reduce(records, 0, &max(&1["seq"] || 0, &2)) + 1

    stamp = %{
      "turn" => (records |> Enum.sort_by(& &1["seq"]) |> List.last() || %{})["turn"] || 0,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    stamped =
      Enum.with_index(entries, fn entry, at ->
        stamp |> Map.merge(entry) |> Map.put("seq", first + at)
      end)

    result = journal.append(session_id, stamped)
    if journal in [Journal.File, Journal.Tee], do: Journal.File.close(session_id)
    result
  rescue
    _ -> {:error, :corrupt_journal}
  end
end
